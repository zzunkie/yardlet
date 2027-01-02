import Foundation
import Observation
import UWP
import WinUI
import YardletRemote

@MainActor
final class MainWindows {
    private struct Held {
        let name: String
        weak var part: AnyObject?
    }

    private static let closingTime: Duration = .milliseconds(300)
    let model: AppModel
    let directory: RemoteHostDirectory
    let updater: WindowsUpdater?
    let signIn: HarnessSignIn
    let conversations: TaskConversations
    let folds = SidebarFolds()
    private(set) var all: [MainWindow] = []
    private let log = QAEventLog.shared
    private var active: Set<UUID> = []
    private var hostWindows: [String: RemoteHostWindow] = [:]
    private var hostDrafts: [String: RemoteComposerDrafts] = [:]
    private var hostsGeneration = 0
    private var externalAgentApprovals: ExternalAgentApprovals?
    private var linkNotices: LinkRequestNotices?
    private let shownPullRequests: ShownPullRequests
    private var isFollowing = false
    private var starting = StartingWindows<UUID>()
    private static let betweenWindows: Duration = .milliseconds(8)
    private var hasSavedForQuit = false
    var askedArchive = AskedOnce(after: 0)
    var askedReview = AskedOnce<UUID>()
    var onRestored: @MainActor () -> Void = {}
    var onOpen: @MainActor (MainWindow) -> Void = { _ in }
    var onChange: @MainActor () -> Void = {}
    var onHostTaskbar: @MainActor () -> Void = {}
    var windowHandles: [UInt64] { all.map(\.windowHandle) + hostWindows.values.map(\.windowHandle) }
    var onOfferUpdate: @MainActor () -> Void = {}
    var onRestart: @MainActor () -> Void = {}

    init(model: AppModel, directory: RemoteHostDirectory, updater: WindowsUpdater?) {
        self.model = model
        self.directory = directory
        self.updater = updater
        shownPullRequests = ShownPullRequests(read: { model.pullRequestTargets() }) { model.pullRequests.show($0) }
        signIn = HarnessSignIn(model: model)
        conversations = TaskConversations(model: model, log: QAEventLog.shared)
    }

    private func readWhenSeen(_ id: UUID) {
        for window in all where !window.isEnded {
            WindowsSight.shared.whenSeen(window.windowHandle, .task, id) { [model] in
                guard model.isSessionVisible(id) else { return }
                Task { await model.store.markRead(id: id) }
            }
        }
    }

    private static let agentSight = UUID()

    private func window(ofAgents center: ObjectIdentifier) -> MainWindow? {
        all.first { !$0.isEnded && $0.agentCenter == center }
    }

    private func followAgentSight() {
        let watch = model.personalAgentWatch
        watch.canSee = { [weak self] center in
            self?.window(ofAgents: center).map { WindowsSight.isSeen($0.windowHandle) } ?? true
        }
        watch.onUnseen = { [weak self, weak watch] center in
            guard let window = self?.window(ofAgents: center) else { return }
            WindowsSight.shared.whenSeen(window.windowHandle, .panel, Self.agentSight) { watch?.windowCameForward(of: center) }
        }
    }

    private static let questionPause: Duration = .milliseconds(600)

    var front: MainWindow? {
        openLater(model.splits)
        return all.first { $0.splits === model.splits } ?? all.first
    }

    func start() {
#if DEBUG
        WindowsSight.shared.followCheck()
#endif
        WindowsSight.shared.follow(self) { [weak self] in self?.tellActivity() }
        directory.openHostWindow = { [weak self] in self?.openHost($0) }
        directory.bringsHostWindowForward = true
        model.splitWindows.isSeen = { [weak self] id in
            guard let self else { return true }
            return self.all.first { $0.splits.id == id }.map { WindowsSight.isSeen($0.windowHandle) }
                ?? !self.starting.later.contains(id)
        }
        model.splitWindows.showsHome = { [weak self] id in
            self?.all.contains { $0.splits.id == id && $0.showsHomeWorkspace } ?? false
        }
        model.splitWindows.onUnseenUpdate = { [weak self] in self?.readWhenSeen($0) }
        followAgentSight()
        AppBrowser.shared.openSettings = { [weak self] destination in
            self?.model.bringForwardFromMenuBar()
            self?.front?.openSettings(destination)
        }
        model.remoteControl?.openSettings = { [weak self] in self?.showRemoteSettings() }
        linkNotices = model.remoteControl.map { LinkRequestNotices(service: $0, center: model.systemNotificationCenter) }
        WebPageKeys.window = { [weak self] press, window in self?.take(press, in: window) ?? false }
        WindowsAgentToolService.shared.confirmsSignIn = { [weak self] in
            await self?.confirmConnectorSignIn($0) ?? false
        }
        externalAgentApprovals = WindowsAgentToolService.shared.externalAgents.map { bridge in
            ExternalAgentApprovals(bridge: bridge) { [weak self] in self?.front?.dialogOwner }
        }
        model.resourceMonitor.mayRest = { [weak self] in self?.mayRestReadings ?? false }
        model.resourceMonitor.isQuiet = { [weak self] in self?.nothingRuns ?? false }
        ShownPreferences.shared.follow({ _ = $0.showsTaskServers }) { [weak model] in
            model?.resourceMonitor.lookNow()
            return model != nil
        }
        model.splitWindows.openSaved()
        openFirst()
        Task {
            let newestRuntimes = Task { await model.runtimeSelections.findNewest() }
            await model.restoreIndex(waitsForTitles: false, showsTasksUnread: true) { followModel() }
            if !isFollowing { followModel() }
            onRestored()
            model.startPullRequestLookups()
            model.startBackgroundWork(afterFinding: newestRuntimes)
            await restoreLater()
        }
    }

    private func followModel() {
        log.write("tasks: \(model.store.sessions.count)")
        isFollowing = true
        followPairedHosts()
        shownPullRequests.follow()
        let first = front
        first?.follow()
        fillOthers(all.reversed().filter { $0 !== first })
    }

    private func openFirst() {
        let stores = model.splitWindows.stores
        starting = StartingWindows(stores.map(\.id)) { id in
            stores.first { $0.id == id }.flatMap { DesktopWindowPlacement.saved(placementKey(of: $0)) }?.isMaximized == true
        }
        for id in starting.atOnce { stores.first { $0.id == id }.map { add($0) } }
    }

    private func fillOthers(_ open: [MainWindow]) {
        guard !open.isEmpty || !starting.later.isEmpty else { return }
        Task {
            for window in open {
                try? await Task.sleep(for: Self.betweenWindows)
                if !hasSavedForQuit { fill(window) }
            }
            while !starting.later.isEmpty {
                try? await Task.sleep(for: Self.betweenWindows)
                openNext()
            }
            log.write("main windows: \(all.count) at the start")
        }
    }

    private func openNext() {
        guard let id = starting.later.first else { return }
        if let splits = model.splitWindows.stores.first(where: { $0.id == id }) { openLater(splits) } else { _ = starting.take(id) }
    }

    private func openLater(_ splits: SplitStore) {
        guard starting.take(splits.id) else { return }
        let open = all.map(number), own = model.splitWindows.number(of: splits) ?? 1
        let above = StartingWindows<UUID>.above(own, among: open).flatMap { number in all.first { self.number($0) == number } }
        let window = MainWindow(splits, in: self)
        all.insert(window, at: StartingWindows<UUID>.place(of: own, among: open))
        window.open(behind: above?.windowHandle)
        onOpen(window)
        onChange()
        guard isFollowing else { return }
        followPairedHosts()
        fill(window)
    }

    private func number(_ window: MainWindow) -> Int { model.splitWindows.number(of: window.splits) ?? 1 }

    private func fill(_ window: MainWindow) {
        guard !window.isEnded else { return }
        if window !== front { WindowKeyboard.comesBehind(window.windowHandle) }
        window.follow()
    }

    private func showRemoteSettings() {
        if front?.showsDialog == true {
            if let free = all.first(where: { !$0.showsDialog }) { use(free) } else { openWindow() }
            model.bringForwardFromMenuBar()
        }
        front?.openSettings(SettingsDestination(.remote))
    }

    private func confirmConnectorSignIn(_ confirmation: ConnectorSignInConfirmation) async -> Bool {
        model.bringForwardFromMenuBar()
        let late = ConnectorLateWords.shared, waiting = L10n.string("Close this window to go on with the sign-in.")
        var isTold = false
        defer { if isTold { late.withdraw(confirmation.connector, waiting) } }
        while !Task.isCancelled, let front {
            if let answer = await front.confirmConnectorSignIn(confirmation) { return answer }
            if !isTold { late.tell(confirmation.connector, waiting) }
            isTold = true
            try? await Task.sleep(for: Self.questionPause)
        }
        return false
    }

    private func restoreLater() async {
        for seconds in [5, 5, 10, 20, 40, 80, 160] where model.storageFailure == nil && !model.hasRestoredIndex {
            try? await Task.sleep(for: .seconds(seconds))
            guard model.store.sessions.isEmpty else { return }
            await model.restoreIndex(again: true, showsTasksUnread: true)
            log.write("tasks later: \(model.store.sessions.count)")
        }
    }

    private func take(_ press: TerminalKeys.Press, in window: UInt64) -> Bool {
        if let host = hostWindows.values.first(where: { $0.windowHandle == window }) { return host.take(press) }
        return (all.first { $0.windowHandle == window } ?? front)?.take(press) ?? false
    }

    private func add(_ splits: SplitStore) {
        let window = MainWindow(splits, in: self)
        all.append(window)
        window.open()
        onOpen(window)
        onChange()
        if isFollowing { window.follow() }
    }

    func openWindow() {
        guard !hasSavedForQuit else { return }
        let source = front
        source?.savePlacement()
        let beside = source.flatMap { DesktopWindowPlacement.saved(placementKey(of: $0.splits))?.beside($0.stepBeside) }
        let splits = model.splitWindows.open(), key = placementKey(of: splits)
        if let beside { beside.save(key) } else { DesktopWindowPlacement.forget(key) }
        add(splits)
        log.write("main windows: \(all.count)")
    }

    func placementKey(of splits: SplitStore) -> String {
        DesktopWindowPlacement.mainWindowKey(number: model.splitWindows.number(of: splits) ?? 1)
    }

    func use(_ window: MainWindow) {
        guard !window.isEnded else { return }
        let changes = window !== front
        model.splitWindows.use(window.splits)
        if changes { window.takePages() }
    }

    func bringForward(_ owner: FrameworkElement?) {
        if let window = all.first(where: { $0.dialogOwner === owner }) { use(window) }
        model.bringForwardFromMenuBar()
    }

    func activityChanged(of window: MainWindow, isActive: Bool) {
        let comesForward = isActive && !active.contains(window.splits.id)
        if isActive { active.insert(window.splits.id) } else { active.remove(window.splits.id) }
        if isActive { use(window) }
        if isActive { WindowsSight.shared.cameForward() }
        if comesForward { Task { await model.refreshVisibleProviderTitles() } }
        tellActivity()
    }

    private var mayRestReadings: Bool {
        (WindowsSight.shared.isAway || !all.contains(where: \.isSeen)) && !hasWorkToRead
    }

    private var nothingRuns: Bool { !hasWorkToRead && model.taskShells.processIDs().isEmpty }

    private var hasWorkToRead: Bool {
        TaskResourceWindow.isOpen || model.hasRunningWork
            || model.sessionTools.runs.values.contains { !$0.state.isFinished }
    }

    private func tellActivity() {
        let isActive = !active.isEmpty && !WindowsSight.shared.isAway
        model.resourceMonitor.setApplicationActive(isActive)
        model.pullRequests.setApplicationActive(isActive)
        if isActive { model.reviewRemotePresence() }
    }

    func answer(closing window: MainWindow, quit: AppQuit?, tray: WindowsTrayIcon?) -> WindowsCloseToTray.Answer {
        if window.isEnded { return .close }
        if quit?.isLeaving == true { return quit?.mayClose() == true ? .close : .keep }
        if let quit, quit.isAsking {
            quit.start()
            return .keep
        }
        if all.count + starting.later.count > 1 {
            Task { await leave(window, quit: quit) }
            return .keep
        }
        if tray?.isShown == true { return .hide }
        return quit?.mayClose() ?? true ? .close : .keep
    }

    private func leave(_ window: MainWindow, quit: AppQuit?) async {
        if let quit, quit.isAsking { return quit.start() }
        if externalAgentApprovals?.isShown(over: window.dialogOwner) != true, await !window.closeDialogs() { return }
        guard await window.mayCloseNotes() else { return }
        guard !window.isEnded, !hasSavedForQuit, quit?.isAsking != true else { return }
        while !starting.later.isEmpty { openNext() }
        if all.count > 1 { end(window) } else { WindowsCloseToTray.askToClose(window.windowHandle) }
    }

    private func end(_ window: MainWindow) {
        externalAgentApprovals?.moveOn(from: window.dialogOwner)
        all.removeAll { $0 === window }
        active.remove(window.splits.id)
        DraftTyping.keepAll()
        window.end()
        model.splitWindows.close(window.splits)
        for other in all { other.savePlacement(as: placementKey(of: other.splits)) }
        DesktopWindowPlacement.forget(DesktopWindowPlacement.mainWindowKey(number: all.count + 1))
        tellActivity()
        window.hide()
        onChange()
        front?.takePages()
        log.write("main windows: \(all.count)")
        Task { [weak self] in
            try? await Task.sleep(for: Self.closingTime)
            window.close()
            self?.watchRelease(of: window)
        }
    }

    private func watchRelease(of window: MainWindow) {
        guard QABackground.isOn else { return }
        let parts = window.parts.map { Held(name: $0.key, part: $0.value) }
        Task { [log] in
            try? await Task.sleep(for: .seconds(5))
            let held = parts.filter { $0.part != nil }.map(\.name).sorted()
            log.write("closed main window: \(held.isEmpty ? "released" : "still held: \(held.joined(separator: ", "))")")
        }
    }

    func showResourceUsage(over source: UInt64) {
        TaskResourceWindow.open(over: source, monitor: model.resourceMonitor) { [model] task in
            Task { await model.openTaskFromMenuBar(task) }
        }
    }

    func receive(_ link: URL) {
        if WindowsOutsideLink.accepts(link), !AppBrowser.isAvailable, WindowsBrowser.openElsewhere(link) { return }
        model.bringForwardFromMenuBar()
        guard WindowsOutsideLink.accepts(link) else {
            front?.receive(link)
            return
        }
        log.write("links: opening a page from another app")
        model.openExternalLinks([link]) { WindowsBrowser.openElsewhere($0) }
    }

    func hideForQuit() {
        WindowsDialogThread.cancelAll()
        saveBeforeQuit()
        for hostWindow in Array(hostWindows.values) { hostWindow.close() }
        TaskResourceWindow.close()
        BrowserWindows.shared.close()
        for window in all { window.hide() }
    }

    func close() {
        for hostWindow in Array(hostWindows.values) { hostWindow.close() }
        TaskResourceWindow.close()
        BrowserWindows.shared.close()
        for window in all { window.close() }
    }

    func saveBeforeQuit(endsSession: Bool = false) {
        guard !hasSavedForQuit else { return }
        hasSavedForQuit = true
        starting.stop()
        DraftTyping.keepAll()
        for window in all { window.saveNotes() }
        if endsSession { rescueNotes() }
        model.followUps.stopForQuit()
        model.recordWorkForRestart(trigger: updater?.willApplyOnExit == true ? .update : .quit)
        model.mailbox.putWritingAside()
        directory.persistNow()
        saveWindowState()
        NativeSurfaceResourceRegistry.shared.stopAll()
    }

    private func rescueNotes() {
        var written: Set<String> = [], count = 0
        for window in all { count += window.rescueNotes(skipping: &written) }
        if count > 0 { log.write("notes: \(count) kept as new notes at the end of the session") }
    }

    var noteBooks: [NoteBook] { all.compactMap(\.noteBook) }

    func unsavedNotes() -> [String] { all.flatMap { $0.unsavedNotes() } }

    func saveWindowState() {
        DraftTyping.keepAll()
        for window in all {
            window.savePlacement()
            window.keepPlaces()
        }
        for drafts in hostDrafts.values { drafts.save() }
        model.persistBeforeQuit()
    }
}

extension MainWindows {
    @discardableResult
    func openHost(_ hostID: String) -> RemoteHostWindow? {
        if let open = hostWindows[hostID] {
            open.bringForward()
            return open
        }
        guard let hostModel = directory.model(for: hostID) else { return nil }
        let hostWindow = RemoteHostWindow(model: hostModel, directory: directory, drafts: drafts(for: hostModel),
                                          harnessesHere: { [model] in model.harnessesHere }, log: log)
        hostWindow.onClose = { [weak self] in self?.hostWindows[hostID] = nil }
        hostWindow.onTaskbarChange = { [weak self] in self?.onHostTaskbar() }
        hostWindow.onOpenLocalSettings = { [weak self] in self?.showSettings() }
        hostWindow.onNewWindow = { [weak self] in self?.openWindow() }
        hostWindow.onConnectAnother = { [weak self] in self?.showSettings(connecting: true) }
        hostWindow.onRemove = { [weak self] in
            self?.hostWindows[hostID] = nil
            self?.forgetHost(hostID)
        }
        hostWindows[hostID] = hostWindow
        hostWindow.open()
        hostWindow.bringForward()
        return hostWindow
    }

    private func showSettings(connecting: Bool = false) {
        model.bringForwardFromMenuBar()
        front?.showSettings(connecting: connecting)
    }

    func drafts(for hostModel: RemoteHostModel) -> RemoteComposerDrafts {
        if let drafts = hostDrafts[hostModel.id] { return drafts }
        let drafts = RemoteComposerDrafts()
        drafts.restore(from: hostModel.cacheFolder)
        hostDrafts[hostModel.id] = drafts
        return drafts
    }

    func forgetHost(_ hostID: String) {
        hostDrafts[hostID]?.stopSaving()
        hostWindows[hostID]?.close()
        for window in all { window.forgetHost(hostID) }
        hostDrafts[hostID] = nil
    }

    private func followPairedHosts() {
        hostsGeneration += 1
        let generation = hostsGeneration
        let paired = withObservationTracking {
            Set(directory.hosts.map(\.id))
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, generation == self.hostsGeneration else { return }
                self.followPairedHosts()
            }
        }
        guard !directory.isListUnreadable else { return }
        let known = all.reduce(into: Set(hostDrafts.keys).union(hostWindows.keys)) { $0.formUnion($1.knownHosts) }
        for hostID in known.subtracting(paired) { forgetHost(hostID) }
    }
}
