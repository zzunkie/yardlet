import Foundation
import YardletAgentTools

struct BrowserAgentTabInfo: Equatable, Sendable {
    var id: String
    var origin: String
    var isActive: Bool
    var isShown = false
    var personUse: BrowserPersonUse?
    var isResponding = true
    var crash: String?
    var openFailure: String?
}

struct BrowserProfileSummary: Equatable, Sendable {
    enum Kind: String, Sendable {
        case shared, named, ephemeral
    }

    var kind: Kind
    var name: String?
}

@MainActor
protocol BrowserAgentTabDirectory: AnyObject {
    func page(for sessionID: UUID, tabID: String?) throws -> BrowserAgentPage
    func resolve(_ tabID: String, for sessionID: UUID) throws -> (id: String, note: String?)
    func tabs(for sessionID: UUID) throws -> (tabs: [BrowserAgentTabInfo], panelOpen: Bool)
    func newTab(for sessionID: UUID, foreground: Bool) throws -> BrowserAgentTabInfo
    func select(_ tabID: String, for sessionID: UUID) throws -> BrowserAgentTabInfo
    func personTab(for sessionID: UUID) -> BrowserAgentTabInfo?
    func close(_ tabID: String, for sessionID: UUID) throws -> (closed: BrowserAgentTabInfo, active: BrowserAgentTabInfo?)
    func closeAll(for sessionID: UUID)
    func replace(_ tabID: String, for sessionID: UUID) throws -> BrowserAgentPage
    func browserDialogs(for sessionID: UUID) -> (own: [BrowserChromiumWindow], unknownTab: [BrowserChromiumWindow])
    func closeBrowserDialogs(for sessionID: UUID) -> Bool
    func endAgentTurn(for sessionID: UUID, keepsHandoffs: Bool) -> Set<UUID>
    func endAgentEmulation(for sessionID: UUID) async
    func profile(for sessionID: UUID) -> BrowserProfileSummary?
}

extension BrowserAgentTabDirectory {
    func profile(for sessionID: UUID) -> BrowserProfileSummary? { nil }
}

@MainActor
final class BrowserAgentTabs: BrowserAgentTabDirectory {
    private struct Entry {
        let tab: BrowserTab
        let page: BrowserAgentPage
        let observer: UUID
    }

    private let client: @MainActor () -> BrowserHostClient?
    private let unavailableReason: String
    private var entries: [BrowserTabID: Entry] = [:]
    var prepareSession: (@MainActor (UUID) -> Void)?

    init(
        unavailableReason: String = "This Yardlet build has no browser engine, so the browser tools are unavailable.",
        client: @escaping @MainActor () -> BrowserHostClient?
    ) {
        self.unavailableReason = unavailableReason
        self.client = client
    }

    func page(for sessionID: UUID, tabID: String?) throws -> BrowserAgentPage {
        let client = try requireClient(for: sessionID)
        let tab = try tabID.map { try existingTab($0, for: sessionID, in: client) } ?? frontedTab(for: sessionID, in: client)
        let page = entry(for: tab).page
        tab.noteAgentActivity()
        return page
    }

    func resolve(_ tabID: String, for sessionID: UUID) throws -> (id: String, note: String?) {
        let client = try requireClient(for: sessionID)
        try restoreLostTabs(for: sessionID, in: client)
        if client.agentTabs(forSession: sessionID).contains(where: { String($0.id) == tabID }) { return (tabID, nil) }
        if let went = BrowserTabID(tabID).flatMap(client.departure(of:)), went.session == sessionID,
           case .reopened(let key, let cause) = went.departure, let tab = client.agentTabs(forSession: sessionID).first(where: { $0.key == key }) {
            return (String(tab.id), "tabId \"\(tabID)\" is now tabId \"\(tab.id)\": \(Self.describe(cause)), and it was opened again in its "
                + "place as the same tab of the task's browser panel. Calls that name tabId \"\(tabID)\" go to tabId \"\(tab.id)\".")
        }
        throw missing(tabID, for: sessionID, in: client)
    }

    func profile(for sessionID: UUID) -> BrowserProfileSummary? {
        client()?.profileSummary?(sessionID)
    }

    func tabs(for sessionID: UUID) throws -> (tabs: [BrowserAgentTabInfo], panelOpen: Bool) {
        let client = try requireClient(for: sessionID)
        try restoreLostTabs(for: sessionID, in: client)
        let active = client.agentTab(forSession: sessionID)
        let tabs = client.agentTabs(forSession: sessionID)
        return (tabs.map { info($0, active: active, in: client) }, tabs.contains { $0.isPanelAttached })
    }

    func newTab(for sessionID: UUID, foreground: Bool) throws -> BrowserAgentTabInfo {
        let client = try requireClient(for: sessionID)
        try restoreLostTabs(for: sessionID, in: client)
        let tab = try start {
            try client.newTab(forSession: sessionID, url: "about:blank", viewport: .offscreenDefault, select: false, byAgent: true)
        }
        if foreground { client.selectForAgent(tab) }
        _ = entry(for: tab)
        tab.noteAgentActivity()
        return info(tab, active: client.agentTab(forSession: sessionID), in: client)
    }

    func select(_ tabID: String, for sessionID: UUID) throws -> BrowserAgentTabInfo {
        let client = try requireClient(for: sessionID)
        let tab = try existingTab(tabID, for: sessionID, in: client)
        client.selectForAgent(tab)
        tab.noteAgentActivity()
        return info(tab, active: client.agentTab(forSession: sessionID), in: client)
    }

    func personTab(for sessionID: UUID) -> BrowserAgentTabInfo? {
        guard let client = client(), let tab = client.personUsedTab(forSession: sessionID), tab.lentBy == nil else { return nil }
        return info(tab, active: client.agentTab(forSession: sessionID), in: client)
    }

    func close(_ tabID: String, for sessionID: UUID) throws -> (closed: BrowserAgentTabInfo, active: BrowserAgentTabInfo?) {
        let client = try requireClient(for: sessionID)
        let tab = try existingTab(tabID, for: sessionID, in: client)
        let closed = info(tab, active: client.agentTab(forSession: sessionID), in: client)
        forget(tab.id)
        client.closeTab(tab, as: .closedByAgent)
        return (closed, client.agentTab(forSession: sessionID).map { info($0, active: $0, in: client) })
    }

    func replace(_ tabID: String, for sessionID: UUID) throws -> BrowserAgentPage {
        let client = try requireClient(for: sessionID)
        let tab = try existingTab(tabID, for: sessionID, in: client)
        forget(tab.id)
        let replacement = try start { try client.replace(tab, url: "about:blank") }
        let page = entry(for: replacement).page
        replacement.noteAgentActivity()
        return page
    }

    func closeAll(for sessionID: UUID) {
        guard let client = client() else { return }
        for tab in client.agentTabs(forSession: sessionID) { forget(tab.id) }
        client.closeTabs(forSession: sessionID)
    }

    func browserDialogs(for sessionID: UUID) -> (own: [BrowserChromiumWindow], unknownTab: [BrowserChromiumWindow]) {
        guard let client = client() else { return ([], []) }
        return (client.chromiumWindows(forSession: sessionID), client.chromiumWindows.filter { $0.tab == nil })
    }

    func closeBrowserDialogs(for sessionID: UUID) -> Bool {
        client()?.closeChromiumWindows(forSession: sessionID) ?? false
    }

    func endAgentTurn(for sessionID: UUID, keepsHandoffs: Bool) -> Set<UUID> {
        client()?.endAgentTurn(forSession: sessionID)
        var kept: Set<UUID> = []
        for tab in client()?.agentTabs(forSession: sessionID) ?? [] {
            tab.endAgentTurnWaits(keepsHandoff: keepsHandoffs)
            if let handoff = tab.handoff, handoff.outlivedTurn { kept.insert(handoff.id) }
        }
        return kept
    }

    func endAgentEmulation(for sessionID: UUID) async {
        for tab in client()?.agentTabs(forSession: sessionID) ?? [] { await tab.endAgentEmulation() }
    }

    private func requireClient(for sessionID: UUID) throws -> BrowserHostClient {
        guard let client = client() else { throw BrowserAgentToolError(unavailableReason) }
        prepareSession?(sessionID)
        return client
    }

    private func frontedTab(for sessionID: UUID, in client: BrowserHostClient) throws -> BrowserTab {
        if let tab = client.agentTab(forSession: sessionID) { return tab }
        return try start {
            try client.restoreTabs(forSession: sessionID, viewport: .offscreenDefault)
                ?? client.openTab(forSession: sessionID, url: "about:blank", viewport: .offscreenDefault, byAgent: true)
        }
    }

    private func existingTab(_ tabID: String, for sessionID: UUID, in client: BrowserHostClient) throws -> BrowserTab {
        guard let tab = client.agentTabs(forSession: sessionID).first(where: { String($0.id) == tabID }) else {
            throw missing(tabID, for: sessionID, in: client)
        }
        return tab
    }

    private func restoreLostTabs(for sessionID: UUID, in client: BrowserHostClient) throws {
        guard client.agentTabs(forSession: sessionID).isEmpty, client.rememberedTabs(forSession: sessionID) != nil else { return }
        _ = try start { try client.restoreTabs(forSession: sessionID, viewport: .offscreenDefault) }
    }

    private func missing(_ tabID: String, for sessionID: UUID, in client: BrowserHostClient) -> BrowserAgentToolError {
        let went = BrowserTabID(tabID).flatMap(client.departure(of:)).flatMap { $0.session == sessionID ? $0.departure : nil }
        let why: String = switch went {
        case .reopened(_, let cause)?:
            "tabId \"\(tabID)\" went when \(Self.describe(cause)), and no tab of this task takes its place now."
        case .closedByAgent?: "tabId \"\(tabID)\" is closed: browser_tab_close closed it."
        case .closedByPerson?: "tabId \"\(tabID)\" is closed: the person closed it in the task's browser panel."
        case .closedByPage?: "tabId \"\(tabID)\" is closed: its page closed itself."
        case .closed?: "tabId \"\(tabID)\" is closed: Yardlet closed it, with the task's other tabs or once the download it was "
            + "opened for ended."
        case .moved?: "tabId \"\(tabID)\" went to another task, with its page."
        case nil: "This task has no tabId \"\(tabID)\", and no tab of this task has had that id since Yardlet started."
        }
        let active = client.agentTab(forSession: sessionID)
        let open = client.agentTabs(forSession: sessionID)
        let tabs = open.map { tab in
            "tabId \"\(tab.id)\" (\(Self.origin(of: tab.currentURL ?? "about:blank"))\(tab === active ? ", active" : ""))"
        }
        return BrowserAgentToolError(why + (tabs.isEmpty ? " This task has no browser tab now; browser_navigate or "
            + "browser_tab_new opens one." : " This task's tabs now: " + tabs.joined(separator: ", ") + "."),
            AgentToolFailure(.notFound, retry: .withChanges, details: [
                "tabId": .string(tabID), "tabs": .array(open.map { .string(String($0.id)) })
            ]))
    }

    private static func describe(_ cause: BrowserTabDeparture.Cause) -> String {
        switch cause {
        case .notResponding: "its page was not responding"
        case .couldNotOpen: "it could not open"
        case .hostEnded: "the browser host ended"
        case .profileChanged: "the person moved the task to another browser profile"
        }
    }

    private func start<T>(_ open: () throws -> T) throws -> T {
        do {
            return try open()
        } catch let limit as BrowserTabLimitError {
            throw BrowserAgentToolError(limit.localizedDescription)
        } catch {
            throw BrowserAgentToolError("The browser could not start: \(error.localizedDescription)")
        }
    }

    private func entry(for tab: BrowserTab) -> Entry {
        if let entry = entries[tab.id], entry.tab === tab { return entry }
        forget(tab.id)
        entries = entries.filter { !$0.value.tab.isClosed }
        let page = BrowserAgentPage(cdp: tab.devTools, tabID: tab.id) { [weak tab] command in tab?.send(command) }
        page.unresponsive = { [weak tab] in tab?.unresponsive }
        page.rendererAnswered = { [weak tab] method in
            guard let tab else { return nil }
            return await tab.rendererAnswered(after: method)
        }
        page.crash = { [weak tab] in tab?.crash }
        page.requestSent = { [weak tab] in tab?.navigationRequestSent }
        page.agentActs = { [weak tab] in tab?.noteAgentInput() }
        page.agentOpens = { [weak tab] in tab?.noteAgentOpened($0) }
        page.agentActFailed = { [weak tab] in tab?.undoAgentInput() }
        page.showsCue = { [weak tab] in tab?.showAgentCue($0) }
        page.tookFiles = { [weak tab] dialog in
            guard let tab else { return false }
            return tab.tookFiles(dialog)
        }
        page.openFailure = { [weak tab] in tab?.openFailure }
        page.viewport = { [weak tab] in tab?.viewport }
        page.askForFrame = { [weak tab] in tab?.askForFrame() }
        page.lastFrameAt = { [weak tab] in tab?.lastViewFrameAt }
        page.emulation = { [weak tab] in tab?.emulation }
        page.emulate = { [weak tab] in try await tab?.emulate($0) }
        page.holdsLayout = { [weak tab] in try await tab?.holdLayout(width: $0, height: $1) }
        page.releasesLayout = { [weak tab] in await tab?.releaseLayout() }
        page.emulateColorScheme = { [weak tab] in try await tab?.emulateColorScheme($0) }
        page.tabKey = tab.key
        page.isClosed = { [weak tab] in tab?.isClosed ?? true }
        page.untilRestored = { [weak tab] in await tab?.untilRestored() }
        page.handOff = { [weak tab] in tab?.handOff(reason: $0) }
        page.handoff = { [weak tab] in tab?.handoff }
        page.endHandoff = { [weak tab] in tab?.endHandoff() }
        page.askToSaveSetup = { [weak tab] in tab?.askToSaveSetup($0, origin: $1) }
        page.setupAsk = { [weak tab] in tab?.vaultSetupAsk }
        page.endSetupAsk = { [weak tab] in tab?.endSetupAsk() }
        page.vaultFills = tab.vaultFills
        page.linkedVaultFill = { [weak tab] in
            tab?.linkedTabs.first {
                $0.vaultFills.holdShownDocument(
                    in: $0.devTools.events,
                    startMark: $0.devTools.eventBaseOffset,
                    lastMainNavigation: $0.devTools.lastMainNavigation)
            }?.id
        }
        page.noteScriptInLinkedTabs = { [weak tab] in
            let linked = tab?.linkedTabs ?? []
            linked.forEach { $0.vaultFills.noteScript(in: nil) }
            for other in linked {
                let frame = try? await VaultPageScripts.shownFrame(other.devTools, timeout: .seconds(5))
                other.vaultFills.noteScriptedDocument(frame?.loaderID)
            }
        }
        page.linkedTabShowsScript = { [weak tab] in tab?.linkedTabs.contains { $0.vaultFills.showsScriptedDocument } ?? false }
        let observer = tab.addEventObserver { [weak page] event in page?.receive(event) }
        let entry = Entry(tab: tab, page: page, observer: observer)
        entries[tab.id] = entry
        return entry
    }

    private func forget(_ id: BrowserTabID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        entry.tab.removeEventObserver(entry.observer)
    }

    private func info(_ tab: BrowserTab, active: BrowserTab?, in client: BrowserHostClient) -> BrowserAgentTabInfo {
        BrowserAgentTabInfo(id: String(tab.id), origin: Self.origin(of: tab.currentURL ?? "about:blank"), isActive: tab === active,
                            isShown: tab.visiblePanelCount > 0, personUse: client.personUse(of: tab),
                            isResponding: tab.unresponsive == nil && tab.crash == nil && tab.openFailure == nil,
                            crash: tab.crash?.errorCode, openFailure: tab.openFailure?.message)
    }

    static func origin(of address: String) -> String {
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased() else { return address }
        guard let host = url.host(), !host.isEmpty else {
            return scheme == "about" ? address : scheme + ":"
        }
        return "\(scheme)://\(host)" + (url.port.map { ":\($0)" } ?? "")
    }
}
