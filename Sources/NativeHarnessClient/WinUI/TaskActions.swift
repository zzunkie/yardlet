import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class TaskActions {
    private let source: TaskSource
    private let ownSplits: SplitStore?
    private let log: QAEventLog
    private let host: () -> UIElement?
    private let windowHandle: () -> UInt64
    private static let hostPatience = Duration.seconds(30)
    private var editedFolders: ProjectFolderList?
    private var editedInstructions: ProjectInstructions?
    private var isLookingForMissingFolders = false
    var onMovedToProject: (Project) -> Void = { _ in }
    var onNewNestedTask: (SessionRecord) -> Void = { _ in }
    var onBackToConversation: (UUID) -> Void = { _ in }
    var onOpenRemoteTask: @MainActor (String) -> Void = { _ in }
    var shownPlace: @MainActor () -> String = { "" }
    var manageAccounts: (@MainActor (HarnessKind) -> Void)?
    var openInNewTab: (@MainActor (UUID) -> Void)?
    var openSplitInNewTab: (@MainActor (UUID) -> Void)?
    var openInSplitView: (@MainActor (UUID) -> Void)?
    var canOpenInSplitView: @MainActor (UUID) -> Bool = { _ in true }
    var openInSidePanel: (@MainActor (UUID) -> Void)?
    var canOpenInSidePanel: @MainActor (UUID) -> Bool = { _ in true }
    var showsPage: @MainActor () -> Bool = { false }
    var willAskHost: @MainActor () -> Void = {}
    var tellRefusal: @MainActor (RemoteError?) -> Bool = { _ in false }

    init(source: TaskSource, splits: SplitStore? = nil, log: QAEventLog, host: @escaping () -> UIElement?,
         windowHandle: @escaping () -> UInt64) {
        self.source = source
        ownSplits = splits
        self.log = log
        self.host = host
        self.windowHandle = windowHandle
    }

    private func session(_ id: UUID) -> SessionRecord? {
        source.session(id)
    }

    func pullRequest(of id: UUID) -> TaskPullRequest? {
        session(id).flatMap { source.pullRequest(of: $0) }
    }

    func otherPullRequests(of id: UUID) -> [TaskPullRequest] {
        session(id).map { source.otherPullRequests(of: $0) } ?? []
    }

    var startsNestedTasks: Bool { model != nil }

    var managesWorkspace: Bool { model != nil }

    private func send(_ request: RemoteRequest, for tasks: [UUID], to model: RemoteHostModel,
                      answered: @escaping @MainActor (Bool) -> Void = { _ in }) {
        willAskHost()
        let ends = model.presses.begin(tasks)
        model.requestOnceBack(request) { [tellRefusal] response in
            tasks.forEach(ends)
            answered(response.ok)
            guard !response.ok, !tellRefusal(response.error) else { return }
            model.refuse(response.error, of: request.taskID)
        }
    }

    private func act(_ action: RemoteTaskAction, on session: SessionRecord, in model: RemoteHostModel) {
        guard model.taskActions else { return }
        send(.taskAction(taskID: session.id.uuidString, action: action), for: [session.id], to: model)
    }

    func tellAway() {
        guard case let .remote(model) = source, !tellRefusal(RemoteHostModel.notConnected) else { return }
        model.commandError = RemoteHostModel.message(for: RemoteHostModel.notConnected, host: model.name)
    }

    func perform(_ command: WindowsShortcut, on id: UUID) {
        guard let session = session(id) else { return }
        guard source.reachesTasks else { return tellAway() }
        if command == .markUnread || command == .rename, !source.managesTasks { return WindowsBeep.refuse() }
        switch command {
        case .togglePinned: togglePinned(id)
        case .markUnread: if !session.hasUnreadUpdate { markUnread(id) }
        case .rename: rename(id)
        case .archive: archive(id)
        default: break
        }
    }

    func perform(_ command: WindowsShortcut, onSplit id: UUID) {
        guard let split = splits?.splits.first(where: { $0.id == id }) else { return }
        switch command {
        case .togglePinned: togglePinnedSplit(id)
        case .rename: rename(split)
        case .archive: archive(split)
        default: break
        }
    }

    func rowFacts(of ids: [UUID], isTask: Bool) -> SidebarRowFacts {
        let signs = source.presses.signs
        let isWaiting = !signs.isEmpty && ids.contains { signs.contains($0) }
        guard let model else {
            let shown = isTask ? ids.first.flatMap { pullRequest(of: $0) } : nil
            return SidebarRowFacts(isWaiting: isWaiting, pullRequest: shown.flatMap(TaskPullRequestRowMark.init))
        }
        var facts = SidebarRowFacts(isWaiting: isWaiting, cpuPercent: SidebarTaskIndicatorProjection.cpuPercent(
            for: ids, busyCPU: model.resourceMonitor.busyCPU(of: ids)))
        guard isTask, let id = ids.first else { return facts }
        facts.isScheduledRun = model.scheduledTasks.scheduledTaskIDs.contains(id)
        facts.isRenaming = model.renamingFromConversationIDs.contains(id)
        facts.pullRequest = model.pullRequests.pullRequest(for: id).flatMap(TaskPullRequestRowMark.init)
        return facts
    }

    func place(of session: SessionRecord) -> String? {
        let place = switch source {
        case let .local(model): model.projects.displayName(for: session)
        case let .remote(model): model.sidebar.place(of: session)
        }
        return place.isEmpty ? nil : place
    }

    func hoverContent(of id: UUID, status: SidebarTaskStatus?, facts: SidebarRowFacts) -> SidebarHoverCardContent? {
        guard let session = session(id) else { return nil }
        let place = source.placeNames()(session)
        return SidebarHoverCardContent(
            session: session, projectName: place.isEmpty ? nil : place, status: status,
            isScheduledRun: facts.isScheduledRun, cpuPercent: facts.cpuPercent, pullRequest: facts.pullRequest,
            accountAssignment: model?.accountAssignments.assignment(for: id), computer: source.computer)
    }

    var hoverCard: SidebarHoverCard?
    var drag: TaskDrag?

    var conversations: TaskConversations?

    func readAhead(_ id: UUID) async {
        model?.prefetchSavedConversation(of: id)
        await conversations?.readAnswersAhead(of: id)
    }

    private var model: AppModel? {
        if case let .local(model) = source { model } else { nil }
    }

    private var splits: SplitStore? { ownSplits ?? model?.splits }

    private func reveal(_ next: UUID, unlessLeft wasOnPage: Bool, in model: AppModel, _ asked: KeyboardPromise) {
        guard splits === model.splits, model.store.selectedSessionID == next, wasOnPage || !showsPage() else { return }
        WindowKeyboard.noteReveal(of: asked)
        model.revealTask(next)
    }

    struct Family {
        var isCollapsed: Bool?
        var toggle: @MainActor () -> Void = {}
        var nesting = TaskNesting.Options.none
        var nested: [UUID] = []
    }

    func rowMenu(for id: UUID, family: @escaping @MainActor () -> Family?) -> MenuFlyout {
        menu { [weak self] menu in
            guard let self, let session = self.session(id) else { return }
            if let openInNewTab = self.openInNewTab {
                menu.items.append(Self.item(L10n.string("Open in New Tab")) { openInNewTab(id) })
            }
            if let openInSplitView = self.openInSplitView {
                let item = Self.item(L10n.string("Open in Split View")) { openInSplitView(id) }
                item.isEnabled = self.canOpenInSplitView(id)
                menu.items.append(item)
            }
            if let openInSidePanel = self.openInSidePanel {
                let item = Self.item(L10n.string("Open in Side Panel")) { openInSidePanel(id) }
                item.isEnabled = self.canOpenInSidePanel(id)
                menu.items.append(item)
            }
            if self.model != nil {
                menu.items.append(Self.item(L10n.string("New nested task")) { [weak self] in self?.startNested(under: id) })
            }
            if menu.items.size > 0 { menu.items.append(MenuFlyoutSeparator()) }
            let reaches = self.source.reachesTasks, changes = self.source.changesTasks
            menu.items.append(Self.item(L10n.string(session.isPinned ? "Unpin" : "Pin"), isEnabled: reaches) { [weak self] in
                self?.togglePinned(id)
            })
            menu.items.append(Self.item(L10n.string("Rename…"), isEnabled: changes) { [weak self] in self?.rename(id) })
            self.appendRenameFromConversation(of: session, to: menu)
            if self.canChooseAccount(of: session) {
                let account = self.accountItem(for: id)
                account.isEnabled = reaches
                menu.items.append(account)
            }
            if session.hasUnreadUpdate {
                menu.items.append(Self.item(L10n.string("Mark task as read"), isEnabled: reaches) { [weak self] in
                    self?.markRead(id)
                })
            } else {
                menu.items.append(Self.item(L10n.string("Mark task as unread"), isEnabled: changes) { [weak self] in
                    self?.markUnread(id)
                })
            }
            let family = family()
            if var family {
                if !changes { family.nesting = .none }
                self.appendFamily(family, of: id, to: menu)
            }
            if let mark = self.source.pullRequest(of: session).flatMap(TaskPullRequestRowMark.init) {
                menu.items.append(Self.item(mark.openTitle) { _ = WindowsBrowser.open(mark.url) })
            }
            if reaches { self.appendProjectMoves(of: session, to: menu) }
            let isFree = !self.source.presses.holds(id)
            menu.items.append(Self.item(L10n.string("Archive"), isEnabled: reaches && isFree) { [weak self] in self?.archive(id) })
            if let merged = self.mergedTasks(among: family?.nested ?? []) {
                menu.items.append(Self.item(merged.title) { [weak self] in self?.archiveMerged(merged.taskIDs) })
            }
            menu.items.append(Self.item(L10n.string("Delete task"), isEnabled: changes && isFree) { [weak self] in self?.delete(id) })
        }
    }

    private func appendFamily(_ family: Family, of id: UUID, to menu: MenuFlyout) {
        if let isCollapsed = family.isCollapsed {
            let toggle = family.toggle
            menu.items.append(Self.item(L10n.string(isCollapsed ? "Show nested sessions" : "Hide nested sessions")) {
                toggle()
            })
        }
        let options = family.nesting
        if let levelUp = options.levelUp {
            menu.items.append(Self.item(L10n.string("Move up one level")) { [weak self] in
                self?.nest(id, under: levelUp)
            })
        }
        if options.isNested {
            menu.items.append(Self.item(L10n.string("Detach to top level")) { [weak self] in
                self?.nest(id, under: nil)
            })
        }
        if !options.parents.isEmpty {
            let parents = MenuFlyoutSubItem()
            parents.text = L10n.string("Move under task")
            for parent in options.parents {
                parents.items.append(Self.item(parent.title) { [weak self] in self?.nest(id, under: parent.id) })
            }
            menu.items.append(parents)
        }
    }

    func titleMenu(for id: UUID) -> MenuFlyout {
        menu { [weak self] menu in
            guard let self, let session = self.session(id) else { return }
            if let name = self.source.accountName(of: session) {
                let account = Self.item(L10n.format("Account: %@", name)) {}
                account.isEnabled = false
                menu.items.append(account)
            }
            if self.canChooseAccount(of: session) { menu.items.append(self.accountItem(for: id)) }
            if self.model != nil {
                menu.items.append(Self.item(L10n.string("Harness settings…")) { [weak self] in self?.showHarnessSettings(id) })
            }
            if menu.items.size > 0 { menu.items.append(MenuFlyoutSeparator()) }
            if self.source.managesTasks {
                menu.items.append(Self.item(L10n.string("Rename task")) { [weak self] in self?.rename(id) })
            }
            self.appendRenameFromConversation(of: session, to: menu)
            menu.items.append(Self.item(L10n.string(session.isPinned ? "Unpin" : "Pin")) { [weak self] in
                self?.togglePinned(id)
            })
            self.appendProjectMoves(of: session, to: menu)
            menu.items.append(Self.item(L10n.string("Archive"), isEnabled: !self.source.presses.holds(id)) { [weak self] in
                self?.archive(id)
            })
            let original = self.source.originalConversation(of: session)
            if original.isKept {
                let open = Self.item(L10n.string("Open original conversation")) { [weak self] in self?.openOriginal(id) }
                open.isEnabled = original.canOpen
                menu.items.append(open)
            }
            menu.items.append(MenuFlyoutSeparator())
            if self.source.managesProjects {
                let folder = session.workspaceURL
                menu.items.append(Self.item(L10n.string("Show in File Explorer")) { WindowsFileExplorer.reveal(folder) })
            }
            menu.items.append(Self.item(L10n.string("Back to conversation")) { [weak self] in self?.onBackToConversation(id) })
            if let title = self.source.resumeTitle(of: session) {
                menu.items.append(MenuFlyoutSeparator())
                menu.items.append(Self.item(title) { [weak self] in self?.resume(id) })
            }
        }
    }

    func startNested(under id: UUID) {
        guard let session = session(id) else { return }
        log.write("nested draft: under \(QAEventLog.masked(session.title))")
        onNewNestedTask(session)
    }

    private func mergedTasks(among nested: [UUID]) -> SidebarMergedNestedTasks? {
        guard let model, !nested.isEmpty else { return nil }
        return SidebarMergedNestedTasks(nested: nested, pullRequest: { model.pullRequests.pullRequest(for: $0) },
                                        isHeld: { model.isArchiveHeld($0) })
    }

    private func archiveMerged(_ ids: [UUID]) {
        guard let model else { return }
        let tasks = ids.compactMap { session($0) }
        guard !tasks.isEmpty else { return }
        let content = StackPanel()
        content.spacing = 8
        content.children.append(Self.text(SidebarMergedNestedTasks.confirmationList(tasks.map(\.title))))
        if model.containsAttachedCodexTask(tasks) {
            content.children.append(Self.text(L10n.string("Archive attached Codex tasks confirmation")))
        }
        noteQueuedChildTasks(of: tasks, in: content)
        ask(title: L10n.string("Archive tasks with merged pull requests?"), content: content,
            confirm: L10n.string("Archive tasks")) { [weak self] in
            guard !WindowsBeep.refuses(held: await !model.archiveUnlessHeld(tasks)) else { return }
            self?.log.write("archived merged: \(tasks.count) tasks")
        }
    }

    private func noteQueuedChildTasks(of tasks: [SessionRecord], in content: StackPanel) {
        guard model?.hasQueuedChildTask(tasks) == true else { return }
        content.children.append(Self.text(L10n.string("Subtasks that still wait to start will be stopped.")))
    }

    private func appendRenameFromConversation(of session: SessionRecord, to menu: MenuFlyout) {
        guard let model, RecentConversationTitle.isOffered(for: session.harness) else { return }
        let id = session.id
        let item = Self.item(L10n.string("Rename from Recent Conversation")) { [weak self] in
            guard let self, let session = self.session(id) else { return }
            self.log.write("rename from conversation: \(QAEventLog.masked(session.title))")
            Task { await model.renameFromRecentConversation(session) }
        }
        item.isEnabled = !model.renamingFromConversationIDs.contains(id)
        menu.items.append(item)
    }

    private func appendProjectMoves(of session: SessionRecord, to menu: MenuFlyout) {
        guard source.managesTasks else { return }
        let id = session.id
        let options = source.projectMoves(of: session)
        let makesProject = options.canMakeProject && model != nil
        if !options.destinations.isEmpty || makesProject {
            let places = MenuFlyoutSubItem()
            places.text = TaskProjectMove.moveTitle
            for project in options.destinations {
                places.items.append(Self.item(project.name) { [weak self] in self?.move(id, to: project) })
            }
            if makesProject {
                if !options.destinations.isEmpty { places.items.append(MenuFlyoutSeparator()) }
                places.items.append(Self.item(TaskProjectMove.newProjectTitle) { [weak self] in self?.makeProject(from: id) })
            }
            menu.items.append(places)
        }
        if options.removableFrom != nil {
            menu.items.append(Self.item(TaskProjectMove.chatsTitle) { [weak self] in self?.move(id, to: nil) })
        }
    }

    func move(_ id: UUID, to project: Project?) {
        guard let session = session(id) else { return }
        log.write("moved: \(QAEventLog.masked(session.title)) to \(project.map { QAEventLog.masked($0.name) } ?? "chats")")
        switch source {
        case let .local(model):
            Task {
                guard await model.moveTask(session, to: project) != nil, let project,
                      model.store.selectedSessionID == session.id else { return }
                onMovedToProject(project)
            }
        case let .remote(model): act(.init(.move, value: project?.id.uuidString), on: session, in: model)
        }
    }

    func makeProject(from id: UUID) {
        guard let model, let session = session(id), let owner = host() as? FrameworkElement else { return }
        NewProjectDialog(request: model.newProjectRequest(for: session), windowHandle: windowHandle).show(in: owner) {
            [weak self] name, folders in
            self?.log.write("made project: \(QAEventLog.masked(name))")
            Task {
                guard let project = await model.makeProject(from: session, name: name, additionalRoots: folders),
                      model.store.selectedSessionID == session.id else { return }
                self?.onMovedToProject(project)
            }
        }
    }

    func stop(_ id: UUID) {
        guard let session = session(id), session.status == .running || session.status == .waitingForApproval else { return }
        log.write("stop: \(QAEventLog.masked(session.title))")
        switch source {
        case let .local(model): Task { await model.stopByPress(session) }
        case let .remote(model): model.stopTurn(session.id.uuidString)
        }
    }

    func resume(_ id: UUID) {
        guard let session = session(id) else { return }
        log.write("resumed: \(QAEventLog.masked(session.title))")
        switch source {
        case let .local(model): Task { await model.presses.during(id) { await model.resume(session) } }
        case let .remote(model): act(.init(.resume), on: session, in: model)
        }
    }

    func openOriginal(_ id: UUID) {
        guard let session = session(id) else { return }
        log.write("original conversation: \(QAEventLog.masked(session.title))")
        switch source {
        case let .local(model):
            let wasOnPage = showsPage(), asked = WindowKeyboard.promise(), end = WindowKeyboard.ask()
            Task {
                defer { end() }
                guard let original = await model.presses.during(id, { await model.openOriginalClaudeConversation(from: session) })
                else { return }
                reveal(original.id, unlessLeft: wasOnPage, in: model, asked)
            }
        case let .remote(model):
            let end = WindowKeyboard.ask(), place = shownPlace()
            Task {
                defer { end() }
                let original = await model.presses.during(id) { await model.originalConversation(of: session) }
                if let original, place == shownPlace() { onOpenRemoteTask(original) }
            }
        }
    }

    private func menu(_ fill: @escaping @MainActor (MenuFlyout) -> Void) -> MenuFlyout {
        let menu = MenuFlyout()
        menu.opening.addHandler { sender, _ in
            guard let menu = sender as? MenuFlyout else { return }
            menu.items.clear()
            fill(menu)
            DesignMenus.dress(menu, of: .sidebarRows)
        }
        return menu
    }

    static func item(_ title: String, isEnabled: Bool = true, action: @escaping @MainActor () -> Void) -> MenuFlyoutItem {
        let item = MenuFlyoutItem()
        item.text = title
        item.isEnabled = isEnabled
        item.click.addHandler { _, _ in action() }
        return item
    }

    func nest(_ id: UUID, under parent: UUID?) {
        guard let session = session(id) else { return }
        let above = parent.flatMap { self.session($0)?.title }
        log.write("nested: \(QAEventLog.masked(session.title)) under \(above.map { QAEventLog.masked($0) } ?? "top level")")
        switch source {
        case let .local(model): Task { await model.nest(id, under: parent) }
        case let .remote(model): act(.init(.nest, value: parent?.uuidString), on: session, in: model)
        }
    }

    func togglePinned(_ id: UUID) {
        guard let session = session(id) else { return }
        log.write("\(session.isPinned ? "unpinned" : "pinned"): \(QAEventLog.masked(session.title))")
        switch source {
        case let .local(model): Task { await model.togglePinned(session) }
        case let .remote(model): send(.setPinned(taskID: session.id.uuidString, pinned: !session.isPinned), for: [id], to: model)
        }
    }

    func markRead(_ id: UUID) {
        log.write("marked read: \(QAEventLog.masked(session(id)?.title ?? ""))")
        switch source {
        case let .local(model): Task { await model.store.markRead(id: id) }
        case let .remote(model):
            if model.isConnected || !tellRefusal(RemoteHostModel.notConnected) { model.markRead([id.uuidString]) }
        }
    }

    func markUnread(_ id: UUID) {
        guard let session = session(id) else { return }
        log.write("marked unread: \(QAEventLog.masked(session.title))")
        switch source {
        case let .local(model): Task { await model.store.markUnread(id: id) }
        case let .remote(model): act(.init(.markUnread), on: session, in: model)
        }
    }

    func archive(_ id: UUID) {
        guard let session = session(id) else { return }
        guard !WindowsBeep.refuses(held: source.presses.holds(id)) else { return }
        let losses = lossesOfArchiving(session)
        guard !losses.isEmpty else {
            let end = WindowKeyboard.ask()
            Task {
                await archiveNow(id)
                end()
            }
            return
        }
        let content = StackPanel()
        content.spacing = 8
        for loss in losses { content.children.append(Self.text(loss)) }
        noteQueuedChildTasks(of: [session], in: content)
        ask(title: L10n.string("Archive task?"), content: content,
            confirm: L10n.string("Archive")) { [weak self] in await self?.archiveNow(id) }
    }

    private func lossesOfArchiving(_ session: SessionRecord) -> [String] {
        var losses: [String] = []
        if AppModel.isWorking(session) {
            losses.append(L10n.format("“%@” is still working. Archiving it stops that work.", session.title))
        } else if model?.hasWorkBesideTurn(session) == true {
            losses.append(L10n.format("A command or agent that “%@” started is still running. Archiving the task stops it.",
                                      session.title))
        }
        if model?.runsProgramInTerminal(session.id) == true {
            losses.append(L10n.string("A program is still running in its terminal. Archiving the task ends it."))
        }
        return losses
    }

    private func archiveNow(_ id: UUID) async {
        guard let session = session(id) else { return }
        guard !WindowsBeep.refuses(held: source.presses.holds(id)) else { return }
        log.write("archived: \(QAEventLog.masked(session.title))")
        switch source {
        case let .local(model): await model.archive(session)
        case let .remote(model):
            _ = WindowKeyboard.ask(lasting: Self.hostPatience)
            send(.archiveTask(taskID: session.id.uuidString), for: [id], to: model)
        }
    }

    private func canChooseAccount(of session: SessionRecord) -> Bool {
        source.managesTasks && TaskAccountSwitch.supports(session.harness)
    }

    private func accountItem(for id: UUID) -> MenuFlyoutItem {
        Self.item(L10n.string("Choose account…")) { [weak self] in self?.chooseAccount(id) }
    }

    func chooseAccount(_ id: UUID) {
        guard let session = session(id), let owner = host() as? FrameworkElement else { return }
        TaskAccountDialog(source: source, task: session, log: log, manage: manageAccounts).show(in: owner)
    }

    func showHarnessSettings(_ id: UUID, section: HarnessSettingsSection = .controls) {
        guard let model, let session = session(id), let owner = host() as? FrameworkElement else { return }
        TaskHarnessSettingsDialog(model: model, task: session, section: section, log: log,
                                  fork: { [weak self] in await self?.branch(id) }).show(in: owner)
    }

    func review(_ request: CodexReviewRequest) {
        guard let model else { return }
        guard let owner = host() as? FrameworkElement else {
            model.pendingCodexReview = nil
            return
        }
        CodexReviewDialog(request: request, log: log).show(in: owner) { target in
            if model.pendingCodexReview?.id == request.id { model.pendingCodexReview = nil }
            guard let target else { return }
            Task { await model.startCodexReview(target, in: request.session, submittedDraft: request.draft) }
        }
    }

    func fork(_ id: UUID) {
        guard let session = session(id) else { return }
        switch source {
        case .local: Task { await branch(id) }
        case let .remote(model):
            guard !WindowsBeep.refuses(held: model.presses.holds(id)) else { return }
            willAskHost()
            let end = WindowKeyboard.ask(lasting: Self.hostPatience), place = shownPlace()
            model.fork(session.id.uuidString, turnID: nil) { [weak self] response in
                defer { end() }
                guard let self else { return }
                if response.ok, let forked = response.taskId {
                    if place == self.shownPlace() { self.onOpenRemoteTask(forked) }
                } else if !response.ok, !self.tellRefusal(response.error) {
                    model.refuse(response.error, of: session.id.uuidString)
                }
            }
        }
    }

    func branch(_ id: UUID, at point: BranchPoint = .latest) async {
        guard let model, let session = session(id) else { return }
        guard !WindowsBeep.refuses(held: model.presses.holds(id)) else { return }
        let wasOnPage = showsPage(), asked = WindowKeyboard.promise(), end = WindowKeyboard.ask()
        defer { end() }
        guard let child = await model.branch(session, at: point, askedIn: splits?.id) else { return }
        log.write("branched: \(QAEventLog.masked(session.title))")
        reveal(child.id, unlessLeft: wasOnPage, in: model, asked)
    }

    func rename(_ id: UUID) {
        guard let session = session(id) else { return }
        let field = TextBox()
        field.text = remote?.untakenTitles[id] ?? session.title
        field.placeholderText = L10n.string("Task title")
        DroppedWords.take(on: field)
        try? AutomationProperties.setName(field, L10n.string("Task title"))
        field.takesKeyboardWithAllChosen()
        ask(title: L10n.string("Rename task"), content: field, confirm: L10n.string("Rename"),
            isDefault: true, typing: field, needsWords: true,
            onCancel: { [weak self] in self?.remote?.untakenTitles[id] = nil }) { [weak self] in
            let title = field.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let self, !title.isEmpty, let session = self.session(id) else { return }
            self.log.write("renamed: \(QAEventLog.masked(title))")
            switch self.source {
            case let .local(model): await model.rename(session, to: title)
            case let .remote(model): self.rename(session, to: title, in: model)
            }
        }
    }

    func rename(_ session: SessionRecord, to title: String, in model: RemoteHostModel) {
        guard model.taskActions else { return }
        model.untakenTitles[session.id] = title
        send(.taskAction(taskID: session.id.uuidString, action: .init(.rename, value: title)), for: [session.id], to: model) { isTaken in
            if isTaken { model.tookTitle(title, of: session.id) }
        }
    }

    private var remote: RemoteHostModel? {
        if case let .remote(model) = source { model } else { nil }
    }

    func splitMenu(_ split: @escaping @MainActor () -> SplitGroup?) -> MenuFlyout {
        menu { [weak self] menu in
            guard let self, let split = split() else { return }
            menu.items.append(Self.item(L10n.string("Rename split view…")) { [weak self] in self?.rename(split) })
            menu.items.append(Self.item(L10n.string(split.isPinned ? "Unpin split view" : "Pin split view")) { [weak self] in
                self?.togglePinnedSplit(split.id)
            })
            self.appendSplitEnding(split, to: menu)
        }
    }

    func splitRowMenu(for id: UUID) -> MenuFlyout {
        menu { [weak self] menu in
            guard let self, let split = self.splits?.splits.first(where: { $0.id == id }) else { return }
            if let openSplitInNewTab = self.openSplitInNewTab {
                menu.items.append(Self.item(L10n.string("Open in New Tab")) { openSplitInNewTab(id) })
                menu.items.append(MenuFlyoutSeparator())
            }
            menu.items.append(Self.item(L10n.string(split.isPinned ? "Unpin" : "Pin")) { [weak self] in
                self?.togglePinnedSplit(id)
            })
            menu.items.append(Self.item(L10n.string("Rename split view…")) { [weak self] in self?.rename(split) })
            self.appendSplitEnding(split, to: menu)
        }
    }

    private func appendSplitEnding(_ split: SplitGroup, to menu: MenuFlyout) {
        menu.items.append(Self.item(L10n.string("End split view")) { [weak self] in
            WindowKeyboard.ask()()
            self?.splits?.dissolve(split.id)
        })
        menu.items.append(MenuFlyoutSeparator())
        let archive = Self.item(L10n.string("Archive tasks…")) { [weak self] in self?.archive(split) }
        archive.isEnabled = !members(of: split).isEmpty
        menu.items.append(archive)
    }

    func togglePinnedSplit(_ id: UUID) {
        splits?.togglePinned(id)
    }

    func splitRowButtons(for id: UUID) -> SidebarRowEnd.SplitButtons {
        let split: @MainActor () -> SplitGroup? = { [weak self] in self?.splits?.splits.first { $0.id == id } }
        return .init(isPinned: { split()?.isPinned ?? false },
                     togglePin: { [weak self] in self?.togglePinnedSplit(id) },
                     archive: { [weak self] in
                         if let split = split() { self?.archive(split) }
                     })
    }

    func members(of split: SplitGroup) -> [SessionRecord] {
        split.sessionIDs.compactMap(session)
    }

    func rename(_ split: SplitGroup) {
        guard let splits else { return }
        let field = TextBox()
        field.text = split.customName ?? ""
        field.header = Self.text(L10n.string("Leave the name empty to show the tasks' titles."))
        field.placeholderText = L10n.string("Split view name")
        DroppedWords.take(on: field)
        try? AutomationProperties.setName(field, L10n.string("Split view name"))
        field.takesKeyboardWithAllChosen()
        ask(title: L10n.string("Rename split view"), content: field, confirm: L10n.string("Save"), isDefault: true,
            typing: field) {
            splits.rename(split.id, to: field.text)
        }
    }

    func archive(_ split: SplitGroup) {
        let members = members(of: split)
        guard let model, !members.isEmpty else { return }
        let content = StackPanel()
        content.spacing = 8
        content.children.append(Self.text(L10n.format("Archive split view confirmation", Int64(members.count))))
        noteQueuedChildTasks(of: members, in: content)
        ask(title: L10n.string("Archive the split view's tasks?"), content: content,
            confirm: L10n.string("Archive tasks")) { [weak self] in
            guard let self else { return }
            await model.archive(self.members(of: split))
        }
    }

    func delete(_ id: UUID) {
        guard let session = session(id) else { return }
        if NewDesign.shows(.deleteChoice), let model { return delete(session, in: model) }
        let key = source.isAttached(session) ? "Delete attached Codex task confirmation" : "Delete task confirmation"
        ask(title: L10n.string("Delete task?"), content: Self.text(L10n.format(key, session.title)),
            confirm: L10n.string("Delete task")) { [weak self] in
            guard let self, let session = self.session(id) else { return }
            guard !WindowsBeep.refuses(held: self.source.presses.holds(id)) else { return }
            self.log.write("deleted: \(QAEventLog.masked(session.title))")
            switch self.source {
            case let .local(model): await model.delete(session)
            case let .remote(model):
                _ = WindowKeyboard.ask(lasting: Self.hostPatience)
                self.act(.init(.delete, confirmed: true), on: session, in: model)
            }
        }
    }

    private func delete(_ asked: SessionRecord, in model: AppModel) {
        let question = TaskDeleteQuestion(asked)
        ask(title: question.confirmation.title, content: question.content, confirm: L10n.string("Delete task"),
            dress: question.dress) { [weak self] in
            guard let self, let session = self.session(asked.id) else { return }
            guard !WindowsBeep.refuses(held: self.source.presses.holds(asked.id)) else { return }
            let copy = question.confirmation.providerCopy
            self.log.write("deleted\(copy == .deleted ? " with its harness's copy" : ""): \(QAEventLog.masked(session.title))")
            await model.delete(session, providerCopy: copy)
        }
    }

    func projectMenu(for group: @escaping @MainActor () -> WorkspaceGroup?,
                     newTask: @escaping @MainActor () -> (@MainActor () -> Void)?) -> MenuFlyout {
        menu { [weak self] menu in
            guard let self, let group = group() else { return }
            let isPinned = group.project?.isPinned ?? false
            let pin = Self.item(L10n.string(isPinned ? "Unpin project" : "Pin project")) { [weak self] in
                self?.togglePinned(group)
            }
            let ownsProjects = self.source.managesProjects
            pin.isEnabled = group.project != nil && (ownsProjects || self.source.changesTasks)
            menu.items.append(pin)
            let edit = Self.item(L10n.string("Edit project")) { [weak self] in self?.edit(group) }
            edit.isEnabled = group.project != nil && ownsProjects
            menu.items.append(edit)
            if let newTask = newTask() {
                menu.items.append(Self.item(L10n.string("New task in project"), action: newTask))
            }
            menu.items.append(MenuFlyoutSeparator())
            let folder = group.workspaceURL
            let reveal = Self.item(L10n.string("Show in File Explorer")) { WindowsFileExplorer.reveal(folder) }
            reveal.isEnabled = ownsProjects
            menu.items.append(reveal)
            menu.items.append(MenuFlyoutSeparator())
            let archive = Self.item(L10n.string("Archive chats")) { [weak self] in self?.archiveChats(group) }
            archive.isEnabled = !group.sessions.isEmpty && self.source.changesTasks
            menu.items.append(archive)
            if self.model != nil {
                let missing = Self.item(L10n.string("Archive tasks with missing folders…")) { [weak self] in
                    self?.archiveMissingFolderTasks(in: group.sessions)
                }
                missing.isEnabled = !group.sessions.isEmpty
                menu.items.append(missing)
            }
            menu.items.append(MenuFlyoutSeparator())
            let remove = Self.item(L10n.string("Remove project")) { [weak self] in self?.remove(group) }
            remove.isEnabled = group.project != nil && ownsProjects
            menu.items.append(remove)
        }
    }

    func togglePinned(_ group: WorkspaceGroup) {
        guard let project = group.project else { return }
        switch source {
        case let .local(model): model.projects.togglePinned(project.id)
        case let .remote(model):
            guard let id = model.sidebar.projectIDs[group.workspaceURL.standardizedFileURL] else { return }
            send(.projectAction(projectID: id, pinned: !project.isPinned, archive: false), for: [], to: model)
        }
    }

    func archiveChats(_ group: WorkspaceGroup) {
        let content = StackPanel()
        content.spacing = 8
        content.children.append(Self.text(L10n.format("Archive project chats confirmation", group.displayName,
                                                      group.sessions.count)))
        if group.sessions.contains(where: { source.isAttached($0) }) {
            content.children.append(Self.text(L10n.string("Archive attached Codex tasks confirmation")))
        }
        noteQueuedChildTasks(of: group.sessions, in: content)
        ask(title: L10n.string("Archive project chats?"), content: content, confirm: L10n.string("Archive chats")) {
            [weak self] in
            guard let self else { return }
            self.log.write("archived chats: \(QAEventLog.masked(group.displayName))")
            switch self.source {
            case let .local(model): await model.archiveChats(of: group)
            case let .remote(model):
                guard let id = model.sidebar.projectIDs[group.workspaceURL.standardizedFileURL] else { return }
                self.send(.projectAction(projectID: id, pinned: nil, archive: true), for: group.sessions.map(\.id), to: model)
            }
        }
    }

    func archiveMissingFolderTasks(in sessions: [SessionRecord]) {
        guard let model, !isLookingForMissingFolders else { return }
        isLookingForMissingFolders = true
        Task {
            let plan = await model.missingFolderArchivePlan(in: sessions)
            isLookingForMissingFolders = false
            log.write("missing folders: \(plan.tasks.count) tasks, \(plan.skipped) skipped")
            let content = StackPanel()
            content.spacing = 8
            content.children.append(Self.text(L10n.format("Missing folder archive confirmation", Int64(plan.tasks.count),
                                                          Int64(plan.skipped))))
            if model.containsAttachedCodexTask(plan.tasks) {
                content.children.append(Self.text(L10n.string("Archive attached Codex tasks confirmation")))
            }
            noteQueuedChildTasks(of: plan.tasks, in: content)
            let hasTasks = !plan.tasks.isEmpty
            ask(title: L10n.string("Archive tasks with missing folders?"), content: content,
                confirm: L10n.string(hasTasks ? "Archive tasks" : "OK"), isDefault: !hasTasks, cancels: hasTasks) {
                if hasTasks { await model.archiveMissingFolderTasks(plan) }
            }
        }
    }

    func remove(_ group: WorkspaceGroup) {
        ask(title: L10n.string("Remove project?"),
            content: Self.text(L10n.format("Remove project confirmation", group.displayName)),
            confirm: L10n.string("Remove project")) { [weak self] in
            guard let self, let model = self.model, let id = group.project?.id else { return }
            self.log.write("removed project: \(QAEventLog.masked(group.displayName))")
            model.removeProject(id)
        }
    }

    func edit(_ group: WorkspaceGroup) {
        guard let model, let id = group.project?.id, let project = model.projects.project(id: id) else { return }
        let opened = project.name
        let name = TextBox()
        name.header = SettingsGroup.text(L10n.string("Project name"))
        name.text = opened
        DroppedWords.take(on: name)
        try? AutomationProperties.setName(name, L10n.string("Project name"))
        let folders = ProjectFolderList()
        editedFolders = folders
        let content = ConnectorSetupParts.column(spacing: ProjectFolderList.spacing, [name, folders.view])
        content.width = ContentDialog.width(ProjectFolderList.width, over: host()?.xamlRoot)
        if let instructions = model.yardletInstructions {
            let section = ProjectInstructions(instructions, for: id)
            editedInstructions = section
            content.children.append(section.view)
        }
        folders.onChange = { [weak self] change in
            switch change {
            case .add:
                self?.addFolders(to: id)
            case let .makePrimary(folder):
                _ = self?.model?.projects.setPrimaryRoot(folder, for: id)
                self?.showFolders(of: id)
            case let .remove(folder):
                _ = self?.model?.projects.removeRoot(folder, from: id)
                self?.showFolders(of: id)
            }
        }
        showFolders(of: id)
        ask(title: L10n.string("Edit project"), content: ConnectorSetupParts.scrolling(content), confirm: L10n.string("Done"),
            isDefault: true, cancels: false, typing: name) {
            let words = name.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty, words != opened else { return }
            model.projects.rename(id, to: words)
        }
    }

    private func addFolders(to id: UUID) {
        guard let model else { return }
        let list = editedFolders
        Task {
            guard let chosen = await WindowsFolderPicker.chooseItems(window: windowHandle(), title: L10n.string("Add folder"),
                                                                     folders: true) else { return }
            for folder in chosen { _ = model.projects.addRoot(folder.standardizedFileURL, to: id) }
            if list === editedFolders { showFolders(of: id) }
        }
    }

    private func showFolders(of id: UUID) {
        guard let projects = model?.projects, let project = projects.project(id: id) else { return }
        editedFolders?.show(project.roots.map { root in
            let isPrimary = Project.isSamePath(root, project.primaryRoot)
            return .init(folder: root, isPrimary: isPrimary, canMakePrimary: !isPrimary && projects.canMakePrimary(root, of: id),
                         canRemove: !isPrimary)
        })
    }

    private func ask(title: String, content: UIElement, confirm: String, isDefault: Bool = false, cancels: Bool = true,
                     typing field: TextBox? = nil, needsWords: Bool = false,
                     dress: @MainActor (ContentDialog, XamlRoot) -> Void = { _, _ in },
                     onCancel: @escaping @MainActor () -> Void = {}, action: @escaping @MainActor () async -> Void) {
        guard let root = host()?.xamlRoot else { return }
        let dialog = ContentDialog()
        dialog.title = title
        dialog.content = content
        dialog.primaryButtonText = confirm
        if cancels { dialog.closeButtonText = L10n.string("Cancel") }
        dialog.defaultButton = isDefault ? .primary : .close
        let typing = needsWords ? field?.textChanged.addHandler { sender, _ in
            let words = (sender as? TextBox)?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            dialog.isPrimaryButtonEnabled = !words.isEmpty
        } : nil
        dress(dialog, root)
        dialog.place(over: root)
        let opened = field?.text
        Task {
            let result = await DialogLeaving.answer(of: dialog) { field?.text != opened }
            typing?.dispose()
            guard let result, result == .primary || !cancels else { return onCancel() }
            let end = WindowKeyboard.ask()
            await action()
            end()
        }
    }

    private static func text(_ words: String) -> TextBlock {
        let block = TextBlock()
        WholeWords.show(words, in: block)
        block.textWrapping = .wrap
        return block
    }
}
