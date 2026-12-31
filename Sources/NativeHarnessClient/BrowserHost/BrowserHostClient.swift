import Foundation

@MainActor
final class BrowserHostClient {
    typealias Launcher = @MainActor () throws -> any BrowserHostConnection

    let idleGrace: Duration
    let agentVisibleWindow: Duration
    let shutdownTimeout: Duration
    var personUseWindow: Duration
    private let launcher: Launcher
    private var connection: (any BrowserHostConnection)?
    private var isHostEnding = false
    private var tabs: [BrowserTabID: BrowserTab] = [:]
    private let maxLiveHiddenTabs: Int
    var currentTasks: () -> Set<UUID> = { [] }
    private var releasingBrowsers = Set<BrowserTabID>()
    private var nextTabID = 1
    private var idleTask: Task<Void, Never>?
    private var retentionTask: Task<Void, Never>?
    private var sessionOrder: [UUID: [BrowserTabID]] = [:]
    private var frontedTabs: [UUID: BrowserTabID] = [:]
    private var agentFronts: [UUID: BrowserTabID] = [:]
    private var agentUsedTabs: [UUID: BrowserTabID] = [:]
    private var remembered: [UUID: BrowserRememberedTabs] = [:]
    private var closedAddresses: [UUID: [String]] = [:]
    private var departures: [BrowserTabID: (session: UUID, departure: BrowserTabDeparture)] = [:]
    var carriesFilledValue: (String) -> Bool = { _ in false }

    func shownAddress(_ address: String) -> String? {
        guard carriesFilledValue(address) else { return address }
        guard let url = URL(string: address), let scheme = url.scheme, let host = url.host() else { return nil }
        return "\(scheme)://\(host)" + (url.port.map { ":\($0)" } ?? "")
    }
    private var sessionObservers: [UUID: [UUID: () -> Void]] = [:]
    private var downloadObservers: [UUID: [UUID: (BrowserTab, BrowserDownload) -> Void]] = [:]
    private var cookieImports: [Int: CheckedContinuation<Int, Never>] = [:]
    private var nextCookieImport = 1

    nonisolated static let maxTabsPerSession = TaskSurfaceNavigationProjection.maxTabsPerKind

    private(set) var launchCount = 0
    private(set) var hostProcessID: Int?
    private(set) var hostEngine: String?
    private(set) var acceleratedPaint: Bool?
    private(set) var lastTermination: String?
    private(set) var chromiumWindows: [BrowserChromiumWindow] = []
    private(set) var printTab: BrowserTabID?
    var chromiumWindowTitles: [String] { chromiumWindows.map(\.title) }
    var onChromiumWindowsChange: (() -> Void)?
    var externalApps: any BrowserExternalApps = NoExternalApps()
    var onHostStateChange: ((_ isRunning: Bool) -> Void)?
    var onAgentActivity: ((_ session: UUID, _ tab: BrowserTabID) -> Void)?
    var onTabClosed: ((BrowserTabID) -> Void)?
    var onHandoffEndedAfterTurn: ((_ tab: BrowserTab, _ handoff: BrowserHandoff.ID, _ answer: BrowserHandoff.Answer) -> Void)?
    var addressHistory: BrowserAddressHistory?
    var onPersonWaitsChange: (() -> Void)?
    var onTabEvent: ((BrowserTab, BrowserHostEvent) -> Void)?
    var onDownload: ((BrowserTab, BrowserDownload) -> Void)?
    fileprivate(set) var reportsNavigationRequests = false

    init(
        idleGrace: Duration = .seconds(60),
        agentVisibleWindow: Duration = .seconds(60),
        shutdownTimeout: Duration = .seconds(5),
        personUseWindow: Duration = .seconds(30),
        maxLiveHiddenTabs: Int = 16,
        launcher: @escaping Launcher
    ) {
        self.idleGrace = idleGrace
        self.agentVisibleWindow = agentVisibleWindow
        self.shutdownTimeout = shutdownTimeout
        self.personUseWindow = personUseWindow
        self.maxLiveHiddenTabs = max(0, maxLiveHiddenTabs)
        self.launcher = launcher
    }

    var isHostRunning: Bool { connection != nil }
    var profileForSession: (@MainActor (UUID) -> BrowserTabProfile?)?
    var openingProfileForSession: (@MainActor (UUID) -> BrowserTabProfile?)?
    var profileSummary: (@MainActor (UUID) -> BrowserProfileSummary)?
    var onHostEnded: (@MainActor () -> Void)?
    var onSessionClosed: (@MainActor (UUID) -> Void)?

    private(set) var profileOpenings = 0

    var sessionsWithTabs: [UUID] {
        sessionOrder.filter { !$0.value.isEmpty }.map(\.key)
    }

    func importCookies(_ cookies: [BrowserImportedCookie], sites: [String], into profiles: [BrowserTabProfile?],
                       timeout: Duration = .seconds(15)) async throws -> [Int] {
        var counts: [Int] = []
        for profile in profiles {
            let connection = try currentConnection()
            let request = nextCookieImport
            nextCookieImport += 1
            let count = await withCheckedContinuation { continuation in
                cookieImports[request] = continuation
                profileOpenings += 1
                connection.send(.importCookies(request: request, to: profile, sites: sites, cookies: cookies))
                Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    self?.cookieImports.removeValue(forKey: request)?.resume(returning: -1)
                }
            }
            counts.append(count)
        }
        if tabs.isEmpty { scheduleIdleShutdown() }
        return counts
    }
    var openTabCount: Int { tabs.count }

    func tabs(forSession session: UUID) -> [BrowserTab] {
        (sessionOrder[session] ?? []).compactMap { tabs[$0] }
    }

    func tabs(linkedTo tab: BrowserTab) -> [BrowserTab] {
        tabs.values.filter { $0 !== tab && $0.linkGroup == tab.linkGroup }.sorted { $0.id < $1.id }
    }

    func tab(forSession session: UUID) -> BrowserTab? {
        if let id = frontedTabs[session], let tab = tabs[id] { return tab }
        return tabs(forSession: session).first
    }

    func lastAddress(forSession session: UUID) -> String? {
        if let tab = tab(forSession: session) { return tab.lastPageURL }
        return remembered[session].map { $0.addresses[$0.fronted] }
    }

    func rememberedTabs(forSession session: UUID) -> BrowserRememberedTabs? {
        remembered[session]
    }

    func openTab(forSession session: UUID, url: String, viewport: BrowserViewport, byAgent: Bool = false) throws -> BrowserTab {
        if let tab = agentTab(forSession: session) { return tab }
        let tab = try open(url: url, viewport: viewport, session: session, key: UUID(), after: nil)
        tab.openedByAgent = byAgent
        if lentFront(forSession: session) == nil { frontedTabs[session] = tab.id }
        reschedule()
        notifySession(session)
        return tab
    }

    func newTab(forSession session: UUID, url: String, viewport: BrowserViewport, select: Bool,
                key: UUID = UUID(), after: BrowserTab? = nil, byAgent: Bool = false,
                lentBy owner: UUID? = nil) throws -> BrowserTab {
        guard hasRoom(forSession: owner ?? session) else { throw BrowserTabLimitError() }
        guard tab(key: key, forSession: session) == nil else { throw BrowserTabKeyInUseError() }
        let tab = try open(url: url, viewport: viewport, session: session, key: key,
                           after: after.flatMap { $0.session == session ? $0.id : nil }, lentBy: owner)
        tab.openedByAgent = byAgent
        if select || frontedTabs[session].flatMap({ tabs[$0] }) == nil {
            keepAgentTab(inSession: session, as: tab.id)
            frontedTabs[session] = tab.id
        }
        reschedule()
        notifySession(session)
        return tab
    }

    private func hasRoom(forSession session: UUID) -> Bool {
        agentTabs(forSession: session).count < Self.maxTabsPerSession
    }

    func holdsLayout(_ tab: BrowserTabID) -> Bool { tabs[tab]?.holdsLayout == true }

    func tab(key: UUID, forSession session: UUID) -> BrowserTab? {
        tabs(forSession: session).first { $0.key == key }
    }

    func departure(of id: BrowserTabID) -> (session: UUID, departure: BrowserTabDeparture)? {
        departures[id]
    }

    private func noteDeparture(of tab: BrowserTab, from session: UUID, _ departure: BrowserTabDeparture) {
        departures[tab.id] = (session, departure)
        if departures.count > 2_000 { departures = departures.filter { $0.key > nextTabID - 1_000 } }
    }

    func select(_ tab: BrowserTab) {
        guard let session = tab.session, tabs[tab.id] === tab else { return }
        openIfPending(tab)
        guard frontedTabs[session] != tab.id else { return }
        frontedTabs[session] = tab.id
        notifySession(session)
    }

    func show(_ tab: BrowserTab) {
        guard let session = tab.session, tabs[tab.id] === tab else { return }
        if frontedTabs[session] != tab.id { tab.revisits += 1 }
        if agentFronts[session] == tab.id {
            agentFronts[session] = nil
        } else {
            keepAgentTab(inSession: session, as: tab.id)
        }
        select(tab)
    }

    private func keepAgentTab(inSession session: UUID, as newFront: BrowserTabID) {
        guard agentFronts[session] == nil, let front = frontedTabs[session], front != newFront,
              agentUsedTabs[session] == front else { return }
        agentFronts[session] = front
    }

    @discardableResult
    func selectForAgent(_ tab: BrowserTab) -> BrowserTab? {
        guard let session = tab.session, tabs[tab.id] === tab, tab.lentBy == nil else { return nil }
        if let used = personUsedTab(forSession: session) ?? lentFront(forSession: session), used !== tab {
            if agentFronts[session] != tab.id {
                agentFronts[session] = tab.id
                notifySession(session)
            }
            return used
        }
        agentFronts[session] = nil
        select(tab)
        return nil
    }

    func agentTab(forSession session: UUID) -> BrowserTab? {
        if let used = agentUsedTab(forSession: session), used.lentBy == session { return used }
        if let id = agentFronts[session], let tab = tabs[id], tab.session == session, tab.lentBy == nil { return tab }
        if let front = tab(forSession: session), front.lentBy == nil { return front }
        return agentTabs(forSession: session).first
    }

    func agentTabs(forSession session: UUID) -> [BrowserTab] {
        tabs(forSession: session).filter { $0.lentBy == nil }
            + tabs.values.filter { $0.lentBy == session }.sorted { $0.id < $1.id }
    }

    private func lentFront(forSession session: UUID) -> BrowserTab? {
        frontedTabs[session].flatMap { tabs[$0] }.flatMap { $0.lentBy == nil ? nil : $0 }
    }

    func lend(_ tab: BrowserTab, to host: UUID) {
        guard tabs[tab.id] === tab, tab.lentBy == nil, let owner = tab.session, owner != host else { return }
        let saved = remembered[host]
        tab.lentBy = owner
        keepAgentTab(inSession: host, as: tab.id)
        carry(tab, from: owner, to: host, select: true)
        remembered[host] = saved
        agentUsedTabs[owner] = tab.id
    }

    func takeBackSettledTabs() {
        let lent = Dictionary(grouping: tabs.values.filter { $0.lentBy != nil }, by: \.lentBy)
        for (owner, tabs) in lent {
            guard let owner, tabs.allSatisfy({ personWait(of: $0) == nil && $0.isSetupAskSettled }) else { continue }
            takeBackTabs(of: owner)
        }
    }

    func takeBackTabs(of owner: UUID) {
        for tab in tabs.values.filter({ $0.lentBy == owner }).sorted(by: { $0.id < $1.id }) {
            let wasUsed = agentUsedTabs[owner] == tab.id
            tab.lentBy = nil
            guard let host = tab.session, host != owner else { continue }
            carry(tab, from: host, to: owner, select: wasUsed)
        }
    }

    func agentUsedTab(forSession session: UUID) -> BrowserTab? {
        agentUsedTabs[session].flatMap { tabs[$0] }
    }

    func personUse(of tab: BrowserTab, now: ContinuousClock.Instant = .now) -> BrowserPersonUse? {
        guard tabs[tab.id] === tab, tab.visiblePanelCount > 0 || tab.isRemotelyWatched, !tab.isAgentHolding else { return nil }
        let hasKeyboard = tab.visiblePanelCount > 0 && tab.hasPanelKeyboard
        let recent = tab.lastPersonUse.map { now - $0 < personUseWindow } ?? false
        guard hasKeyboard || recent else { return nil }
        return BrowserPersonUse(hasKeyboard: hasKeyboard,
                                secondsSinceInput: tab.lastPersonUse.map { Int(max(0, (now - $0).components.seconds)) })
    }

    func isHeldByAgent(_ tab: BrowserTab, now: ContinuousClock.Instant = .now) -> Bool {
        guard tabs[tab.id] === tab, tab.isInAgentTurn, tab.isDrivenByAgent else { return false }
        if let used = tab.lastPersonUse, now - used < personUseWindow { return false }
        if !tab.isAgentHolding, tab.visiblePanelCount > 0, tab.hasPanelKeyboard, let input = tab.lastPersonInput,
           tab.heldSince.map({ input > $0 }) ?? true { return false }
        return personWait(of: tab) == nil
    }

    fileprivate func holdChanged(_ tab: BrowserTab) {
        let held = isHeldByAgent(tab)
        guard held != tab.isAgentHolding else { return }
        tab.isAgentHolding = held
        if held { tab.heldSince = .now }
        tab.onHoldChange?()
        tab.tellAgentObservers()
        if !held { tab.sizeForRemoteAfterHold() }
    }

    func personUsedTab(forSession session: UUID) -> BrowserTab? {
        tabs(forSession: session).first { personUse(of: $0) != nil }
    }

    func setPanelKeyboard(_ hasKeyboard: Bool, on tab: BrowserTab) {
        guard tabs[tab.id] === tab else { return }
        tab.hasPanelKeyboard = hasKeyboard
    }

    func endAgentTurn(forSession session: UUID) {
        let held = agentTabs(forSession: session).filter(\.isInAgentTurn)
        if !held.isEmpty {
            for tab in held { tab.leaveAgentTurn() }
            enforceHiddenBudget()
        }
        guard agentFronts[session] != nil || agentUsedTabs[session] != nil else { return }
        agentFronts[session] = nil
        agentUsedTabs[session] = nil
        notifySession(session)
    }

    private func opensBehind(from opener: BrowserTab, session: UUID) -> Bool {
        guard let used = personUsedTab(forSession: session) ?? lentFront(forSession: session), used !== opener else { return false }
        return true
    }

    func personWait(of tab: BrowserTab) -> BrowserPersonWait? {
        guard tabs[tab.id] === tab else { return nil }
        if let handoff = tab.handoff, handoff.answer == nil {
            return BrowserPersonWait(kind: .handoff, id: handoff.id.uuidString)
        }
        if let window = chromiumWindows.first(where: { $0.tab == tab.id && $0.kind != .print }) {
            return BrowserPersonWait(kind: window.kind == .signIn ? .signIn : .passkey, id: "window-\(window.id)")
        }
        if let prompt = tab.permissionPrompt {
            return BrowserPersonWait(kind: .permission, id: "permission-\(prompt.id)", agentLed: tab.permissionByAgent)
        }
        if let question = tab.externalAppQuestion {
            return BrowserPersonWait(kind: .externalApp, id: "app-\(question.url)")
        }
        if let dialog = tab.javaScriptDialog {
            return BrowserPersonWait(kind: .javaScriptDialog, id: "dialog-\(dialog.id)", agentLed: tab.dialogByAgent)
        }
        if let chooser = tab.fileDialog {
            return BrowserPersonWait(kind: .fileChooser, id: "file-\(chooser.id)", agentLed: tab.fileDialogByAgent)
        }
        return nil
    }

    fileprivate func personWaitChanged(_ tab: BrowserTab) {
        holdChanged(tab)
        if let session = tab.session { notifySession(session) }
        onPersonWaitsChange?()
    }

    func rememberTabs(_ saved: BrowserRememberedTabs, forSession session: UUID) {
        guard tabs(forSession: session).isEmpty, remembered[session] == nil, !saved.addresses.isEmpty else { return }
        var kept = saved
        kept.fronted = min(max(0, saved.fronted), saved.addresses.count - 1)
        remembered[session] = kept
    }

    @discardableResult
    func restoreTabs(forSession session: UUID, viewport: BrowserViewport, fronting key: UUID? = nil) throws -> BrowserTab? {
        guard tabs(forSession: session).allSatisfy({ $0.lentBy != nil }), let saved = remembered[session] else { return nil }
        remembered[session] = nil
        let addresses = Array(saved.addresses.prefix(Self.maxTabsPerSession))
        let asked = key.flatMap { key in addresses.indices.first { saved.key(at: $0) == key } }
        let front = asked ?? (addresses.indices.contains(saved.fronted) ? saved.fronted : 0)
        var opened: [BrowserTab] = []
        for (index, address) in addresses.enumerated() {
            let tab = try open(url: address, viewport: viewport, session: session, key: saved.key(at: index), after: nil,
                               loads: index == front)
            if index != front { tab.holdUntilShown(address, title: saved.title(at: index), favicon: saved.favicon(at: index)) }
            tab.visitedAddress = address
            opened.append(tab)
        }
        if opened.indices.contains(front) {
            if lentFront(forSession: session) == nil {
                frontedTabs[session] = opened[front].id
            } else {
                agentFronts[session] = opened[front].id
            }
        }
        reschedule()
        notifySession(session)
        return opened.indices.contains(front) ? opened[front] : nil
    }

    @discardableResult
    func replace(_ tab: BrowserTab, url: String, cause: BrowserTabDeparture.Cause? = nil) throws -> BrowserTab {
        guard tabs[tab.id] === tab, let session = tab.session else { throw BrowserTabGoneError() }
        if tab.unresponsive == .hangMonitor { connection?.send(.unresponsive(tab: tab.id, action: .terminate)) }
        var order = sessionOrder[session] ?? []
        let index = order.firstIndex(of: tab.id) ?? order.count
        let wasFront = frontedTabs[session] == tab.id
        noteDeparture(of: tab, from: tab.lentBy ?? session,
                      .reopened(key: tab.key, cause: cause ?? (tab.openFailure != nil ? .couldNotOpen : .notResponding)))
        tabs.removeValue(forKey: tab.id)
        connection?.send(.close(tab: tab.id))
        tab.markClosed()
        onTabClosed?(tab.id)
        order.removeAll { $0 == tab.id }
        sessionOrder[session] = order
        let replacement = try open(url: url, viewport: tab.viewport ?? .offscreenDefault, session: session, key: tab.key,
                                   after: nil, at: min(index, order.count), lentBy: tab.lentBy)
        replacement.visitedAddress = tab.visitedAddress
        replacement.carryAudio(from: tab)
        replacement.openedByAgent = tab.openedByAgent
        replacement.wasOnScreen = tab.wasOnScreen
        replacement.revisits = tab.revisits
        if wasFront || frontedTabs[session].flatMap({ tabs[$0] }) == nil { frontedTabs[session] = replacement.id }
        if agentFronts[session] == tab.id { agentFronts[session] = replacement.id }
        let user = tab.lentBy ?? session
        if agentUsedTabs[user] == tab.id { agentUsedTabs[user] = replacement.id }
        reschedule()
        notifySession(session)
        return replacement
    }

    func reopenTabs(forSession session: UUID, cause: BrowserTabDeparture.Cause) {
        for tab in tabs(forSession: session) where tab.pendingAddress == nil {
            _ = try? replace(tab, url: tab.currentURL ?? "about:blank", cause: cause)
        }
    }

    func waitForPage(_ tab: BrowserTab) {
        guard tabs[tab.id] === tab, tab.unresponsive != nil else { return }
        if tab.hangReported { connection?.send(.unresponsive(tab: tab.id, action: .wait)) }
        let deadline = ContinuousClock.now + Self.unresponsiveWait
        tab.wait(until: deadline)
        guard let session = tab.session else { return }
        notifySession(session)
        Task { @MainActor [weak self, weak tab] in
            try? await Task.sleep(until: deadline + .milliseconds(50), clock: .continuous)
            guard let self, let tab, self.tabs[tab.id] === tab, tab.unresponsive != nil else { return }
            self.notifySession(session)
        }
    }

    nonisolated static let unresponsiveWait: Duration = .seconds(15)

    var rendererCheckWait: Duration = .seconds(5)

    fileprivate func pageDidNotAnswer(_ tab: BrowserTab) {
        if let session = tab.session { notifySession(session) }
    }

    func reopenClosedTab(forSession session: UUID, viewport: BrowserViewport) throws -> BrowserTab? {
        guard let address = closedAddresses[session]?.last else { return nil }
        let tab = try newTab(forSession: session, url: address, viewport: viewport, select: true)
        closedAddresses[session]?.removeLast()
        return tab
    }

    func move(_ tab: BrowserTab, toSession target: UUID, select: Bool) throws {
        guard tabs[tab.id] === tab, let source = tab.session, source != target else { return }
        guard hasRoom(forSession: target) else { throw BrowserTabLimitError() }
        carry(tab, from: source, to: target, select: select)
    }

    private func carry(_ tab: BrowserTab, from source: UUID, to target: UUID, select: Bool) {
        var order = sessionOrder[source] ?? []
        if let index = order.firstIndex(of: tab.id) {
            order.remove(at: index)
            if frontedTabs[source] == tab.id {
                frontedTabs[source] = order.isEmpty ? nil : order[min(index, order.count - 1)]
            }
        }
        sessionOrder[source] = order.isEmpty ? nil : order
        if agentFronts[source] == tab.id { agentFronts[source] = nil }
        if agentUsedTabs[source] == tab.id { agentUsedTabs[source] = nil }
        noteDeparture(of: tab, from: source, .moved)
        tab.session = target
        remembered[target] = nil
        sessionOrder[target, default: []].append(tab.id)
        if select || frontedTabs[target].flatMap({ tabs[$0] }) == nil { frontedTabs[target] = tab.id }
        reschedule()
        notifySession(source)
        notifySession(target)
    }

    func moveTabs(fromSession source: UUID, toSession target: UUID) {
        guard source != target else { return }
        let fronted = tab(forSession: source)
        for tab in tabs(forSession: source) {
            try? move(tab, toSession: target, select: tab === fronted)
        }
        if let saved = remembered[source], tabs(forSession: target).isEmpty, remembered[target] == nil {
            remembered[source] = nil
            remembered[target] = saved
            notifySession(target)
        }
    }

    func closeTabs(forSession session: UUID) {
        for tab in tabs(forSession: session) + tabs.values.filter({ $0.lentBy == session }) { close(tab) }
        remembered[session] = nil
        closedAddresses[session] = nil
        frontedTabs[session] = nil
        agentFronts[session] = nil
        agentUsedTabs[session] = nil
        sessionOrder[session] = nil
        notifySession(session)
        onSessionClosed?(session)
    }

    func addTabsObserver(forSession session: UUID, _ observer: @escaping () -> Void) -> UUID {
        let token = UUID()
        sessionObservers[session, default: [:]][token] = observer
        return token
    }

    func removeTabsObserver(_ token: UUID, forSession session: UUID) {
        sessionObservers[session]?[token] = nil
        if sessionObservers[session]?.isEmpty == true { sessionObservers[session] = nil }
    }

    func addDownloadObserver(forSession session: UUID, _ observer: @escaping (BrowserTab, BrowserDownload) -> Void) -> UUID {
        let token = UUID()
        downloadObservers[session, default: [:]][token] = observer
        return token
    }

    func removeDownloadObserver(_ token: UUID, forSession session: UUID) {
        downloadObservers[session]?[token] = nil
        if downloadObservers[session]?.isEmpty == true { downloadObservers[session] = nil }
    }

    func attachPanel(to tab: BrowserTab, occluded: Bool = false) {
        guard tabs[tab.id] === tab else { return }
        tab.panelCount += 1
        tab.wasPanelAttached = true
        if occluded {
            tab.occludedPanelCount += 1
            if tab.pendingAddress == nil { wake(tab) }
        } else {
            panelComesOnScreen(tab)
        }
        reschedule()
    }

    func detachPanel(from tab: BrowserTab, occluded: Bool = false) {
        guard tab.panelCount > 0 else { return }
        tab.panelCount -= 1
        if occluded { tab.occludedPanelCount = max(0, tab.occludedPanelCount - 1) }
        tab.occludedPanelCount = min(tab.occludedPanelCount, tab.panelCount)
        reschedule()
    }

    func setPanelOccluded(_ occluded: Bool, on tab: BrowserTab) {
        guard tabs[tab.id] === tab, tab.panelCount > 0 else { return }
        let occludedBefore = tab.occludedPanelCount
        tab.occludedPanelCount = min(tab.panelCount, max(0, tab.occludedPanelCount + (occluded ? 1 : -1)))
        if tab.occludedPanelCount < occludedBefore { panelComesOnScreen(tab) }
        reschedule()
    }

    private func panelComesOnScreen(_ tab: BrowserTab) {
        tab.settleMetrics()
        tab.releaseAfterScheduledRun = false
        tab.wasOnScreen = true
        tab.isShown = true
        connection?.send(.visibility(tab: tab.id, isHidden: false))
        wake(tab)
    }

    func askForFrame(of tab: BrowserTab) {
        guard tabs[tab.id] === tab else { return }
        guard tab.isShown else { return noteAgentActivity(on: tab) }
        connection?.send(.visibility(tab: tab.id, isHidden: false))
    }

    func setRemotelyWatched(_ watched: Bool, tab: BrowserTab) {
        guard tabs[tab.id] === tab, tab.isRemotelyWatched != watched else { return }
        tab.isRemotelyWatched = watched
        connection?.watch(tab.id, isWatched: watched)
        if watched {
            tab.releaseAfterScheduledRun = false
            wake(tab)
        }
        reschedule()
    }

    func noteAgentActivity(forSession session: UUID) {
        guard let tab = tab(forSession: session) else { return }
        noteAgentActivity(on: tab)
    }

    func noteAgentActivity(on tab: BrowserTab) {
        guard tabs[tab.id] === tab else { return }
        let wasMuted = tab.isMuted
        tab.releaseAfterScheduledRun = false
        tab.demotionNavigation = nil
        tab.lastAgentActivity = .now
        tab.isInAgentTurn = true
        tab.settleMetrics()
        updateVisibility(of: tab, now: .now)
        openIfPending(tab)
        tab.onAgentActivity?()
        tab.tellAgentObservers()
        if let session = tab.lentBy ?? tab.session {
            onAgentActivity?(session, tab.id)
            if agentUsedTabs[session] != tab.id || tab.isMuted != wasMuted {
                agentUsedTabs[session] = tab.id
                notifySession(session)
            }
        }
        reschedule()
    }

    func openTab(url: String, viewport: BrowserViewport) throws -> BrowserTab {
        try open(url: url, viewport: viewport, session: nil, key: UUID(), after: nil)
    }

    func closeTab(_ tab: BrowserTab, as departure: BrowserTabDeparture = .closed) {
        close(tab, as: departure)
    }

    func requestClose(_ tab: BrowserTab) {
        guard tabs[tab.id] === tab, !tab.isClosing else { return }
        guard let connection, tab.pendingAddress == nil else { return close(tab, as: .closedByPerson) }
        tab.isClosing = true
        tab.closeRequests += 1
        let request = tab.closeRequests
        connection.send(.requestClose(tab: tab.id))
        Task { @MainActor [weak self, weak tab] in
            try? await Task.sleep(for: Self.closeAnswerWait)
            guard let self, let tab, self.tabs[tab.id] === tab, tab.isClosing, tab.closeRequests == request,
                  tab.closeQuestion == nil else { return }
            self.close(tab, as: .closedByPerson)
        }
    }

    nonisolated static let closeAnswerWait: Duration = .seconds(1)

    fileprivate func closeStayed(_ tab: BrowserTab) {
        if let session = tab.session { notifySession(session) }
    }

    func openBlockedPopup(_ url: String, from tab: BrowserTab) {
        guard let popup = tab.blockedPopupRequests.first(where: { $0.url == url }) else { return }
        openBlockedPopup(popup, from: tab)
    }

    @discardableResult
    func openBlockedPopup(_ popup: BrowserBlockedPopup, from tab: BrowserTab) -> Bool {
        guard tabs[tab.id] === tab, tab.blockedPopupRequests.contains(popup),
              !tab.openingBlockedPopups.contains(popup.id), let session = tab.session else { return true }
        guard hasRoom(forSession: tab.lentBy ?? session) else { return false }
        if popup.id < 0 {
            tab.forgetBlockedPopup(popup.id)
            openWindow(popup.url, from: tab, background: false, userGesture: true, retained: popup)
        } else {
            tab.openingBlockedPopups.insert(popup.id)
            connection?.send(.openBlockedPopup(tab: tab.id, popupTab: popup.id))
        }
        return true
    }

    func setPopupsAllowed(_ allowed: Bool, for tab: BrowserTab) {
        guard tabs[tab.id] === tab else { return }
        connection?.send(.popupPermission(tab: tab.id, url: tab.currentURL ?? "", allowed: allowed))
    }

    func shutdownHost() {
        idleTask?.cancel()
        idleTask = nil
        retentionTask?.cancel()
        retentionTask = nil
        guard let current = connection else { return }
        isHostEnding = true
        current.send(.shutdown)
        let timeout = shutdownTimeout
        Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard let self, self.connection === current else { return }
            current.terminate()
        }
    }

    func terminateHost() {
        idleTask?.cancel()
        idleTask = nil
        retentionTask?.cancel()
        retentionTask = nil
        guard let current = connection else { return }
        isHostEnding = true
        current.send(.shutdown)
        if !current.waitUntilExit(timeout: shutdownTimeout) { current.terminate() }
    }

    func send(_ command: BrowserHostCommand) {
        connection?.send(command)
    }

    fileprivate func tookFiles(_ dialog: Int, in tab: BrowserTab) -> Bool? {
        guard let connection else { return false }
        return connection.tookFiles(dialog, in: tab.id)
    }

    func chromiumWindows(forSession session: UUID) -> [BrowserChromiumWindow] {
        chromiumWindows.filter { window in window.tab.flatMap { tabs[$0] }.flatMap { $0.lentBy ?? $0.session } == session }
    }

    @discardableResult
    func closeChromiumWindows(forSession session: UUID) -> Bool {
        let windows = chromiumWindows(forSession: session)
        let closing = Set(windows.compactMap(\.tab)).subtracting(windows.filter(\.isPersons).compactMap(\.tab))
        guard !closing.isEmpty, let connection else { return false }
        connection.send(.closeChromiumWindows(tabs: closing.sorted()))
        return true
    }

    private func isPersonsPrint(_ window: BrowserChromiumWindow, before: [BrowserChromiumWindow]) -> Bool {
        guard window.kind == .print, let tab = window.tab.flatMap({ tabs[$0] }) else { return false }
        return before.first { $0.id == window.id && $0.tab == window.tab }?.isPersons ?? !tab.agentActedLast
    }

    func printsDialog(_ tab: BrowserTab) -> Bool {
        tabs[tab.id] === tab && (printTab == tab.id || namesPrintDialog(tab))
    }

    func namesPrintDialog(_ tab: BrowserTab) -> Bool {
        chromiumWindows.contains { $0.kind == .print && $0.tab == tab.id }
    }

    @discardableResult
    func cancelPrintDialog(of tab: BrowserTab) -> Bool {
        guard printsDialog(tab), let connection else { return false }
        connection.send(.closeChromiumWindows(tabs: [namesPrintDialog(tab) ? tab.id : Self.unknownWindowTab]))
        return true
    }

    static let unknownWindowTab: BrowserTabID = -1
    static let printOpenerWindow: Duration = .seconds(5)

    private func printOpener(at now: ContinuousClock.Instant) -> BrowserTabID? {
        let recent = tabs.values.compactMap { tab in tab.lastInput.map { (id: tab.id, at: $0) } }
            .filter { now - $0.at <= Self.printOpenerWindow }
        return recent.max { $0.at < $1.at }?.id
    }

    @discardableResult
    func closeChromiumWindows() -> Bool {
        guard !chromiumWindowTitles.isEmpty, let connection else { return false }
        connection.send(.closeChromiumWindows(tabs: nil))
        return true
    }

    var isMemorySaverOn = false {
        didSet {
            guard isMemorySaverOn != oldValue else { return }
            memorySaverTask?.cancel()
            memorySaverTask = nil
            if isMemorySaverOn {
                runMemorySaver()
            } else {
                tabs.values.filter { $0.pendingAddress == nil || $0.demotedByIdleSweep }.forEach(wake)
            }
        }
    }
    var isMemoryCritical: () -> Bool = { false }
    var mutesAgentTabs = true {
        didSet {
            guard mutesAgentTabs != oldValue else { return }
            let changed = Set(tabs.values.filter { $0.followAgentMute() }.compactMap(\.session))
            changed.forEach(notifySession)
        }
    }

    fileprivate func audioChanged(_ tab: BrowserTab) {
        if let session = tab.session { notifySession(session) }
    }
    var memorySaverLevel = BrowserMemorySaver.Level.balanced
    var memorySaverTiming = BrowserMemorySaver.Timing()
    private var memorySaverTask: Task<Void, Never>?

    func memoryBecameCritical() {
        guard isMemorySaverOn else { return }
        memorySaverTask?.cancel()
        runMemorySaver()
    }

    private func runMemorySaver() {
        memorySaverTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let pause = self?.sweepForMemory() else { return }
                try? await Task.sleep(for: pause)
            }
        }
    }

    private func sweepForMemory() -> Duration {
        let urgent = isMemoryCritical()
        let pause = urgent ? memorySaverTiming.urgentInterval : memorySaverTiming.sweepInterval
        guard isMemorySaverOn else { return pause }
        enforceHiddenBudget()
        let candidates = demotionCandidates()
        for id in BrowserMemorySaver.picks(candidates, urgent: urgent, level: memorySaverLevel, timing: memorySaverTiming) {
            if let tab = tabs[id] { requestDemotion(tab, urgent: urgent, idleSweep: true) }
        }
        return pause
    }

    private func demotionCandidates() -> [BrowserMemorySaver.Candidate] {
        let now = SuspendingClock.now
        let windowed = Set(chromiumWindows.compactMap(\.tab))
        let current = currentTasks()
        return tabs.values.compactMap { tab in
            guard var candidate = tab.memorySaverCandidate(now: now, hasChromiumWindow: windowed.contains(tab.id),
                                                           retryAfter: memorySaverTiming.retryAfter) else { return nil }
            candidate.inactiveTask = tab.session.map { !current.contains($0) } ?? !current.isEmpty
            return candidate
        }
    }

    private func enforceHiddenBudget() {
        guard tabs.count > maxLiveHiddenTabs else { return }
        let hidden = tabs.values.filter { !$0.isShown && $0.pendingAddress == nil && !$0.isDiscardAsked }
        let excess = hidden.count - maxLiveHiddenTabs
        guard excess > 0 else { return }
        let oldest = demotionCandidates().filter { !$0.isProtected && !$0.refusedRecently }.sorted {
            $0.hidden == $1.hidden ? $0.tab < $1.tab : $0.hidden > $1.hidden
        }
        for candidate in oldest.prefix(excess) {
            if let tab = tabs[candidate.tab] { requestDemotion(tab, urgent: false) }
        }
    }

    private func requestDemotion(_ tab: BrowserTab, urgent: Bool, idleSweep: Bool = false) {
        tab.isDiscardAsked = true
        tab.demotedByIdleSweep = idleSweep
        tab.demotionNavigation = tab.navigations
        connection?.send(.prepareDemotion(tab: tab.id, urgent: urgent, allowAgentForm: tab.openedByAgent && tab.lastPersonUse == nil))
    }

    func scheduledRunEnded(forSession session: UUID) {
        let sessionTabs = tabs(forSession: session)
        guard !sessionTabs.contains(where: { $0.visiblePanelCount > 0 || $0.isRemotelyWatched }) else { return }
        for tab in sessionTabs where tab.openedByAgent && tab.pendingAddress == nil {
            tab.releaseAfterScheduledRun = true
            updateVisibility(of: tab, now: .now)
            releaseScheduledTabIfIdle(tab)
        }
    }

    fileprivate func releaseScheduledTabIfIdle(_ tab: BrowserTab) {
        guard tab.releaseAfterScheduledRun, let candidate = tab.memorySaverCandidate(now: .now,
            hasChromiumWindow: chromiumWindows.contains { $0.tab == tab.id }, retryAfter: memorySaverTiming.retryAfter),
            !candidate.isProtected, !candidate.refusedRecently else { return }
        requestDemotion(tab, urgent: false)
    }

    private func wake(_ tab: BrowserTab) {
        guard tab.isDiscarded, let connection else { return }
        tab.beginRestore()
        if let address = tab.takePendingAddress() {
            tab.demotedByIdleSweep = false
            tab.releaseAfterScheduledRun = false
            let profile = tab.session.flatMap { (openingProfileForSession ?? profileForSession)?($0) }
            profileOpenings += 1
            connection.send(.open(tab: tab.id, url: address, viewport: tab.viewport ?? .offscreenDefault, profile: profile))
            tab.restoreBrowserSettings()
            if !tab.isShown { connection.send(.visibility(tab: tab.id, isHidden: true)) }
            enforceHiddenBudget()
        } else {
            connection.send(.navigation(tab: tab.id, action: .reload))
        }
        if let session = tab.session { notifySession(session) }
    }

    fileprivate func openIfPending(_ tab: BrowserTab) {
        guard tab.pendingAddress != nil, tabs[tab.id] === tab else { return }
        wake(tab)
    }

    private func open(url: String, viewport: BrowserViewport, session: UUID?, key: UUID, after: BrowserTabID?,
                      at position: Int? = nil, loads: Bool = true, lentBy owner: UUID? = nil) throws -> BrowserTab {
        idleTask?.cancel()
        idleTask = nil
        let connection = try currentConnection()
        let tab = BrowserTab(id: nextTabID, client: self, session: session, key: key)
        tab.viewport = viewport
        tab.lentBy = owner
        nextTabID += 1
        tabs[tab.id] = tab
        if let session {
            if owner == nil { remembered[session] = nil }
            var order = sessionOrder[session] ?? []
            if let position { order.insert(tab.id, at: min(position, order.count)) }
            else if let after, let index = order.firstIndex(of: after) { order.insert(tab.id, at: index + 1) }
            else { order.append(tab.id) }
            sessionOrder[session] = order
        }
        guard loads else { return tab }
        let profile = session.flatMap { (openingProfileForSession ?? profileForSession)?($0) }
        profileOpenings += 1
        connection.send(.open(tab: tab.id, url: url, viewport: viewport, profile: profile))
        return tab
    }

    private func close(_ tab: BrowserTab, as departure: BrowserTabDeparture = .closed) {
        let waited = personWait(of: tab) != nil
        guard tabs.removeValue(forKey: tab.id) != nil else { return }
        if let session = tab.lentBy ?? tab.session { noteDeparture(of: tab, from: session, departure) }
        defer { if waited { onPersonWaitsChange?() } }
        tab.isClosing = false
        if let chooser = tab.fileDialog { connection?.send(.fileDialogResult(tab: tab.id, dialog: chooser.id, paths: nil)) }
        connection?.send(.close(tab: tab.id))
        tab.markClosed()
        if let session = tab.session { removeFromSession(tab, session: session) }
        onTabClosed?(tab.id)
        guard tabs.isEmpty else { return }
        retentionTask?.cancel()
        retentionTask = nil
        scheduleIdleShutdown()
    }

    private func removeFromSession(_ tab: BrowserTab, session: UUID) {
        var order = sessionOrder[session] ?? []
        guard let index = order.firstIndex(of: tab.id) else { return }
        order.remove(at: index)
        sessionOrder[session] = order.isEmpty ? nil : order
        if frontedTabs[session] == tab.id {
            frontedTabs[session] = order.isEmpty ? nil : order[min(index, order.count - 1)]
        }
        if agentFronts[session] == tab.id { agentFronts[session] = nil }
        if agentUsedTabs[session] == tab.id { agentUsedTabs[session] = nil }
        if let address = tab.lastPageURL {
            var closed = closedAddresses[session] ?? []
            closed.append(address)
            closedAddresses[session] = Array(closed.suffix(10))
        }
        notifySession(session)
    }

    private func openWindow(_ url: String, from opener: BrowserTab, background: Bool, userGesture: Bool,
                            retained: BrowserBlockedPopup? = nil) {
        guard userGesture else { return }
        if let session = opener.session {
            let behind = opensBehind(from: opener, session: session)
            let agentsOpener = agentTab(forSession: session) === opener
            if let tab = try? newTab(forSession: session, url: retained == nil ? url : "about:blank",
                                     viewport: opener.viewport ?? .offscreenDefault,
                                     select: !background && !behind,
                                     byAgent: retained?.openedByAgent == true || opener.isDrivenByAgent,
                                     lentBy: opener.lentBy) {
                tab.inherit(from: opener, retained: retained)
                if retained != nil { connection?.send(.navigate(tab: tab.id, url: url)) }
                if !background { placeOpened(tab, behind: behind, agentsOpener: agentsOpener, session: session) }
                opener.receive(.openedTab(tab: opener.id, newTab: tab.id, url: url))
                return
            }
        }
        guard retained == nil else { return }
        connection?.send(.navigate(tab: opener.id, url: url))
        opener.receive(.openedTab(tab: opener.id, newTab: nil, url: url))
    }

    func openFromPage(_ url: String, in opener: BrowserTab, background: Bool) {
        openWindow(url, from: opener, background: background, userGesture: true)
    }

    private func adoptPopup(_ id: BrowserTabID, opener: BrowserTab?, url: String, background: Bool) {
        let retained = opener?.blockedPopupRequests.first { $0.id == id }
        opener?.forgetBlockedPopup(id)
        guard tabs[id] == nil else { return }
        guard let opener, let session = opener.session, hasRoom(forSession: opener.lentBy ?? session) else {
            connection?.send(.close(tab: id))
            guard let opener, retained == nil else { return }
            connection?.send(.navigate(tab: opener.id, url: url))
            opener.receive(.openedTab(tab: opener.id, newTab: nil, url: url))
            return
        }
        let behind = opensBehind(from: opener, session: session)
        let agentsOpener = agentTab(forSession: session) === opener
        let tab = BrowserTab(id: id, client: self, session: session, key: UUID())
        tab.viewport = opener.viewport
        tab.toldDrivenByAgent = nil
        tab.carryAudio(from: opener)
        tab.openedByAgent = retained?.openedByAgent == true || opener.isDrivenByAgent
        tab.inherit(from: opener, retained: retained)
        tabs[id] = tab
        sessionOrder[session, default: []].append(id)
        if (!background && !behind) || frontedTabs[session].flatMap({ tabs[$0] }) == nil {
            keepAgentTab(inSession: session, as: id)
            frontedTabs[session] = id
        }
        if !background { placeOpened(tab, behind: behind, agentsOpener: agentsOpener, session: session) }
        opener.receive(.openedTab(tab: opener.id, newTab: id, url: url))
        reschedule()
        notifySession(session)
    }

    private func placeOpened(_ tab: BrowserTab, behind: Bool, agentsOpener: Bool, session: UUID) {
        guard agentsOpener else { return }
        agentFronts[session] = behind ? tab.id : nil
    }

    private func handleExternalApp(_ request: BrowserExternalAppRequest, on tab: BrowserTab) {
        func report(_ outcome: BrowserExternalAppOutcome, app: String? = nil) {
            tab.receive(.externalAppHandled(tab: tab.id, url: request.url, app: app, outcome: outcome))
        }
        let lastInput = [tab.lastPersonInput, tab.lastAgentActivity].compactMap { $0 }.max()
        if let last = tab.lastExternalAppRequest, lastInput.map({ $0 < last }) ?? true { return report(.ignored) }
        tab.lastExternalAppRequest = .now
        guard let url = URL(string: request.url), let scheme = url.scheme?.lowercased(), let app = externalApps.appName(for: url)
        else { return report(.noApp) }
        let byAgent = tab.isDrivenByAgent || (tab.openedByAgent && tab.lastPersonInput == nil)
        if !tab.isDrivenByRemote,
           BrowserExternalAppPolicy.opensWithoutAsking(scheme: scheme, remembered: request.remembered, byAgent: byAgent) {
            externalApps.open(url)
            return report(.opened, app: app)
        }
        tab.externalAppQuestion = BrowserExternalAppQuestion(
            url: request.url, origin: request.origin, app: app,
            offersAlwaysAllow: BrowserExternalAppPolicy.mayRemember(origin: request.origin), byAgent: byAgent)
        report(.asked, app: app)
        personWaitChanged(tab)
    }

    fileprivate func answer(_ question: BrowserExternalAppQuestion, open: Bool, alwaysAllow: Bool, on tab: BrowserTab) {
        guard open, let url = URL(string: question.url), let scheme = url.scheme?.lowercased() else { return }
        if alwaysAllow, question.offersAlwaysAllow {
            connection?.send(.allowExternalApp(tab: tab.id, origin: question.origin, scheme: scheme))
        }
        externalApps.open(url)
    }

    private func remember(_ session: UUID) {
        let open = tabs(forSession: session)
        let fronted = tab(forSession: session)
        let kept = open.filter { $0.lastPageURL != nil && !$0.isClosing }
        guard !kept.isEmpty else { return }
        remembered[session] = BrowserRememberedTabs(
            addresses: kept.compactMap(\.lastPageURL),
            keys: kept.map(\.key),
            titles: kept.map(\.title),
            favicons: kept.map(\.favicon),
            fronted: kept.firstIndex { $0 === fronted } ?? 0
        )
    }

    private func notifySession(_ session: UUID) {
        for observer in (sessionObservers[session] ?? [:]).values { observer() }
    }

    private func currentConnection() throws -> any BrowserHostConnection {
        if let connection { return connection }
        let connection = try launcher()
        launchCount += 1
        connection.eventHandler = { [weak self, weak connection] event in
            guard let self, let connection, self.connection === connection else { return }
            self.handle(event)
        }
        self.connection = connection
        onHostStateChange?(true)
        return connection
    }

    private func scheduleIdleShutdown() {
        idleTask?.cancel()
        let grace = idleGrace
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: grace)
            guard !Task.isCancelled, let self, self.tabs.isEmpty else { return }
            self.shutdownHost()
        }
    }

    private func agentVisibleUntil(_ tab: BrowserTab) -> ContinuousClock.Instant? {
        guard !tab.releaseAfterScheduledRun, tab.session != nil, tab.visiblePanelCount == 0 else { return nil }
        guard let since = tab.lastAgentActivity ?? (tab.wasPanelAttached || tab.pendingAddress != nil ? nil : tab.openedAt)
        else { return nil }
        return max(since, tab.openedAt) + agentVisibleWindow
    }

    private func updateVisibility(of tab: BrowserTab, now: ContinuousClock.Instant) {
        let shown = tab.session == nil || tab.visiblePanelCount > 0 || tab.isRemotelyWatched
            || (agentVisibleUntil(tab).map { now < $0 } ?? false)
        guard shown != tab.isShown else { return }
        tab.isShown = shown
        connection?.send(.visibility(tab: tab.id, isHidden: !shown))
        if shown { wake(tab) }
    }

    private func reschedule() {
        retentionTask?.cancel()
        retentionTask = nil
        let now = ContinuousClock.now
        var earliest: ContinuousClock.Instant?
        for tab in tabs.values {
            updateVisibility(of: tab, now: now)
            if tab.isShown, let hideAt = agentVisibleUntil(tab), hideAt > now {
                earliest = earliest.map { min($0, hideAt) } ?? hideAt
            }
        }
        enforceHiddenBudget()
        guard let earliest else { return }
        retentionTask = Task { [weak self] in
            try? await Task.sleep(until: earliest, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.reschedule()
        }
    }

    private func handle(_ event: BrowserHostEvent) {
        if !releasingBrowsers.isEmpty, let id = event.tab, releasingBrowsers.contains(id) {
            if case .browserReleased = event { releasingBrowsers.remove(id) }
            return
        }
        switch event {
        case .demotionReady(let id):
            guard let tab = tabs[id], tab.isDiscardAsked else { return }
            tab.isDiscardAsked = false
            guard (!tab.demotedByIdleSweep || isMemorySaverOn), tab.demotionNavigation == tab.navigations, let address = tab.currentURL,
                  !carriesFilledValue(address),
                  let candidate = tab.memorySaverCandidate(now: .now, hasChromiumWindow: chromiumWindows.contains { $0.tab == id },
                                                           retryAfter: memorySaverTiming.retryAfter),
                  !candidate.isProtected else {
                enforceHiddenBudget()
                return
            }
            releasingBrowsers.insert(id)
            connection?.send(.releaseBrowser(tab: id))
            tab.holdUntilShown(address, title: tab.title, favicon: tab.favicon)
            tab.devTools.browserReleased()
            tab.receive(.discarded(tab: id))
            if let session = tab.session { notifySession(session) }
        case .discardRefused(let id, _):
            tabs[id]?.receive(event)
            enforceHiddenBudget()
        case .ready(let processID, let engine, let accelerated):
            hostProcessID = processID
            hostEngine = engine
            acceleratedPaint = accelerated
        case .chromiumWindow(let isShown, let titles, let kinds, let ids, let owners):
            let titles = isShown ? (titles ?? [""]) : []
            let before = chromiumWindows
            chromiumWindows = titles.indices.map { index in
                func value<T>(_ list: [T]?) -> T? { list.flatMap { $0.indices.contains(index) ? $0[index] : nil } }
                var window = BrowserChromiumWindow(title: titles[index],
                                                   kind: value(kinds).flatMap(BrowserChromiumWindow.Kind.init) ?? .passkey,
                                                   id: value(ids) ?? 0, tab: value(owners).flatMap { $0 >= 0 ? $0 : nil })
                window.isPersons = isPersonsPrint(window, before: before)
                return window
            }
            let printedBefore = printTab
            func hasUnnamedPrint(_ windows: [BrowserChromiumWindow]) -> Bool { windows.contains { $0.kind == .print && $0.tab == nil } }
            if !hasUnnamedPrint(chromiumWindows) { printTab = nil }
            else if !hasUnnamedPrint(before) { printTab = printOpener(at: .now) }
            onChromiumWindowsChange?()
            for window in chromiumWindows where window.kind == .print && !window.isPersons
                && !before.contains(where: { $0.id == window.id && $0.tab == window.tab }) {
                window.tab.flatMap { tabs[$0] }?.receive(event)
            }
            if before != chromiumWindows {
                let owners = (before + chromiumWindows).compactMap(\.tab) + [printedBefore, printTab].compactMap { $0 }
                let changed = Set(owners).compactMap { tabs[$0] }
                changed.forEach(holdChanged)
                Set(changed.compactMap(\.session)).forEach(notifySession)
                onPersonWaitsChange?()
            }
        case .cookiesImported(let request, let count):
            cookieImports.removeValue(forKey: request)?.resume(returning: count)
        case .terminated(let reason):
            for waiting in cookieImports.values { waiting.resume(returning: -1) }
            cookieImports.removeAll()
            releasingBrowsers.removeAll()
            chromiumWindows = []
            printTab = nil
            onChromiumWindowsChange?()
            Set(tabs.values.compactMap(\.lentBy)).forEach(takeBackTabs)
            connection = nil
            isHostEnding = false
            hostProcessID = nil
            lastTermination = reason
            onHostEnded?()
            idleTask?.cancel()
            idleTask = nil
            retentionTask?.cancel()
            retentionTask = nil
            let sessions = Array(sessionOrder.keys)
            for session in sessions { remember(session) }
            for tab in tabs.values {
                if let session = tab.session { noteDeparture(of: tab, from: session, .reopened(key: tab.key, cause: .hostEnded)) }
            }
            let orphaned = tabs.values
            tabs.removeAll()
            sessionOrder.removeAll()
            frontedTabs.removeAll()
            agentFronts.removeAll()
            agentUsedTabs.removeAll()
            orphaned.forEach { $0.receive(event) }
            orphaned.forEach { onTabClosed?($0.id) }
            sessions.forEach(notifySession)
            onPersonWaitsChange?()
            onHostStateChange?(false)
        case .failed(_, let id?, _):
            guard let tab = tabs[id] else { return }
            tab.receive(event)
            if let session = tab.session { notifySession(session) }
        case .failed:
            tabs.values.forEach { $0.receive(event) }
        case .address(let id, _), .title(let id, _), .favicon(let id, _, _):
            guard let tab = tabs[id] else { return }
            tab.receive(event)
            noteHistory(event, of: tab)
            if let session = tab.session { notifySession(session) }
        case .loadError(let id, let url, let code, _):
            guard let tab = tabs[id] else { return }
            tab.receive(event)
            if code != -3 {
                tab.failedAddress = url
                tab.typedNavigation = false
            }
        case .loadEnd(let id, _, _):
            tabs[id]?.receive(event)
            tabs[id]?.failedAddress = nil
        case .newDocument(let id, _):
            guard let tab = tabs[id] else { return }
            let wasAudible = tab.isAudible
            tab.receive(event)
            noteHistory(event, of: tab)
            if wasAudible, let session = tab.session { notifySession(session) }
        case .audible(let id):
            guard let tab = tabs[id], !tab.isAudible else { return }
            tab.receive(event)
            if let session = tab.session { notifySession(session) }
        case .discarded(let id):
            guard let tab = tabs[id] else { return }
            tab.receive(event)
            if tab.isShown || tab.isPanelAttached || !isMemorySaverOn { wake(tab) }
            if let session = tab.session { notifySession(session) }
        case .responsiveness(let id, _), .pageCrashed(let id, _, _, _):
            guard let tab = tabs[id] else { return }
            let before = (tab.unresponsive, tab.isAudible)
            tab.receive(event)
            if (tab.unresponsive, tab.isAudible) != before, let session = tab.session { notifySession(session) }
        case .loading(let id, let isLoading, _, _):
            guard let tab = tabs[id] else { return }
            let changed = tab.isLoading != isLoading
            tab.receive(event)
            if !isLoading {
                releaseScheduledTabIfIdle(tab)
                enforceHiddenBudget()
            }
            if changed, let session = tab.session { notifySession(session) }
        case .newWindow(let id, let url, let background, let userGesture):
            guard let tab = tabs[id] else { return }
            tab.receive(event)
            openWindow(url, from: tab, background: background, userGesture: userGesture)
        case .externalApp(let id, let request):
            guard let tab = tabs[id] else { return }
            handleExternalApp(request, on: tab)
        case .javaScriptDialog(let id, _), .javaScriptDialogReset(let id):
            guard let tab = tabs[id] else { return }
            let asked = tab.closeQuestion
            tab.receive(event)
            if tab.closeQuestion != asked, let session = tab.session { notifySession(session) }
        case .popupOpened(let id, let openerID, let url, let background):
            adoptPopup(id, opener: tabs[openerID], url: url, background: background)
        case .download(let id, let download):
            guard let tab = tabs[id] else { return }
            tab.receive(event)
            onDownload?(tab, download)
            if let session = tab.session {
                for observer in (downloadObservers[session] ?? [:]).values { observer(tab, download) }
            }
            if ![.started, .inProgress].contains(download.state), tab.lastPageURL == nil,
               let opener = tabs.values.first(where: { $0.openedTabs.contains(tab.id) }) {
                select(opener)
                close(tab)
            }
        case .remoteDownloadStopped(let id, let fileName):
            guard let tab = tabs[id] else { return }
            if tab.lastPageURL == nil, let opener = tabs.values.first(where: { $0.openedTabs.contains(tab.id) }) {
                select(opener)
                close(tab)
                opener.receive(.remoteDownloadStopped(tab: opener.id, fileName: fileName))
            } else {
                tab.receive(event)
            }
        case .closed(let id):
            guard !isHostEnding, let tab = tabs[id] else { return }
            let departure: BrowserTabDeparture = tab.isClosing ? .closedByPerson : .closedByPage
            tab.receive(event)
            close(tab, as: departure)
        default:
            if let id = event.tab { tabs[id]?.receive(event) }
        }
    }

    private func noteHistory(_ event: BrowserHostEvent, of tab: BrowserTab) {
        guard let addressHistory, tab.session.flatMap({ profileSummary?($0).kind }) != .ephemeral else { return }
        switch event {
        case .address(_, let url), .newDocument(_, let url):
            if carriesFilledValue(url) { return }
        case .title(_, let title):
            if carriesFilledValue(title) || tab.currentURL.map(carriesFilledValue) == true { return }
        default:
            break
        }
        switch event {
        case .address(_, let url):
            guard !BrowserURLPolicy.sameAddress(url, tab.visitedAddress) else { return }
            tab.visitedAddress = url
            let typed = tab.typedNavigation
            tab.typedNavigation = false
            if let failed = tab.failedAddress, BrowserURLPolicy.sameAddress(failed, url) {
                tab.failedAddress = nil
                return
            }
            addressHistory.noteVisit(url, typed: typed)
        case .newDocument(_, let url):
            guard tab.typedNavigation, BrowserURLPolicy.sameAddress(url, tab.visitedAddress) else { return }
            tab.typedNavigation = false
            addressHistory.noteVisit(url, typed: true)
        case .title(_, let title):
            if let url = tab.currentURL, title != url { addressHistory.noteTitle(title, of: url) }
        case .favicon(_, _, let png):
            if let url = tab.currentURL { addressHistory.noteIcon(png, of: url) }
        default:
            break
        }
    }
}

struct BrowserBlockedPopup: Identifiable, Equatable {
    let id: BrowserTabID
    let url: String
    let openedByAgent: Bool
    let drivenByRemote: Bool
    let refusedDownloads: Bool
}

@MainActor
final class BrowserTab {
    let id: BrowserTabID
    let key: UUID
    fileprivate(set) var session: UUID?
    fileprivate(set) var lentBy: UUID?
    fileprivate var isSetupAskSettled: Bool { vaultSetupAsk == nil || vaultSetupAsk?.answer != nil }
    private weak var client: BrowserHostClient?
    private(set) var isClosed = false
    private(set) var currentURL: String?
    private(set) var navigations = 0
    private(set) var lastPageURL: String?
    private(set) var pendingAddress: String?
    fileprivate(set) var viewport: BrowserViewport?
    private(set) var emulation: BrowserViewportEmulation?
    private(set) var emulatedColorScheme: String?
    private var ownViewport: BrowserViewport?
    private var browserIdentity: (major: String, brands: [JSONValue])?
    var onEmulationChange: (() -> Void)?
    private(set) var handoff: BrowserHandoff?
    var onHandoffChange: (() -> Void)?
    private(set) var vaultSetupAsk: BrowserVaultSetupAsk?
    var onVaultSetupAskChange: (() -> Void)?
    private(set) var title = ""
    private(set) var titleAddress: String?
    private(set) var isLoading = false
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var zoomPercent = 100
    private(set) var isMuted = false
    private(set) var isAudible = false
    fileprivate(set) var mutedByPerson: Bool?
    var audio: BrowserTabAudio? {
        guard isAudible else { return nil }
        return isMuted ? .muted : .playing
    }
    private(set) var hasDevToolsWindow = false
    var unresponsive: BrowserTabUnresponsiveness? {
        if hangReported, waitedUntil.map({ ContinuousClock.now >= $0 }) ?? true { return .hangMonitor }
        return unanswered.map { .unanswered(method: $0) }
    }
    fileprivate var hangReported = false
    fileprivate var waitedUntil: ContinuousClock.Instant?
    private var unanswered: String?
    private var rendererCheck: Task<Bool, Never>?
    private(set) var crash: BrowserTabCrash?
    private(set) var openFailure: BrowserTabOpenFailure?
    private(set) var loadError: BrowserTabLoadError?
    private var standingLoadError: BrowserTabLoadError?
    private(set) var openedTabs: Set<BrowserTabID> = []
    private(set) var linkGroup = UUID()
    let vaultFills = BrowserVaultFills()
    private(set) var permissionPrompt: BrowserPermissionPrompt?
    private(set) var permissionByAgent = false
    fileprivate(set) var externalAppQuestion: BrowserExternalAppQuestion?
    private(set) var blockedPopupRequests: [BrowserBlockedPopup] = []
    var blockedPopups: [String] { blockedPopupRequests.map(\.url) }
    fileprivate var openingBlockedPopups: Set<BrowserTabID> = []
    private(set) var popupsAllowed = false
    fileprivate(set) var lastPersonInput: ContinuousClock.Instant? {
        didSet {
            tellDrivenByAgent()
            client?.holdChanged(self)
        }
    }
    fileprivate(set) var lastPersonUse: ContinuousClock.Instant?
    fileprivate var visitedAddress: String?
    fileprivate var typedNavigation = false
    fileprivate var failedAddress: String?
    fileprivate(set) var hasPanelKeyboard = false
    private(set) var javaScriptDialog: BrowserJavaScriptDialog?
    private(set) var dialogByAgent = false
    private(set) var fileDialog: BrowserFileDialog?
    private(set) var fileDialogByAgent = false
    fileprivate var lastExternalAppRequest: ContinuousClock.Instant?
    fileprivate(set) var isClosing = false
    private(set) var closeQuestion: BrowserJavaScriptDialog?
    fileprivate var closeRequests = 0
    private(set) var isPasswordFieldFocused = false
    private(set) var editableField: BrowserEditableField?
    private(set) var editableFocusCount = 0
    private(set) var editableFieldReports = 0
    private(set) var favicon: Data?
    private var faviconHost: String?
    fileprivate(set) var panelCount = 0
    fileprivate(set) var occludedPanelCount = 0
    fileprivate(set) var wasPanelAttached = false
    fileprivate(set) var wasOnScreen = false
    fileprivate(set) var openedByAgent = false {
        didSet { tellDrivenByAgent() }
    }
    private(set) var agentOpenedFile: String?
    fileprivate(set) var isRemotelyWatched = false
    private var lastRemoteInput: ContinuousClock.Instant?
    fileprivate(set) var remoteOpener = false
    fileprivate var openerRefusedDownloads = false
    private var lastAgentInput: ContinuousClock.Instant?
    private var agentInputBefore: ContinuousClock.Instant??
    private var refusesDownloads = false
    private var restoringBrowserSettings = false
    private var browserFocused = false
    private var accessibilityEnabled = false
    fileprivate var toldDrivenByAgent: Bool? = false
    private var emulationBeforeRemote: BrowserViewportEmulation??
    private var heldForRemote: BrowserViewportEmulation?
    private var remoteSize: BrowserViewportEmulation??
    private var remoteSizeAfterHold: BrowserViewportEmulation??
    private var emulationChanges: Task<Void, Never>?
    private(set) var emulationRevision: UInt64 = 0
    private var metricsOwed = false
    private(set) var holdsLayout = false
    fileprivate(set) var revisits = 0
    fileprivate(set) var lastAgentActivity: ContinuousClock.Instant? {
        didSet {
            tellDrivenByAgent()
            client?.holdChanged(self)
        }
    }
    fileprivate let openedAt = ContinuousClock.now
    private(set) var lastViewFrameAt: ContinuousClock.Instant?
    private(set) var lastViewFrameSequence: UInt64 = 0
    private(set) var minimumValidFrameSequence: UInt64 = 0
    fileprivate(set) var isShown = true {
        didSet {
            guard isShown != oldValue else { return }
            hiddenSince = isShown ? nil : .now
            if isShown { demotionNavigation = nil }
        }
    }

    private(set) var isDiscarded = false
    fileprivate var isDiscardAsked: Bool {
        get { discardAskedAt.map { ContinuousClock.now - $0 < Self.discardAnswerWait } ?? false }
        set { discardAskedAt = newValue ? .now : nil }
    }
    private var discardAskedAt: ContinuousClock.Instant?
    nonisolated static let discardAnswerWait: Duration = .seconds(15)
    private var discardRefusedAt: SuspendingClock.Instant?
    private(set) var discardRefusal: String?
    private(set) var hiddenSince: SuspendingClock.Instant?
    private enum Restore { case none, waiting, loading }
    private var restore = Restore.none
    private var documentStartedAt = ContinuousClock.now
    private var hadPersonEdits = false
    private(set) var backgroundActivityAt: SuspendingClock.Instant?
    fileprivate var demotedByIdleSweep = false
    fileprivate var demotionNavigation: Int?
    fileprivate var releaseAfterScheduledRun = false
    private var activeDownloads: Set<Int> = []
    fileprivate var isInAgentTurn = false {
        didSet {
            client?.holdChanged(self)
            if oldValue, !isInAgentTurn { onAgentCue?(nil) }
        }
    }
    fileprivate(set) var isAgentHolding = false
    fileprivate var heldSince: ContinuousClock.Instant?
    var onHoldChange: (() -> Void)?
    private var agentObservers: [UUID: () -> Void] = [:]
    static var agentDrivingWindow: Duration = .seconds(4)
    private var agentTurnEndedAt: SuspendingClock.Instant?
    weak var panel: AnyObject?
    var eventHandler: ((BrowserHostEvent) -> Void)?
    var onAgentActivity: (() -> Void)?
    var onAgentCue: ((BrowserAgentCue?) -> Void)?
    private var observers: [UUID: (BrowserHostEvent) -> Void] = [:]
    private(set) lazy var devTools: BrowserDevToolsClient = {
        let devTools = BrowserDevToolsClient { [weak self] message in
            guard let self, !self.isClosed, self.openFailure == nil else { return false }
            if self.pendingAddress != nil { self.client?.openIfPending(self) }
            self.client?.send(.devTools(tab: self.id, message: message))
            return self.client?.isHostRunning == true
        }
        devTools.onTimeout = { [weak self] method in self?.devToolsTimedOut(method) }
        devTools.onAnswer = { [weak self] method in self?.devToolsAnswered(method) }
        return devTools
    }()

    static func needsRenderer(_ method: String) -> Bool {
        !["Page.navigate", "Page.reload", "Page.navigateToHistoryEntry", "Page.getNavigationHistory"].contains(method)
            && !method.hasPrefix("Target.") && !method.hasPrefix("Browser.")
    }

    fileprivate func wait(until deadline: ContinuousClock.Instant) {
        unanswered = nil
        if hangReported { waitedUntil = deadline }
    }

    private func devToolsTimedOut(_ method: String) {
        guard !isClosed, unanswered == nil, rendererCheck == nil, Self.needsRenderer(method), !navigationHoldsCalls else {
            return
        }
        checkRenderer(after: method)
    }

    private var requestMark: Int?

    var navigationHoldsCalls: Bool {
        guard let requestMark,
              let pending = devTools.pendingNavigation()
        else { return false }
        return requestMark > pending.index
    }

    var navigationRequestSent: Bool? {
        client?.reportsNavigationRequests == true ? navigationHoldsCalls : nil
    }

    @discardableResult
    private func checkRenderer(after method: String) -> Task<Bool, Never> {
        if let rendererCheck { return rendererCheck }
        let wait = client?.rendererCheckWait ?? .seconds(5)
        let check = Task { @MainActor [weak self] in
            let answered: Bool
            do {
                _ = try await self?.devTools.send("Runtime.evaluate", ["expression": .string("0")], timeout: wait)
                answered = true
            } catch BrowserDevToolsError.timedOut {
                answered = false
            } catch {
                answered = true
            }
            guard let self else { return answered }
            self.rendererCheck = nil
            if !answered, !self.isClosed, self.unanswered == nil {
                self.unanswered = method
                self.client?.pageDidNotAnswer(self)
            }
            return answered
        }
        rendererCheck = check
        return check
    }

    func rendererAnswered(after method: String) async -> Bool? {
        guard !isClosed, Self.needsRenderer(method), !navigationHoldsCalls else { return nil }
        if rendererCheck == nil, unanswered != nil { return false }
        return await checkRenderer(after: method).value
    }

    private func devToolsAnswered(_ method: String) {
        guard unanswered != nil, Self.needsRenderer(method) else { return }
        unanswered = nil
        client?.pageDidNotAnswer(self)
    }

    init(id: BrowserTabID, client: BrowserHostClient, session: UUID? = nil, key: UUID = UUID()) {
        self.id = id
        self.client = client
        self.session = session
        self.key = key
    }

    var isPanelAttached: Bool { panelCount > 0 }
    var visiblePanelCount: Int { panelCount - occludedPanelCount }

    func send(_ command: BrowserHostCommand) {
        guard !isClosed else { return }
        var answered: BrowserHostEvent?
        switch command {
        case .focus(_, let focused):
            browserFocused = focused
        case .accessibility(_, let enabled):
            accessibilityEnabled = enabled
        case .navigation(_, .reload) where pendingAddress != nil:
            client?.openIfPending(self)
            return
        case .resize(_, let viewport):
            self.viewport = viewport
            if emulation == nil { ownViewport = viewport }
        case .mouse(_, let input) where input.kind == .down:
            lastPersonInput = .now
            lastPersonUse = .now
            tellDownloads()
        case .key(_, let input) where input.kind == .rawDown:
            lastPersonInput = .now
            lastPersonUse = .now
            tellDownloads()
        case .key(_, let input) where input.kind == .character:
            hadPersonEdits = true
        case .composition(_, .commit):
            lastPersonUse = .now
            hadPersonEdits = true
        case .wheel, .drag, .composition:
            lastPersonUse = .now
        case .edit(_, .paste), .edit(_, .cut), .edit(_, .delete), .edit(_, .undo), .edit(_, .redo):
            hadPersonEdits = true
        case .javaScriptDialogResult(_, let dialog, let accepted, _):
            if dialog == closeQuestion?.id {
                closeQuestion = nil
                if !accepted {
                    isClosing = false
                    client?.closeStayed(self)
                }
            }
            if dialog == javaScriptDialog?.id {
                javaScriptDialog = nil
                answered = .dialogClosed(tab: id, dialog: dialog)
            }
        case .fileDialogResult(_, let dialog, _) where dialog == fileDialog?.id:
            fileDialog = nil
            answered = .dialogClosed(tab: id, dialog: dialog)
        case .permissionResult(_, let prompt, _) where prompt == permissionPrompt?.id:
            permissionPrompt = nil
            answered = .permissionPromptDismissed(tab: id, prompt: prompt)
        default:
            break
        }
        client?.send(command)
        if let answered {
            deliver(answered)
            client?.personWaitChanged(self)
        }
    }

    func notePersonInput(edits: Bool = false, remote: Bool = false) {
        let now = ContinuousClock.now
        demotionNavigation = nil
        lastPersonInput = now
        lastPersonUse = now
        agentOpened = nil
        onAgentCue?(nil)
        if remote { lastRemoteInput = now }
        if edits { hadPersonEdits = true }
        tellDownloads()
    }

    func noteEditableFieldTapped(reportsBefore reports: Int) {
        guard let field = editableField, reports == editableFieldReports, !isClosed else { return }
        receive(.editableField(tab: id, kind: field.rawValue, focusMoved: true))
    }

    var isDrivenByRemote: Bool {
        if let remote = lastRemoteInput { return remote == lastPersonInput }
        return remoteOpener && lastPersonInput == nil
    }

    var lastInput: ContinuousClock.Instant? {
        [lastPersonInput, lastAgentInput].compactMap { $0 }.max()
    }

    var remoteInputIsLast: Bool {
        guard let remote = lastRemoteInput, remote == lastPersonInput else { return false }
        return lastAgentInput.map { $0 < remote } ?? true
    }

    func noteAgentOpened(_ address: String) {
        agentOpenedFile = BrowserAgentWorkspaceFile.realPath(ofFileAddress: address)
        agentOpened = (address, .now)
    }

    private var agentOpened: (address: String, at: ContinuousClock.Instant)?

    private func forgetAgentOpened(unless address: String) {
        if let agentOpened, !BrowserURLPolicy.sameAddress(agentOpened.address, address) { self.agentOpened = nil }
    }

    var agentDownloadAddress: String? {
        if let agentOpened, lastAgentInput.map({ agentOpened.at >= $0 }) ?? true { return agentOpened.address }
        return currentURL
    }

    var agentActedLast: Bool { agentOpened != nil || downloadsAreAgents }

    var downloadsAreAgents: Bool {
        if let agent = lastAgentInput { return lastPersonInput.map { agent > $0 } ?? true }
        return openedByAgent && lastPersonInput == nil
    }

    func isAgentOpenedFile(_ address: String) -> Bool {
        guard let agentOpenedFile else { return false }
        return BrowserAgentWorkspaceFile.realPath(ofFileAddress: address) == agentOpenedFile
    }

    func showAgentCue(_ cue: BrowserAgentCue) {
        onAgentCue?(cue)
    }

    func noteAgentInput() {
        agentInputBefore = .some(lastAgentInput)
        lastAgentInput = .now
        client?.noteAgentActivity(on: self)
        tellDownloads()
    }

    func undoAgentInput() {
        guard let before = agentInputBefore else { return }
        agentInputBefore = nil
        lastAgentInput = before
        tellDownloads()
    }

    fileprivate func inherit(from opener: BrowserTab, retained: BrowserBlockedPopup? = nil) {
        remoteOpener = retained?.drivenByRemote == true || opener.isDrivenByRemote
        openerRefusedDownloads = retained?.refusedDownloads == true || opener.refusesDownloads
        tellDownloads()
        linkGroup = opener.linkGroup
        lentBy = opener.lentBy
        if opener.vaultFills.showsScriptedDocument { vaultFills.noteScript(in: nil) }
    }

    var linkedTabs: [BrowserTab] { client?.tabs(linkedTo: self) ?? [] }

    private func noteDocumentStarted() {
        let reached = linkedTabs.contains { $0.vaultFills.showsScriptedDocument }
        vaultFills.documentStarted(reachedFromLinkedTab: reached)
        guard reached else { return }
        Task { [weak self] in
            guard let devTools = self?.devTools,
                  let frame = try? await VaultPageScripts.shownFrame(devTools, timeout: .seconds(5)) else { return }
            self?.vaultFills.noteScriptedDocument(frame.loaderID)
        }
    }

    private var refusesDownloadsNow: Bool {
        if let remote = lastRemoteInput, remote == lastPersonInput { return lastAgentInput.map { $0 < remote } ?? true }
        return openerRefusedDownloads && lastPersonInput == nil && lastAgentInput == nil
    }

    fileprivate func tellDownloads() {
        let refuses = refusesDownloadsNow
        guard refuses != refusesDownloads else { return }
        refusesDownloads = refuses
        client?.send(.refuseDownloads(tab: id, isRefused: refuses))
    }

    fileprivate func restoreBrowserSettings() {
        if browserFocused { client?.send(.focus(tab: id, isFocused: true)) }
        if accessibilityEnabled { client?.send(.accessibility(tab: id, isEnabled: true)) }
        if refusesDownloads { client?.send(.refuseDownloads(tab: id, isRefused: true)) }
        if isDrivenByAgent { client?.send(.drivenByAgent(tab: id, isDriven: true)) }
        if isMuted { client?.send(.audioMuted(tab: id, isMuted: true)) }
        guard emulation != nil || emulatedColorScheme != nil else { return }
        restoringBrowserSettings = true
        _ = queueEmulationChange {
            defer { self.restoringBrowserSettings = false }
            guard !self.isClosed, self.pendingAddress == nil else { return }
            if let emulation = self.emulation { try? await self.applyEmulation(emulation) }
            if let scheme = self.emulatedColorScheme { try await self.emulateColorScheme(scheme) }
        }
    }

    func setMuted(_ muted: Bool) {
        mutedByPerson = muted
        if applyMuted(muted) { client?.audioChanged(self) }
    }

    fileprivate func carryAudio(from tab: BrowserTab) {
        mutedByPerson = tab.mutedByPerson
        applyMuted(tab.isMuted)
    }

    @discardableResult
    fileprivate func followAgentMute() -> Bool {
        guard mutedByPerson == nil, let client else { return false }
        if !client.mutesAgentTabs { return applyMuted(false) }
        return isDrivenByAgent && applyMuted(true)
    }

    @discardableResult
    private func applyMuted(_ muted: Bool) -> Bool {
        guard !isClosed, muted != isMuted else { return false }
        isMuted = muted
        client?.send(.audioMuted(tab: id, isMuted: muted))
        return true
    }

    private func tellDrivenByAgent() {
        followAgentMute()
        let driven = isDrivenByAgent
        guard driven != toldDrivenByAgent else { return }
        toldDrivenByAgent = driven
        client?.send(.drivenByAgent(tab: id, isDriven: driven))
    }

    func sizeForRemote(_ emulation: BrowserViewportEmulation?) {
        if isAgentHolding {
            remoteSizeAfterHold = .some(emulation)
            remoteSize = nil
            return
        }
        remoteSizeAfterHold = nil
        let queued = remoteSize != nil
        remoteSize = .some(emulation)
        guard !queued else { return }
        let earlier = emulationChanges
        emulationRevision &+= 1
        let revision = emulationRevision
        emulationChanges = Task { @MainActor [weak self] in
            await earlier?.value
            defer {
                if let self, self.emulationRevision == revision { self.emulationChanges = nil }
            }
            guard let self, let asked = self.remoteSize else { return }
            self.remoteSize = nil
            if self.isAgentHolding {
                if self.remoteSizeAfterHold == nil { self.remoteSizeAfterHold = .some(asked) }
                return
            }
            self.heldForRemote = asked
            if let asked {
                if self.emulation?.owner != .remote { self.emulationBeforeRemote = .some(self.emulation) }
                try? await self.applyEmulation(asked)
            } else {
                guard let before = self.emulationBeforeRemote else { return }
                self.emulationBeforeRemote = nil
                guard self.emulation?.owner == .remote else { return }
                try? await self.applyEmulation(before?.owner == .agent && !self.isInAgentTurn ? nil : before)
            }
        }
    }

    fileprivate func sizeForRemoteAfterHold() {
        guard case let .some(asked) = remoteSizeAfterHold else { return }
        sizeForRemote(asked)
    }

    func waitForEmulation() async {
        while true {
            let revision = emulationRevision
            guard let pending = emulationChanges else { return }
            await pending.value
            if emulationRevision == revision && remoteSize == nil { return }
        }
    }

    func noteTypedNavigation() {
        typedNavigation = true
    }

    func isAgentDriving(now: ContinuousClock.Instant = .now) -> Bool {
        agentDrivingRemaining(now: now) != nil
    }

    func agentDrivingRemaining(now: ContinuousClock.Instant = .now) -> Duration? {
        guard let last = lastAgentActivity else { return nil }
        let left = Self.agentDrivingWindow - (now - last)
        return left > .zero ? left : nil
    }

    func addAgentObserver(_ observer: @escaping () -> Void) -> UUID {
        let token = UUID()
        agentObservers[token] = observer
        return token
    }

    func removeAgentObserver(_ token: UUID) {
        agentObservers[token] = nil
    }

    fileprivate func tellAgentObservers() {
        for observer in agentObservers.values { observer() }
    }

    var isDrivenByAgent: Bool {
        if let agent = lastAgentActivity { return lastPersonInput.map { agent > $0 } ?? true }
        return openedByAgent && lastPersonInput == nil
    }

    fileprivate func leaveAgentTurn() {
        if isInAgentTurn { agentTurnEndedAt = .now }
        isInAgentTurn = false
    }

    func takeControl(remote: Bool = false) {
        notePersonInput(remote: remote)
    }

    func answerExternalApp(open: Bool, alwaysAllow: Bool) {
        guard let question = externalAppQuestion else { return }
        externalAppQuestion = nil
        client?.answer(question, open: open, alwaysAllow: alwaysAllow, on: self)
        client?.personWaitChanged(self)
    }

    fileprivate func forgetBlockedPopup(_ id: BrowserTabID) {
        blockedPopupRequests.removeAll { $0.id == id }
        openingBlockedPopups.remove(id)
    }

    func close() {
        client?.closeTab(self)
    }

    func select() {
        client?.select(self)
    }

    @discardableResult
    func addEventObserver(_ observer: @escaping (BrowserHostEvent) -> Void) -> UUID {
        let token = UUID()
        observers[token] = observer
        return token
    }

    func removeEventObserver(_ token: UUID) {
        observers[token] = nil
    }

    func answerPermission(_ result: BrowserPermissionResult, to asked: Int? = nil) {
        guard let prompt = permissionPrompt, asked == nil || asked == prompt.id else { return }
        send(.permissionResult(tab: id, prompt: prompt.id, result: result))
    }

    func noteAgentActivity() {
        client?.noteAgentActivity(on: self)
    }

    func askForFrame() {
        client?.askForFrame(of: self)
    }

    func emulate(_ emulation: BrowserViewportEmulation?) async throws {
        try await inEmulationOrder { try await self.applyEmulation(emulation ?? self.heldForRemote) }
    }

    private func inEmulationOrder(_ change: @escaping @MainActor () async throws -> Void) async throws {
        try await queueEmulationChange(change).value
    }

    private func queueEmulationChange(_ change: @escaping @MainActor () async throws -> Void) -> Task<Void, Error> {
        let earlier = emulationChanges
        let work = Task { @MainActor in
            await earlier?.value
            try await change()
        }
        emulationRevision &+= 1
        let revision = emulationRevision
        emulationChanges = Task { @MainActor [weak self] in
            _ = try? await work.value
            if let self, self.emulationRevision == revision { self.emulationChanges = nil }
        }
        return work
    }

    func invalidateSurfaceSequence() {
        minimumValidFrameSequence = max(minimumValidFrameSequence, lastViewFrameSequence)
    }

    private func applyEmulation(_ emulation: BrowserViewportEmulation?) async throws {
        let previousEmulation = self.emulation
        invalidateSurfaceSequence()
        if self.emulation == nil { ownViewport = viewport }
        self.emulation = emulation
        onEmulationChange?()
        let timeout: Duration = .seconds(15)
        metricsOwed = true
        if let emulation {
            _ = try await devTools.send("Emulation.setDeviceMetricsOverride", emulation.deviceMetrics, timeout: timeout)
            metricsOwed = false
            _ = try await devTools.send("Emulation.setTouchEmulationEnabled", emulation.mobile
                ? ["enabled": .bool(true), "maxTouchPoints": .integer(5)] : ["enabled": .bool(false)], timeout: timeout)
            if emulation.mobile {
                let identity = try await readBrowserIdentity()
                _ = try await devTools.send("Emulation.setUserAgentOverride", [
                    "userAgent": .string(BrowserViewportEmulation.phoneUserAgent(chromeMajor: identity.major)),
                    "userAgentMetadata": BrowserViewportEmulation.phoneUserAgentMetadata(brands: identity.brands)
                ], timeout: timeout)
            } else {
                _ = try await devTools.send("Emulation.setUserAgentOverride", ["userAgent": .string("")], timeout: timeout)
            }
        } else {
            _ = try await devTools.send("Emulation.clearDeviceMetricsOverride", timeout: timeout)
            metricsOwed = false
            _ = try await devTools.send("Emulation.setTouchEmulationEnabled", ["enabled": .bool(false)], timeout: timeout)
            _ = try await devTools.send("Emulation.setUserAgentOverride", ["userAgent": .string("")], timeout: timeout)
        }
        if let emulation {
            var size = viewport ?? ownViewport ?? .offscreenDefault
            size.width = Double(emulation.width)
            size.height = Double(emulation.height)
            size.scale = emulation.mobile ? 2 : (ownViewport?.scale ?? size.scale)
            if viewport?.width != size.width || viewport?.height != size.height || viewport?.scale != size.scale {
                send(.resize(tab: id, viewport: size))
            }
        } else if let size = ownViewport {
            let panelSkippedResize = isPanelAttached && previousEmulation.map {
                viewport?.width == Double($0.width) && viewport?.height == Double($0.height)
            } == true
            if !isPanelAttached || panelSkippedResize,
               viewport?.width != size.width || viewport?.height != size.height || viewport?.scale != size.scale {
                send(.resize(tab: id, viewport: size))
            }
        }
        invalidateSurfaceSequence()
    }

    func holdLayout(width: Double, height: Double) async throws {
        try await inEmulationOrder {
            self.invalidateSurfaceSequence()
            self.metricsOwed = true
            self.holdsLayout = true
            do {
                _ = try await self.devTools.send("Emulation.setDeviceMetricsOverride", [
                    "width": .integer(Int64(width)), "height": .integer(Int64(height)),
                    "deviceScaleFactor": .integer(0), "mobile": .bool(false)
                ], timeout: .seconds(15))
            } catch {
                self.holdsLayout = false
                throw error
            }
        }
    }

    func releaseLayout() async {
        holdsLayout = false
        invalidateSurfaceSequence()
        try? await inEmulationOrder {
            try await self.applyOwnMetrics()
            self.invalidateSurfaceSequence()
        }
    }

    func settleMetrics() {
        guard metricsOwed, !holdsLayout else { return }
        Task { @MainActor [weak self] in
            try? await self?.inEmulationOrder { [weak self] in
                guard let self, self.metricsOwed, !self.holdsLayout else { return }
                try await self.applyOwnMetrics()
            }
        }
    }

    private func applyOwnMetrics() async throws {
        if let emulation {
            _ = try await devTools.send("Emulation.setDeviceMetricsOverride", emulation.deviceMetrics, timeout: .seconds(15))
        } else {
            _ = try await devTools.send("Emulation.clearDeviceMetricsOverride", timeout: .seconds(15))
        }
        metricsOwed = false
    }

    func emulateColorScheme(_ scheme: String?) async throws {
        emulatedColorScheme = scheme
        _ = try await devTools.send("Emulation.setEmulatedMedia", [
            "features": .array([.object(["name": .string("prefers-color-scheme"), "value": .string(scheme ?? "")])])
        ], timeout: .seconds(15))
    }

    func handOff(reason: String) -> (handoff: BrowserHandoff, isNew: Bool) {
        if var earlier = handoff, earlier.answer != .turnEnded {
            if earlier.answer == nil {
                earlier.reason = reason
                earlier.outlivedTurn = false
                handoff = earlier
                onHandoffChange?()
            }
            return (earlier, false)
        }
        let new = BrowserHandoff(id: UUID(), reason: reason)
        handoff = new
        onHandoffChange?()
        client?.personWaitChanged(self)
        return (new, true)
    }

    func answerHandoff(_ answer: BrowserHandoff.Answer) {
        guard var waiting = handoff, waiting.answer == nil else { return }
        if waiting.outlivedTurn {
            handoff = nil
            onHandoffChange?()
            client?.personWaitChanged(self)
            client?.onHandoffEndedAfterTurn?(self, waiting.id, answer)
            return
        }
        waiting.answer = answer
        handoff = waiting
        onHandoffChange?()
        client?.personWaitChanged(self)
    }

    func endHandoff() {
        guard let ended = handoff else { return }
        handoff = nil
        onHandoffChange?()
        if ended.answer == nil { client?.personWaitChanged(self) }
    }

    func askToSaveSetup(_ setup: OneTimeCodeSetup, origin: String) -> (ask: BrowserVaultSetupAsk, isNew: Bool) {
        if let earlier = vaultSetupAsk, earlier.setup == setup, earlier.answer != .turnEnded, earlier.answer != .pageMoved {
            return (earlier, false)
        }
        let new = BrowserVaultSetupAsk(id: UUID(), setup: setup, origin: origin)
        vaultSetupAsk = new
        onVaultSetupAskChange?()
        return (new, true)
    }

    func answerSetupAsk(_ answer: BrowserVaultSetupAsk.Answer) {
        guard var waiting = vaultSetupAsk, waiting.answer == nil else { return }
        waiting.answer = answer
        vaultSetupAsk = waiting
        onVaultSetupAskChange?()
    }

    func endSetupAsk() {
        guard vaultSetupAsk != nil else { return }
        vaultSetupAsk = nil
        onVaultSetupAskChange?()
    }

    func endAgentTurnWaits(keepsHandoff: Bool) {
        leaveAgentTurn()
        if var waiting = handoff, waiting.answer == nil {
            if keepsHandoff {
                waiting.outlivedTurn = true
                handoff = waiting
                onHandoffChange?()
            } else {
                answerHandoff(.turnEnded)
            }
        } else {
            endHandoff()
        }
        if vaultSetupAsk?.answer == nil { answerSetupAsk(.turnEnded) } else { endSetupAsk() }
    }

    func endAgentEmulation() async {
        if emulation?.owner == .agent { try? await emulate(nil) }
        if case .some(.some(let before)) = emulationBeforeRemote, before.owner == .agent { emulationBeforeRemote = .some(nil) }
        if emulatedColorScheme != nil { try? await emulateColorScheme(nil) }
        client?.releaseScheduledTabIfIdle(self)
    }

    private func readBrowserIdentity() async throws -> (major: String, brands: [JSONValue]) {
        if let browserIdentity { return browserIdentity }
        let read = try await devTools.send("Runtime.evaluate", [
            "expression": .string("[navigator.userAgent, navigator.userAgentData ? navigator.userAgentData.brands : []]"),
            "returnByValue": .bool(true)
        ], timeout: .seconds(15))
        let values = read["result"]?["value"]?.arrayValue ?? []
        let identity = (major: BrowserViewportEmulation.chromeMajor(in: values.first?.stringValue ?? "") ?? "154",
                        brands: values.count > 1 ? values[1].arrayValue ?? [] : [])
        browserIdentity = identity
        return identity
    }

    fileprivate func memorySaverCandidate(now: SuspendingClock.Instant, hasChromiumWindow: Bool,
                                          retryAfter: Duration) -> BrowserMemorySaver.Candidate? {
        guard session != nil, !isShown, let hiddenSince, restore == .none, !isDiscarded, !isDiscardAsked, !isClosed else { return nil }
        let isProtected = isLoading || emulationChanges != nil || holdsLayout || crash != nil || openFailure != nil || unresponsive != nil
            || vaultSetupAsk != nil || isClosing || handoff != nil || isInAgentTurn || hasChromiumWindow || hasDevToolsWindow || hadPersonEdits
            || permissionPrompt != nil || externalAppQuestion != nil || closeQuestion != nil || javaScriptDialog != nil
            || fileDialog != nil || !activeDownloads.isEmpty || !BrowserMemorySaver.canReopen(currentURL)
            || currentURL.map { client?.carriesFilledValue($0) == true } == true
        let idle = max(hiddenSince, agentTurnEndedAt ?? hiddenSince).duration(to: now)
        return BrowserMemorySaver.Candidate(
            tab: id, hidden: idle, isProtected: isProtected,
            isProtectedFromProactive: backgroundActivityAt.map { $0.duration(to: now) < .seconds(10 * 60) } ?? false,
            refusedRecently: discardRefusedAt.map { $0.duration(to: now) < retryAfter } ?? false,
            revisits: revisits, unseenAgentIdle: openedByAgent && !wasOnScreen ? idle : nil)
    }

    fileprivate func holdUntilShown(_ address: String, title: String, favicon: Data?) {
        isAudible = false
        pendingAddress = address
        currentURL = address
        lastPageURL = address
        self.title = title
        titleAddress = address
        self.favicon = favicon
        faviconHost = URL(string: address)?.host()
        canGoBack = false
        canGoForward = false
        lastViewFrameAt = nil
        isDiscarded = true
        isShown = false
        hasDevToolsWindow = false
    }

    fileprivate func takePendingAddress() -> String? {
        defer { pendingAddress = nil }
        return pendingAddress
    }

    fileprivate func beginRestore() {
        isDiscarded = false
        hiddenSince = isShown ? nil : .now
        restore = .waiting
    }

    func untilRestored() async {
        let deadline = ContinuousClock.now + BrowserMemorySaver.restoreWait
        while restore != .none || restoringBrowserSettings || isDiscardAsked, !isClosed, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func noteChangeWhileHidden() {
        guard !isShown, let client, documentStartedAt.duration(to: .now) > client.memorySaverTiming.backgroundActivityGrace else { return }
        backgroundActivityAt = .now
    }

    fileprivate func markClosed() {
        isClosed = true
        hasDevToolsWindow = false
        if handoff?.outlivedTurn == true { answerHandoff(.turnEnded) }
        devTools.close()
    }

    private var waitMark: [String] {
        [javaScriptDialog.map { "\($0.id)" } ?? "", fileDialog.map { "\($0.id)" } ?? "",
         permissionPrompt.map { "\($0.id)" } ?? "", externalAppQuestion?.url ?? ""]
    }

    fileprivate func receive(_ event: BrowserHostEvent) {
        let mark = waitMark
        var closedDialogs: [Int] = []
        switch event {
        case .devTools(_, let message):
            devTools.receive(message)
        case .navigationRequest:
            requestMark = devTools.eventCount
            client?.reportsNavigationRequests = true
        case .address(_, let url):
            currentURL = url
            forgetAgentOpened(unless: url)
            navigations += 1
            invalidateSurfaceSequence()
            if !url.isEmpty, url != "about:blank", client?.carriesFilledValue(url) != true { lastPageURL = url }
            if favicon != nil, URL(string: url)?.host() != faviconHost {
                favicon = nil
                faviconHost = nil
            }
        case .zoomLevel(_, let percent):
            zoomPercent = percent
        case .audible:
            isAudible = true
        case .devToolsWindow(_, let isOpen):
            hasDevToolsWindow = isOpen
        case .title(_, let title):
            let title = client?.carriesFilledValue(title) == true ? "" : title
            if title != self.title { noteChangeWhileHidden() }
            self.title = title
            titleAddress = currentURL
        case .favicon(_, let url, let png):
            let icon = png.isEmpty ? nil : png
            if icon != favicon { noteChangeWhileHidden() }
            favicon = icon
            faviconHost = URL(string: currentURL ?? url)?.host()
        case .loading(_, let isLoading, let canGoBack, let canGoForward):
            self.isLoading = isLoading
            self.canGoBack = canGoBack
            self.canGoForward = canGoForward
            if isLoading {
                crash = nil
                standingLoadError = loadError ?? standingLoadError
                loadError = nil
                isDiscarded = false
                if restore == .waiting { restore = .loading }
            } else {
                standingLoadError = nil
                if restore == .loading { restore = .none }
            }
        case .loadError(_, let url, let code, let message):
            loadError = code == -3 ? loadError ?? standingLoadError : BrowserTabLoadError(address: url, code: code, message: message)
        case .loadEnd(_, _, let status) where status > 0:
            loadError = nil
        case .discarded:
            loadError = nil
            isAudible = false
            requestMark = nil
            invalidateSurfaceSequence()
            blockedPopupRequests = []
            openingBlockedPopups = []
            isDiscarded = true
            isDiscardAsked = false
            isPasswordFieldFocused = false
            editableField = nil
            closedDialogs += [javaScriptDialog?.id, fileDialog?.id].compactMap { $0 }
            if let chooser = fileDialog { client?.send(.fileDialogResult(tab: id, dialog: chooser.id, paths: nil)) }
            javaScriptDialog = nil
            fileDialog = nil
            permissionPrompt = nil
            externalAppQuestion = nil
            closeQuestion = nil
        case .discardRefused(_, let reason):
            isDiscardAsked = false
            discardRefusedAt = .now
            discardRefusal = reason
        case .download(_, let download):
            if [.started, .inProgress].contains(download.state) { activeDownloads.insert(download.id) }
            else { activeDownloads.remove(download.id) }
        case .responsiveness(_, let isResponsive):
            hangReported = !isResponsive
            waitedUntil = nil
            if isResponsive { unanswered = nil }
        case .pageCrashed(_, let reason, let status, let code):
            loadError = nil
            isAudible = false
            invalidateSurfaceSequence()
            blockedPopupRequests = []
            openingBlockedPopups = []
            hangReported = false
            waitedUntil = nil
            unanswered = nil
            restore = .none
            isDiscardAsked = false
            crash = BrowserTabCrash(status: status ?? "crashed", code: code ?? 0, errorCode: reason)
            isPasswordFieldFocused = false
            editableField = nil
            closedDialogs += [javaScriptDialog?.id, fileDialog?.id].compactMap { $0 }
            if let chooser = fileDialog { client?.send(.fileDialogResult(tab: id, dialog: chooser.id, paths: nil)) }
            javaScriptDialog = nil
            fileDialog = nil
        case .passwordField(_, let isFocused):
            isPasswordFieldFocused = isFocused
        case .editableField(_, let kind, let focusMoved):
            let field = BrowserEditableField(rawValue: kind)
            if let field, focusMoved || field != editableField { editableFocusCount += 1 }
            editableField = field
            editableFieldReports += 1
        case .failed(let message, _?, let limit):
            openFailure = BrowserTabOpenFailure(message: message, limit: limit)
            devTools.failPending()
        case .openedTab(_, let newTab?, _):
            openedTabs.insert(newTab)
        case .newWindow(_, let url, _, false):
            if blockedPopupRequests.count < 25 {
                let id = (blockedPopupRequests.map(\.id).min() ?? 0) - 1
                blockedPopupRequests.append(BrowserBlockedPopup(id: min(-1, id), url: url,
                    openedByAgent: isDrivenByAgent, drivenByRemote: isDrivenByRemote, refusedDownloads: refusesDownloads))
            }
        case .blockedPopup(_, let popupTab, let url):
            if blockedPopupRequests.count < 25, !blockedPopupRequests.contains(where: { $0.id == popupTab }) {
                blockedPopupRequests.append(BrowserBlockedPopup(id: popupTab, url: url,
                    openedByAgent: isDrivenByAgent, drivenByRemote: isDrivenByRemote, refusedDownloads: refusesDownloads))
            }
        case .blockedPopupRemoved(_, let popupTab):
            forgetBlockedPopup(popupTab)
        case .blockedPopupRetry(_, let popupTab):
            openingBlockedPopups.remove(popupTab)
        case .popupPermission(_, let allowed):
            popupsAllowed = allowed
        case .newDocument(_, let url):
            standingLoadError = nil
            forgetAgentOpened(unless: url)
            isAudible = false
            navigations += 1
            invalidateSurfaceSequence()
            blockedPopupRequests = []
            openingBlockedPopups = []
            popupsAllowed = false
            externalAppQuestion = nil
            documentStartedAt = .now
            hadPersonEdits = false
            backgroundActivityAt = nil
            noteDocumentStarted()
            if let chooser = fileDialog {
                fileDialog = nil
                client?.send(.fileDialogResult(tab: id, dialog: chooser.id, paths: nil))
                closedDialogs.append(chooser.id)
            }
        case .javaScriptDialog(_, let dialog):
            if dialog.kind == .beforeUnload && isClosing { closeQuestion = dialog }
            javaScriptDialog = dialog
            dialogByAgent = isDrivenByAgent
        case .javaScriptDialogReset:
            closeQuestion = nil
            if let dialog = javaScriptDialog {
                javaScriptDialog = nil
                closedDialogs.append(dialog.id)
            }
        case .fileDialog(_, let chooser):
            fileDialog = chooser
            fileDialogByAgent = isDrivenByAgent
        case .permissionPrompt(_, let prompt):
            permissionPrompt = prompt
            permissionByAgent = isDrivenByAgent
        case .permissionPromptDismissed(_, let prompt):
            if permissionPrompt?.id == prompt { permissionPrompt = nil }
        case .terminated, .closed:
            if handoff?.outlivedTurn == true { answerHandoff(.turnEnded) }
            invalidateSurfaceSequence()
            blockedPopupRequests = []
            openingBlockedPopups = []
            popupsAllowed = false
            isClosed = true
            restore = .none
            permissionPrompt = nil
            externalAppQuestion = nil
            closeQuestion = nil
            javaScriptDialog = nil
            fileDialog = nil
            hasDevToolsWindow = false
            devTools.close()
        case .hidden:
            invalidateSurfaceSequence()
        case .frame(_, let frame) where frame.layer == .view:
            lastViewFrameAt = .now
            lastViewFrameSequence = max(lastViewFrameSequence, frame.sequence)
        default:
            break
        }
        deliver(event)
        for dialog in closedDialogs { deliver(.dialogClosed(tab: id, dialog: dialog)) }
        if waitMark != mark { client?.personWaitChanged(self) }
    }

    func tookFiles(_ dialog: Int) -> Bool? {
        guard let client else { return false }
        return client.tookFiles(dialog, in: self)
    }

    private func deliver(_ event: BrowserHostEvent) {
        eventHandler?(event)
        for observer in observers.values { observer(event) }
        client?.onTabEvent?(self, event)
    }
}

struct BrowserPersonUse: Equatable, Sendable {
    var hasKeyboard: Bool
    var secondsSinceInput: Int?
}

struct BrowserPersonWait: Equatable, Hashable, Sendable {
    enum Kind: String, Sendable {
        case handoff
        case passkey
        case signIn
        case permission
        case externalApp
        case javaScriptDialog
        case fileChooser
    }
    var kind: Kind
    var id: String
    var agentLed = false
}

struct BrowserHandoff: Equatable, Sendable, Identifiable {
    enum Answer: Equatable, Sendable {
        case done
        case declined
        case personSentMessage
        case turnEnded
        case codeEntered(site: String)
    }

    let id: UUID
    var reason: String
    var answer: Answer?
    var outlivedTurn = false
}

struct BrowserVaultSetupAsk: Equatable, Sendable {
    enum Target: Equatable, Sendable {
        case suggested
        case item(UUID)
        case newItem
    }

    enum Answer: Equatable, Sendable {
        case save(Target)
        case declined
        case personSentMessage
        case pageMoved
        case turnEnded
    }

    let id: UUID
    var setup: OneTimeCodeSetup
    var origin: String
    var answer: Answer?
}

struct BrowserChromiumWindow: Equatable, Sendable {
    enum Kind: String, Sendable {
        case passkey
        case signIn
        case print
        case other
    }
    var title: String
    var kind: Kind
    var id: Int = 0
    var tab: BrowserTabID?
    var isPersons = false
}

struct BrowserRememberedTabs: Equatable, Sendable {
    var addresses: [String]
    var keys: [UUID] = []
    var titles: [String] = []
    var favicons: [Data?] = []
    var fronted: Int

    func key(at index: Int) -> UUID {
        keys.indices.contains(index) ? keys[index] : UUID()
    }

    func title(at index: Int) -> String {
        titles.indices.contains(index) ? titles[index] : ""
    }

    func favicon(at index: Int) -> Data? {
        favicons.indices.contains(index) ? favicons[index] : nil
    }
}

struct BrowserTabOpenFailure: Equatable, Sendable {
    let message: String
    let limit: Int?
}

struct BrowserTabLoadError: Equatable, Sendable {
    let address: String
    let code: Int
    let message: String
}

struct BrowserTabCrash: Equatable, Sendable {
    let status: String
    let code: Int
    let errorCode: String
}

enum BrowserTabUnresponsiveness: Equatable, Sendable {
    case hangMonitor
    case unanswered(method: String)
}

enum BrowserTabDeparture: Equatable, Sendable {
    enum Cause: Equatable, Sendable {
        case notResponding
        case couldNotOpen
        case hostEnded
        case profileChanged
    }
    case reopened(key: UUID, cause: Cause)
    case closedByAgent
    case closedByPerson
    case closedByPage
    case closed
    case moved
}

struct BrowserTabGoneError: LocalizedError, Equatable {
    var errorDescription: String? { "The browser tab is no longer open." }
}

struct BrowserTabKeyInUseError: LocalizedError, Equatable {
    var errorDescription: String? { "This task already has a browser tab for that side-panel tab." }
}

struct BrowserTabLimitError: LocalizedError, Equatable {
    var errorDescription: String? {
        "This task already has \(BrowserHostClient.maxTabsPerSession) browser tabs. Close one to open another."
    }
}
