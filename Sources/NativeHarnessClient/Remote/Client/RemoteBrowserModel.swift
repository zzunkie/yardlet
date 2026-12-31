import Foundation
import Observation
import YardletRemote

@MainActor
@Observable
final class RemoteBrowserModel {
    @MainActor @Observable
    fileprivate final class TabList {
        var tabs: [RemoteBrowserTab]
        init(_ tabs: [RemoteBrowserTab]) { self.tabs = tabs }
    }
    private var rememberedTabs: [String: TabList] = [:]
    @ObservationIgnored private var currentListTaskID: String?

    func tabs(for taskID: String) -> [RemoteBrowserTab] {
        self.taskID == taskID ? tabs : rememberedTabs[taskID]?.tabs ?? []
    }

    func forgetTask(_ taskID: String) {
        rememberedTabs[taskID] = nil
        lastPictures.removeAll { $0.taskID == taskID }
        agentTabIDs[taskID] = nil
        if followedTaskID == taskID { follow(nil) }
        if self.taskID == taskID { hide() }
    }

    private var agentTabIDs: [String: String] = [:]

    func agentTab(of taskID: String) -> RemoteBrowserTab? {
        guard let tabID = agentTabIDs[taskID] else { return nil }
        return tabs(for: taskID).first { $0.tabId == tabID }
    }

    private func remember(_ tabs: [RemoteBrowserTab], for taskID: String) {
        if let tabID = tabs.first(where: { $0.agentDriving == true })?.tabId, agentTabIDs[taskID] != tabID {
            agentTabIDs[taskID] = tabID
        }
        lastPictures.removeAll { last in last.taskID == taskID && !tabs.contains { $0.tabId == last.tabID } }
        if let list = rememberedTabs[taskID] { list.tabs = tabs }
        else { rememberedTabs[taskID] = TabList(tabs) }
    }

    struct Frame: Equatable {
        var number: Int
        var image: Data
        var width: Int
        var height: Int
        var viewportWidth: Double
        var viewportHeight: Double
        var tabID = ""
        var isLive = true
    }

    private(set) var taskID: String?
    private(set) var tabs: [RemoteBrowserTab] = [] {
        didSet {
            holdMayHaveEnded()
            notePrints(before: oldValue)
        }
    }
    private(set) var ownPrintTabID: String?
    private(set) var tabID: String? {
        didSet { holdMayHaveEnded() }
    }
    private(set) var heldPresses = 0
    let presses = RemotePresses(linger: .milliseconds(700), limit: .seconds(10))
    private var takenTabID: String?
    private(set) var frame: Frame?
    private(set) var standIn: Frame?
    @ObservationIgnored private var drawn: Frame?
    @ObservationIgnored private var lastPictures: [(taskID: String, tabID: String, frame: Frame)] = []
    @ObservationIgnored var standInLimit: Duration = .seconds(3)
    @ObservationIgnored var closedPageLimit: Duration = .seconds(1)
    @ObservationIgnored private var closedHere: Set<String> = []
    nonisolated static let lastPictureLimit = 6
    private(set) var isListed = false
    private(set) var isUnlisted = false
    private(set) var isPictureLate = false
    @ObservationIgnored private var pictureWait: Task<Void, Never>?
    @ObservationIgnored var pictureLimit: Duration = .seconds(8)
    var refusal: String?
    @ObservationIgnored private var inputRefusal: String?
    @ObservationIgnored private var lostInput: String?
    var canControlTabs = false
    var answersPermissions = false
    var copiesFromPage = false
    @ObservationIgnored var copyText: (String) -> Void = { _ in }
    @ObservationIgnored private var copyPermit = RemoteTabCopyPermit()
    private(set) var answeredPrompt: Int?
    @ObservationIgnored var listsTabs = false
    @ObservationIgnored var takesFramesInFlight = false
    @ObservationIgnored private(set) var followedTaskID: String?

    @ObservationIgnored var hostName = ""
    @ObservationIgnored var hostVersion: String?
    @ObservationIgnored private(set) var pictureSize = (width: RemoteProtocol.defaultTabFrameWidth, height: RemoteProtocol.defaultTabFrameHeight)
    @ObservationIgnored private(set) var viewport: RemoteTabViewport?
    @ObservationIgnored var send: (RemoteRequest, ((RemoteResponse) -> Void)?) -> Void = { _, _ in }
    @ObservationIgnored private var scroll: (x: Double, y: Double, deltaX: Double, deltaY: Double)?
    @ObservationIgnored private var scrollFlush: Task<Void, Never>?
    @ObservationIgnored private var nextMove: RemoteTabInput?
    @ObservationIgnored private var movesUnderWay = 0
    @ObservationIgnored private var keysUnderWay = 0
    @ObservationIgnored private var dragsBegun = 0
    nonisolated static let movesAhead = 3
    nonisolated static let keysAhead = 4
    @ObservationIgnored private var selectionRevision = 0
    @ObservationIgnored private var watchRevision = 0
    @ObservationIgnored private var panelResize: Task<Void, Never>?
    @ObservationIgnored private var panel: (width: Double, height: Double, scale: Double)?
    @ObservationIgnored private var sizedAt: ContinuousClock.Instant?
    @ObservationIgnored private var isOneLower = false
    @ObservationIgnored private var askedAt: ContinuousClock.Instant?
    nonisolated static let askRest: Duration = .seconds(10)
    @ObservationIgnored private var noteSettled = false
    @ObservationIgnored private var noteTask: Task<Void, Never>?
    private(set) var viewportNote: RemoteTabViewportNote?
    var viewportMode: RemoteTabViewportMode = .auto {
        didSet { if viewportMode != oldValue { applySize(switched: true) } }
    }
    nonisolated static let panelRest: Duration = .milliseconds(200)
    nonisolated static let noteSettle: Duration = .seconds(2)
    nonisolated static let noteLinger: Duration = .milliseconds(800)

    private struct Pane {
        var taskID: String
        var fit: @MainActor () -> Void
    }

    @ObservationIgnored private var panes: [UUID: Pane] = [:]

    func enter(_ pane: UUID, taskID: String, fit: @escaping @MainActor () -> Void) {
        panes[pane] = Pane(taskID: taskID, fit: fit)
    }

    @ObservationIgnored private var sights: [UUID: Bool] = [:]
    @ObservationIgnored private var heldAnswer: RemoteRequest?
    private var isUnseen: Bool {
        let watching = sights.filter { panes[$0.key]?.taskID ?? taskID == taskID }.values
        return !watching.isEmpty && !watching.contains(true)
    }

    func setSeen(_ isSeen: Bool, in pane: UUID) {
        sights[pane] = isSeen
        if !isUnseen { answerHeldPicture() }
    }

    private func answerHeldPicture() {
        guard let answer = heldAnswer else { return }
        heldAnswer = nil
        send(answer, nil)
    }

    func leave(_ pane: UUID) {
        if sights.removeValue(forKey: pane) != nil, !isUnseen { answerHeldPicture() }
        guard let taskID = panes.removeValue(forKey: pane)?.taskID, self.taskID == taskID else { return }
        if let other = panes.values.first(where: { $0.taskID == taskID }) { other.fit() } else { hide() }
    }

    var watchedTab: RemoteBrowserTab? { tabs.first { $0.tabId == tabID } }

    var isAgentsPage: Bool {
        guard let taskID, let tabID else { return false }
        return watchedTab?.agentDriving == true || agentTabIDs[taskID] == tabID
    }

    var isAgentHolding: Bool { watchedTab?.agentHolding == true && takenTabID != tabID }

    private func holdMayHaveEnded() {
        guard watchedTab?.agentHolding != true else { return }
        takenTabID = nil
        if heldPresses != 0 { heldPresses = 0 }
    }

    func takeControl() {
        guard let taskID, let tabID, isAgentHolding else { return }
        takenTabID = tabID
        dropScroll()
        send(.takeTabControl(taskID: taskID, tabID: tabID)) { [weak self] response in
            guard let self, !response.ok else { return }
            if self.takenTabID == tabID { self.takenTabID = nil }
            guard self.taskID == taskID else { return }
            self.refusal = Self.refusal(response.error, host: self.hostName)
        }
    }

    var cancelsPrint: Bool {
        guard let tabID, ownPrintTabID == tabID else { return false }
        return watchedTab?.waiting == RemoteProtocol.printWait
    }

    private func notePrints(before: [RemoteBrowserTab]) {
        let printing = tabs.filter { $0.waiting == RemoteProtocol.printWait }.map(\.tabId)
        if let own = ownPrintTabID, !printing.contains(own) { ownPrintTabID = nil }
        guard let taskID else { return }
        for id in printing where !before.contains(where: { $0.tabId == id && $0.waiting == RemoteProtocol.printWait }) {
            if copyPermit.wasLastHere(taskID: taskID, tabID: id) { ownPrintTabID = id }
        }
    }

    func cancelPrint() {
        guard let taskID, let tabID, cancelsPrint else { return }
        ownPrintTabID = nil
        send(.cancelTabPrint(taskID: taskID, tabID: tabID)) { [weak self] response in
            guard let self, !response.ok, response.error?.code != .notFound, self.taskID == taskID else { return }
            self.refusal = Self.refusal(response.error, host: self.hostName)
        }
    }

    func noteHeldKey() {
        if isAgentHolding { heldPresses &+= 1 }
    }

    static func isPageInput(_ input: RemoteTabInput) -> Bool {
        input.kind != .navigate && !(input.kind == .key && input.key == "Meta+c")
    }

    var shownPermission: RemoteTabPermission? {
        guard answersPermissions, let permission = watchedTab?.permission, permission.prompt != answeredPrompt else { return nil }
        return permission
    }

    func show(taskID: String, tabID: String? = nil) {
        selectionRevision += 1
        if self.taskID != taskID {
            dropScroll()
            leavePage(for: nil)
            tabs = rememberedTabs[taskID]?.tabs ?? []
            self.tabID = nil
            isListed = false
            isUnlisted = false
            dropNote()
        }
        self.taskID = taskID
        refusal = nil
        watch(tabID ?? self.tabID)
    }

    func hide() {
        dropScroll()
        selectionRevision += 1
        watchRevision += 1
        answerHeldPicture()
        guard let taskID else { return }
        leavePage(for: nil)
        self.taskID = nil
        tabs = []
        tabID = nil
        isListed = false
        isUnlisted = false
        endPictureWait()
        panelResize?.cancel()
        dropNote()
        followList(ending: taskID)
    }

    func rewatch() {
        dropScroll()
        takenTabID = nil
        currentListTaskID = nil
        if taskID != nil { watch(tabID) } else { followList(ending: nil) }
    }

    func tryAgain() {
        guard let taskID else { return }
        send(.unwatchTab(taskID: taskID), nil)
        watch(tabID)
    }

    func follow(_ taskID: String?) {
        guard taskID != followedTaskID else { return }
        let previous = followedTaskID
        followedTaskID = taskID
        if self.taskID == nil, listsTabs { followList(ending: previous) }
    }

    func listTabs(of taskID: String) {
        guard taskID != followedTaskID || tabs(for: taskID).isEmpty else { return }
        let previous = followedTaskID
        followedTaskID = taskID
        guard listsTabs, self.taskID != taskID else { return }
        guard self.taskID != nil else { return followList(ending: previous == taskID ? nil : previous) }
        let revision = selectionRevision
        currentListTaskID = nil
        send(.watchTab(taskID: taskID, tabID: nil, maxWidth: nil, maxHeight: nil, listOnly: true)) { [weak self] response in
            guard let self else { return }
            if response.ok { self.remember(response.tabs ?? [], for: taskID) }
            if self.taskID != nil, self.selectionRevision == revision { self.watch(self.tabID) }
        }
    }

    private func followList(ending: String?) {
        watchRevision += 1
        if !listsTabs || currentListTaskID != followedTaskID { currentListTaskID = nil }
        guard listsTabs, let task = followedTaskID else {
            if let ending { send(.unwatchTab(taskID: ending), nil) }
            return
        }
        let revision = watchRevision
        send(.watchTab(taskID: task, tabID: nil, maxWidth: nil, maxHeight: nil, listOnly: true)) { [weak self] response in
            guard let self, self.taskID == nil, self.watchRevision == revision, response.ok else { return }
            self.remember(response.tabs ?? [], for: task)
            self.currentListTaskID = task
        }
    }

    func select(_ tabID: String) {
        selectionRevision += 1
        guard tabID != self.tabID else { return }
        refusal = nil
        dropScroll()
        watch(tabID)
    }

    func setPanelSize(width: Double, height: Double, scale: Double) {
        guard width.isFinite, height.isFinite, scale.isFinite, width >= 1, height >= 1, scale > 0 else { return }
        panel = (width, height, scale)
        applySize(switched: false)
    }

    func askForAnotherPicture(at now: ContinuousClock.Instant = .now) {
        guard askedAt.map({ now - $0 >= Self.askRest }) ?? true else { return }
        askedAt = now
        isOneLower.toggle()
        applySize(switched: true, tells: false)
    }

    private func applySize(switched: Bool, tells: Bool = true) {
        guard let panel, var sized = viewportMode.sized(width: panel.width, height: panel.height, scale: panel.scale,
                                                        autoMobile: false) else { return }
        if isOneLower {
            sized.viewport.height -= 1
            if !sized.viewport.isAllowed { sized.viewport.height += 1 }
        }
        let picture = (width: max(sized.maxWidth, 320), height: max(sized.maxHeight, 320))
        if tells, !isAgentHolding, frame != nil, viewport != nil, switched || sized.viewport != viewport { note(sized.viewport) }
        guard sized.viewport != viewport || picture != pictureSize else { return }
        let clock = ContinuousClock()
        let quiet = switched || sizedAt.map { clock.now - $0 >= Self.panelRest } ?? true
        sizedAt = clock.now
        viewport = sized.viewport
        pictureSize = picture
        panelResize?.cancel()
        guard taskID != nil else { return }
        if quiet {
            watch(tabID)
            return
        }
        panelResize = Task { [weak self] in
            try? await Task.sleep(for: Self.panelRest)
            guard !Task.isCancelled, let self else { return }
            self.watch(self.tabID)
        }
    }

    private func note(_ viewport: RemoteTabViewport) {
        let note = RemoteTabViewportNote(viewport)
        viewportNote = note
        noteSettled = false
        noteTask?.cancel()
        if let frame, note.isShown(viewportWidth: frame.viewportWidth, viewportHeight: frame.viewportHeight) {
            settleNote()
            return
        }
        noteTask = Task { [weak self] in
            try? await Task.sleep(for: Self.noteSettle)
            guard !Task.isCancelled else { return }
            self?.viewportNote = nil
        }
    }

    private func settleNote() {
        guard viewportNote != nil, !noteSettled else { return }
        noteSettled = true
        noteTask?.cancel()
        noteTask = Task { [weak self] in
            try? await Task.sleep(for: Self.noteLinger)
            guard !Task.isCancelled else { return }
            self?.viewportNote = nil
        }
    }

    private func dropNote() {
        noteTask?.cancel()
        noteTask = nil
        if viewportNote != nil { viewportNote = nil }
    }

    private func watch(_ tabID: String?) {
        guard let taskID else { return }
        if currentListTaskID != taskID { currentListTaskID = nil }
        if tabID != self.tabID { dropScroll() }
        watchRevision += 1
        let revision = watchRevision
        panelResize?.cancel()
        answerHeldPicture()
        if tabID != self.tabID { leavePage(for: tabID) }
        self.tabID = tabID
        isUnlisted = false
        waitForPicture()
        send(.watchTab(taskID: taskID, tabID: tabID, maxWidth: pictureSize.width, maxHeight: pictureSize.height,
                       viewport: viewport, framesInFlight: takesFramesInFlight ? 2 : nil)) { [weak self] response in
            guard let self, self.taskID == taskID, self.watchRevision == revision else { return }
            self.currentListTaskID = response.ok ? taskID : nil
            if response.ok {
                self.tabs = response.tabs ?? []
                self.remember(self.tabs, for: taskID)
                self.isListed = true
                self.isUnlisted = false
                if self.tabID != response.tabId {
                    self.dropScroll()
                    self.leavePage(for: response.tabId)
                    self.tabID = response.tabId
                    self.waitForPicture()
                }
            } else if response.error?.code == .notFound, tabID != nil {
                self.watch(nil)
            } else {
                self.isUnlisted = true
            }
        }
    }

    func drew(_ frame: Frame) {
        if frame.isLive, frame.tabID == tabID { drawn = frame }
    }

    func takesInput(on frame: Frame?) -> Bool { frame.map { $0.isLive && $0.tabID == tabID } == true }

    private func leavePage(for next: String?) {
        var closed: Frame?
        if let taskID, let tabID, var last = drawn, last.tabID == tabID {
            last.isLive = false
            if tabs.contains(where: { $0.tabId == tabID }) {
                lastPictures.removeAll { $0.taskID == taskID && $0.tabID == tabID }
                lastPictures.append((taskID, tabID, last))
                if lastPictures.count > Self.lastPictureLimit { lastPictures.removeFirst() }
            } else if next != nil, !closedHere.contains(tabID) {
                closed = last
            }
        }
        frame = nil
        drawn = nil
        askedAt = nil
        standIn = lastPictures.first { $0.taskID == taskID && $0.tabID == next }?.frame ?? closed
    }

    private func waitForPicture() {
        endPictureWait()
        guard frame == nil else { return }
        let standing = standIn.map { min($0.tabID == tabID ? standInLimit : closedPageLimit, pictureLimit) } ?? .zero
        pictureWait = Task { [weak self, pictureLimit] in
            try? await Task.sleep(for: standing)
            guard !Task.isCancelled else { return }
            if self?.standIn != nil { self?.standIn = nil }
            try? await Task.sleep(for: pictureLimit - standing)
            guard !Task.isCancelled, let self, self.frame == nil else { return }
            self.isPictureLate = true
        }
    }

    private func endPictureWait() {
        pictureWait?.cancel()
        pictureWait = nil
        if isPictureLate { isPictureLate = false }
    }

    nonisolated static let viewportSides: ClosedRange<Double> = 0...100_000

    func receive(_ event: RemoteEvent, at now: ContinuousClock.Instant = .now) {
        if event.event == .tabFrame, let number = event.frame {
            let answer = RemoteRequest.tabFrameAck(taskID: event.taskId ?? "", tabID: event.tabId ?? "", frame: number)
            if isUnseen, event.taskId == taskID, event.tabId == tabID { heldAnswer = answer } else { send(answer, nil) }
        }
        if event.event == .browserTabsChanged, let taskID = event.taskId { remember(event.tabs ?? [], for: taskID) }
        if event.event == .tabCopied {
            if copiesFromPage, let text = copyPermit.text(of: event, at: now) { copyText(text) }
            return
        }
        guard let taskID, event.taskId == taskID else { return }
        switch event.event {
        case .tabFrame:
            let viewportWidth = event.viewportWidth ?? 0, viewportHeight = event.viewportHeight ?? 0
            guard event.tabId == tabID, let number = event.frame, let image = event.image,
                  Self.viewportSides.contains(viewportWidth), Self.viewportSides.contains(viewportHeight) else { return }
            frame = Frame(number: number, image: image, width: event.width ?? 0, height: event.height ?? 0,
                          viewportWidth: viewportWidth, viewportHeight: viewportHeight, tabID: tabID ?? "")
            standIn = nil
            endPictureWait()
            if let note = viewportNote, let frame,
               note.isShown(viewportWidth: frame.viewportWidth, viewportHeight: frame.viewportHeight) { settleNote() }
        case .browserTabsChanged:
            tabs = event.tabs ?? []
            isUnlisted = false
            for tab in tabs where tab.loading == true { presses.drop(Self.loadKey(tab.tabId)) }
            if let tabID, !tabs.contains(where: { $0.tabId == tabID }) {
                watch(tabs.first { $0.active == true }?.tabId ?? tabs.first?.tabId)
            } else if tabID == nil, !tabs.isEmpty {
                watch(nil)
            }
        default:
            break
        }
    }

    func isAskedToLoad(_ tab: RemoteBrowserTab) -> Bool {
        presses.isLate(Self.loadKey(tab.tabId), mark: Self.loadMark(tab))
    }

    private static func loadKey(_ tabID: String) -> String { "tab \(tabID)" }

    private static func loadMark(_ tab: RemoteBrowserTab?) -> String {
        "\(tab?.url ?? "") \(tab?.loading == true) \(tab?.canGoBack == true) \(tab?.canGoForward == true)"
    }

    private func askToLoad(_ tabID: String) -> @MainActor (Bool) -> Void {
        let key = Self.loadKey(tabID), presses = presses
        let number = presses.begin(key, mark: Self.loadMark(tabs.first { $0.tabId == tabID }), again: true)
        return { isTaken in if let number { presses.answer(key, number, isTaken: isTaken) } }
    }

    func openAddress(_ address: String, inNewTab: Bool = false) {
        guard canControlTabs, let taskID else { return }
        selectionRevision += 1
        let revision = selectionRevision
        let answered = inNewTab ? nil : tabID.map(askToLoad)
        send(.openTab(taskID: taskID, tabID: inNewTab ? nil : tabID, address: address)) { [weak self] response in
            answered?(response.ok)
            guard let self, self.taskID == taskID, self.selectionRevision == revision else { return }
            if response.ok { self.watch(response.tabId) }
            else if !inNewTab, response.error?.code == .notFound { self.openAddress(address, inNewTab: true) }
            else if response.error?.code == .notAllowed,
                    (try? BrowserURLPolicy.addressFieldURL(address)).flatMap(BrowserURLPolicy.scheme(of:)) == "file" {
                self.refusal = L10n.format("Files outside this task's folders open only on %@.", self.hostName)
            } else { self.refusal = Self.refusal(response.error, host: self.hostName) }
        }
    }

    func openFile(_ path: String, in folder: URL?, taskID: String, refused: @escaping @MainActor (RemoteError?) -> Void) {
        if let page = RemoteFileReference.page(path, in: folder) { return openFile(page, taskID: taskID) }
        let followed = followedTaskID
        send(.workspaceFiles(taskID: taskID)) { [weak self] response in
            guard let self, self.followedTaskID == followed else { return }
            guard response.ok, let folder = response.workspaceRoot, folder.hasPrefix("/"),
                  let page = RemoteFileReference.page(path, in: URL(filePath: folder)) else { return refused(response.error) }
            self.openFile(page, taskID: taskID)
        }
    }

    private func openFile(_ page: URL, taskID: String) {
        let known = currentListTaskID == taskID ? tabs(for: taskID) : []
        let shown = known.first { $0.agentDriving != true && $0.url.map { Self.isSameFile($0, page) } == true }
        show(taskID: taskID, tabID: shown?.tabId)
        openAddress(page.absoluteString, inNewTab: shown == nil)
    }

    private static func isSameFile(_ address: String, _ page: URL) -> Bool {
        guard let shown = URL(string: address), shown.isFileURL else { return false }
        return shown.path(percentEncoded: false) == page.path(percentEncoded: false)
    }

    func answerPermission(_ answer: RemoteTabPermissionAnswer, to asked: Int? = nil) {
        guard let taskID, let tabID, let permission = shownPermission, asked == nil || asked == permission.prompt else { return }
        answeredPrompt = permission.prompt
        send(.answerTabPermission(taskID: taskID, tabID: tabID, prompt: permission.prompt, answer: answer)) { [weak self] response in
            guard let self, !response.ok else { return }
            let gone = response.error?.code == .notFound
            if !gone, self.answeredPrompt == permission.prompt { self.answeredPrompt = nil }
            guard self.taskID == taskID else { return }
            self.refusal = gone ? L10n.string("This permission request is no longer open.")
                : Self.refusal(response.error, host: self.hostName)
        }
    }

    func closeTab(_ tabID: String) {
        guard canControlTabs, let taskID else { return }
        closedHere.insert(tabID)
        send(.closeTab(taskID: taskID, tabID: tabID)) { [weak self] response in
            guard let self else { return }
            if !response.ok { self.closedHere.remove(tabID) }
            guard self.taskID == taskID else { return }
            if !response.ok { self.refusal = Self.refusal(response.error, host: self.hostName) }
        }
    }

    func closeTabs(_ tabIDs: [String], in taskID: String, refused: (@MainActor (String) -> Void)? = nil) {
        guard canControlTabs, !tabIDs.isEmpty else { return }
        if self.taskID == taskID { for tabID in tabIDs { closeTab(tabID) }; return }
        let revision = selectionRevision
        let refuse: @MainActor (RemoteBrowserModel, RemoteError?) -> Void = { browser, error in
            guard let refused else { return browser.refusal = Self.refusal(error, host: browser.hostName) }
            refused(RemoteHostModel.message(for: error, host: browser.hostName))
        }
        let restoreWatch: @MainActor (RemoteBrowserModel) -> Void = { browser in
            if browser.taskID == nil { browser.followList(ending: taskID) }
            else { browser.rewatch() }
        }
        currentListTaskID = nil
        send(listsTabs ? .watchTab(taskID: taskID, tabID: nil, maxWidth: nil, maxHeight: nil, listOnly: true)
             : .watchTab(taskID: taskID, tabID: nil, maxWidth: 320, maxHeight: 320)) { [weak self] response in
            guard let self else { return }
            guard self.selectionRevision == revision else { restoreWatch(self); return }
            guard response.ok else {
                refuse(self, response.error)
                restoreWatch(self)
                return
            }
            self.remember(response.tabs ?? [], for: taskID)
            var remaining = tabIDs.count
            for tabID in tabIDs {
                self.send(.closeTab(taskID: taskID, tabID: tabID)) { [weak self] response in
                    guard let self else { return }
                    if !response.ok, refused == nil || response.error?.code != .notFound { refuse(self, response.error) }
                    remaining -= 1
                    if remaining == 0 { restoreWatch(self) }
                }
            }
        }
    }

    func pagePoint(x: Double, y: Double, drawnWidth: Double, pageWidth: Double? = nil) -> (x: Double, y: Double)? {
        guard let width = pageWidth ?? frame?.viewportWidth, frame != nil, drawnWidth > 0, width > 0 else { return nil }
        let factor = width / drawnWidth
        return (x * factor, y * factor)
    }

    func copy(cut: Bool = false) {
        guard copiesFromPage else { return }
        input(.key(cut ? "Meta+x" : "Meta+c"))
    }

    func input(_ input: RemoteTabInput) {
        guard let taskID, let tabID else { return }
        if isAgentHolding, Self.isPageInput(input) {
            dropScroll()
            if [.click, .key, .text].contains(input.kind) || input.action == "down" { heldPresses &+= 1 }
            return
        }
        let isMove = input.kind == .mouse && input.action == "move"
        if isMove, movesUnderWay >= Self.movesAhead {
            nextMove = input
            return
        }
        if input.kind != .scroll {
            flushScroll()
            scrollFlush?.cancel()
            scrollFlush = nil
        }
        if let last = nextMove {
            nextMove = nil
            if !isMove { deliver(last, isMove: true, tabID: tabID, taskID: taskID) }
        }
        deliver(input, isMove: isMove, tabID: tabID, taskID: taskID)
    }

    var keysPileUp: Bool { keysUnderWay >= Self.keysAhead }

    private func deliver(_ input: RemoteTabInput, isMove: Bool, tabID: String, taskID: String) {
        if isMove { movesUnderWay += 1 }
        if input.kind == .key { keysUnderWay += 1 }
        if input.action == "down" { dragsBegun &+= 1 }
        let dragsBegun = dragsBegun
        copyPermit.note(input, taskID: taskID, tabID: tabID)
        let answered = input.kind == .navigate ? askToLoad(tabID) : nil
        send(.tabInput(taskID: taskID, tabID: tabID, input: input)) { [weak self] response in
            answered?(response.ok)
            guard let self else { return }
            if input.kind == .key { self.keysUnderWay -= 1 }
            if isMove {
                self.movesUnderWay -= 1
                if let next = self.nextMove { self.input(next) }
            }
            guard self.taskID == taskID, self.tabID == tabID else { return }
            self.heard(response, to: input, tabID: tabID, taskID: taskID, isNewestPress: dragsBegun == self.dragsBegun)
        }
    }

    private func heard(_ response: RemoteResponse, to input: RemoteTabInput, tabID: String, taskID: String, isNewestPress: Bool) {
        let isPress = [.click, .text, .key].contains(input.kind) || input.action == "up"
        guard !response.ok else {
            if let inputRefusal, isPress {
                if refusal == inputRefusal { refusal = nil }
                self.inputRefusal = nil
            }
            if let lostInput, input.kind == .click {
                if refusal == lostInput { refusal = nil }
                self.lostInput = nil
            }
            return
        }
        if response.error == RemoteHostModel.notConnected {
            guard isPress else { return }
            refusal = L10n.format("What you just typed or clicked may not have reached %@.", hostName)
            lostInput = refusal
            return
        }
        if response.error?.code == .notAllowed && (isAgentHolding || watchedTab?.waiting == RemoteProtocol.printWait) { return }
        if response.error?.pageWentOn == true {
            guard response.error == .pageMoved, isNewestPress, input.kind == .click || input.action == "up" else { return }
            return send(.tabInput(taskID: taskID, tabID: tabID,
                                  input: RemoteTabInput(kind: .mouse, x: input.x, y: input.y, action: "up")), nil)
        }
        refusal = Self.refusal(response.error, host: hostName)
        inputRefusal = response.error?.code == .notAllowed ? refusal : nil
    }

    nonisolated static let scrollCooldown: Duration = .milliseconds(40)

    func scroll(x: Double, y: Double, deltaX: Double, deltaY: Double) {
        guard !isAgentHolding, taskID != nil, tabID != nil else { return }
        let pending = scroll
        scroll = (x, y, (pending?.deltaX ?? 0) + deltaX, (pending?.deltaY ?? 0) + deltaY)
        guard scrollFlush == nil else { return }
        guard flushScroll() else { return }
        scrollFlush = Task { [weak self] in
            while true {
                try? await Task.sleep(for: Self.scrollCooldown)
                guard !Task.isCancelled, let self else { return }
                guard self.flushScroll() else {
                    self.scrollFlush = nil
                    return
                }
            }
        }
    }

    private func dropScroll() {
        nextMove = nil
        scroll = nil
        scrollFlush?.cancel()
        scrollFlush = nil
    }

    @discardableResult
    private func flushScroll() -> Bool {
        guard let pending = scroll else { return false }
        let deltaX = pending.deltaX.rounded(), deltaY = pending.deltaY.rounded()
        scroll = (pending.x, pending.y, pending.deltaX - deltaX, pending.deltaY - deltaY)
        guard deltaX != 0 || deltaY != 0 else { return false }
        input(RemoteTabInput(kind: .scroll, x: pending.x, y: pending.y, deltaX: deltaX, deltaY: deltaY))
        return true
    }

    static func refusal(_ error: RemoteError?, host: String) -> String {
        switch error?.code {
        case .notAllowed?: L10n.format("A window or dialog over this page waits on %@.", host)
        case .notFound?: L10n.string("This tab is closed.")
        case .rateLimited?: L10n.string("Too many requests. Try again in a moment.")
        default: L10n.string("The page didn't take that.")
        }
    }
}
