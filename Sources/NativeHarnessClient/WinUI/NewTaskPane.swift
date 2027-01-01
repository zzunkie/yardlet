import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class NewTaskPane {
    let view = Grid()
    var onStarted: ((SessionRecord.ID) -> Void)?
    var onOpenTask: ((SessionRecord.ID) -> Void)?
    var onOpenSchedule: ((UUID) -> Void)?
    var onOpenEvent: ((CalendarEvent) -> Void)?
    var onImportConversation: (() -> Void)? {
        get { recent.onImportConversation }
        set { recent.onImportConversation = newValue }
    }
    var onImportFromOtherApps: (() -> Void)? {
        get { recent.onImportFromOtherApps }
        set { recent.onImportFromOtherApps = newValue }
    }
    var onOpenUsage: (() -> Void)?
    var onManageAccounts: ((_ harness: HarnessKind, _ adding: Bool) -> Void)?
    var onManageHarnesses: (() -> Void)?
    var takesWorkspace: @MainActor () -> Bool = { false }
    var reply: NewTaskHomeReplyPane? {
        didSet { attachReply() }
    }

    private let model: AppModel
    private let splits: SplitStore
    private let log: QAEventLog
    private let signIn: HarnessSignIn
    private let windowHandle: () -> UInt64
    private let card = ComposerCard(metrics: .newTask)
    private let commandList = ComposerCommandList()
    private var readCommands: (place: CommandPlace, source: ComposerCommandList.Source)?
    private lazy var mentionList = ComposerMentionList(field: card.field, log: log)
    private let chips = ComposerOptionChips()
    private var accountPicker: NewTaskAccountPicker?
    private let attachments: ComposerAttachments
    private let recent = NewTaskRecentTasks()
    private let isDesign: Bool
    private let home: any NewTaskHomePage
    private var bottom: StackPanel { home.bottom }
    private let hero = StackPanel()
    let heroTitle: NewTaskTitle
    private let sendButton = ComposerParts.sendButton(name: L10n.string("Start task"))
    private let starting = ProgressRing()
    private let failure = NewTaskFailure()
    private let guidance = NewTaskGuidance()
    private let accountLine = MiddleLabel(size: 12, weight: 400)
    private var startingAccount: AccountAssignment?
    private let signInRow: SignInRow
    private var harnesses: [HarnessKind] = []
    private var lookedForRuntimes = false
    private var textInDraft: String?
    private let typing = DraftTyping()
    private var settingsGeneration = 0
    private var followGeneration = 0
    private var textReads = 0
    private let pace = RedrawPace()
    private var missedChange = false
    private var repository: (folder: URL?, contains: Bool) = (nil, false)
    private var shownRecent: [String]?
    private var shownRecentRows: Bool?
    private var isShown = false
    private var ticking: Task<Void, Never>?
    private var folderGit: (folder: URL?, state: NewTaskFolderGitState) = (nil, .none)
    private var conditions: [NewTaskHomeNotice] = []
    private var usageCheckedAt = Date.distantPast
    private let today: HomeToday
    var isInTray = false {
        didSet {
            guard isInTray != oldValue, isShown else { return }
            if isInTray { today.show(nil) } else { follow() }
        }
    }
    var isUnseen = false {
        didSet {
            guard isUnseen != oldValue, isShown else { return }
            tick()
            if isUnseen { today.show(nil) } else { catchUp() }
        }
    }
    private var replyTaskID: SessionRecord.ID?
    private var answeredTaskID: SessionRecord.ID?
    private var shownTitle: [String]?
    private var shownControls: Controls?
    private var usable = (canStart: true, needsSignIn: false)

    private struct CommandPlace: Equatable {
        var folder: URL
        var runtime: URL
        var connection: ProviderConnection?
    }

    private struct Folders: Equatable {
        var all: [URL]
        var chosen: URL
    }

    private struct Destination: Equatable {
        var place: String
        var isChat: Bool
        var chosen: String?
        var projects: [String]
    }

    private struct Controls: Equatable {
        var harnesses: [HarnessKind]
        var harness: HarnessKind?
        var options: ComposerSessionOptions?
        var accounts: [String]
        var account: String?
        var needsSignIn: Bool
        var canStart: Bool
        var isCreating: Bool
        var failure: String?
        var notice: String?
        var limit: PlanLimit?
        var offersAccount: Bool
        var hasRuntime: Bool
        var send: ComposerSendKeys.Choice
        var folders: Folders?
        var worktree: Bool?
        var accountLine: String?
        var destination: Destination?
    }

    init(model: AppModel, splits: SplitStore, log: QAEventLog, signIn: HarnessSignIn, windowHandle: @escaping () -> UInt64) {
        self.model = model
        self.splits = splits
        self.log = log
        self.signIn = signIn
        signInRow = SignInRow(signIn: signIn)
        self.windowHandle = windowHandle
        attachments = ComposerAttachments(log: log)
        today = HomeToday(mailbox: model.mailbox, calendar: model.calendar)
        isDesign = NewDesign.shows(.home)
        heroTitle = NewTaskTitle(isDesign: isDesign)
        home = NewTaskHomePages.make(pullRequests: model.pullRequests, log: log)
        make()
    }

    private var draft: NewTaskDraft { model.composerDrafts.home }

    var chosenHarness: HarnessKind? {
        draft.harness.flatMap { harnesses.contains($0) ? $0 : nil }
    }

    private var visibleProjects: [Project] {
        model.projects.visibleGroups(sessions: model.store.sessions).compactMap(\.project)
    }

    private var runtimeURL: URL? {
        chosenHarness.flatMap { model.runtimeSelections.selectedURL(for: $0) }
    }

    private func make() {
        home.projects.children.insertAt(1, recent.view)
        home.onAction = { [weak self] action in self?.perform(action) }
        home.onRedraw = { [weak self] in self?.redrawLists() }
        home.onReturnToBox = { [weak self] in
            guard let self else { return false }
            self.focusShown()
            return (self.replyTaskID == nil ? self.card.field : self.reply?.field)?.focusState != .unfocused
        }
        KeyboardRest.prepare(view)
        view.children.append(home.view)
        WindowsTheme.followColors(self) { [weak self] in
            Task { @MainActor in
                guard let self, self.isShown else { return }
                self.redrawLists()
            }
        }

        hero.children.append(heroTitle.view)
        heroTitle.giveKeyboard = { [weak self] in self?.focus() }
        let composer = card.view
        composer.margin = Thickness(left: 0, top: isDesign ? 8 : 20, right: 0, bottom: 0)
        hero.children.append(composer)
        bottom.children.append(hero)
        bottom.sizeChanged.addHandler { [weak self] _, _ in self?.fitTitle() }
        view.sizeChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.reply?.setHeight(self.replyHeight)
        }

        let field = card.field
        let lists: ComposerKeys.Lists = { [weak self] key, otherwise in
            guard let self else { return false }
            self.textChanged()
            return self.commandList.take(key) || self.mentionList.take(key, otherwise: otherwise)
        }
        ComposerKeys.prepare(field, list: lists, send: { [weak self] in self?.startTask() }, tab: { [weak self] in
            guard let self, self.commandList.query == nil, !self.mentionList.isOpen else { return false }
            return self.home.enterLists()
        })
        home.followTab(from: field)
        field.gotFocus.addHandler { [weak self] _, _ in self?.showCommands() }
        field.lostFocus.addHandler { [weak self] _, _ in self?.showCommands() }
        card.suggestions.children.append(commandList.view)
        card.suggestions.children.append(mentionList.view)
        commandList.choose = { [weak self] command in
            guard let self else { return }
            self.log.write("command: \(QAEventLog.masked(command.name))")
            self.card.insert(command)
            self.textChanged()
            _ = try? self.card.field.focus(.programmatic)
        }
        attachments.hasDraft = { [weak self] in self.map { ComposerKeys.canSend($0.card.field.text) } ?? false }
        attachments.onLeave = { [weak self] in
            if let self { WindowKeyboard.give(to: self.card.field) }
        }
        attachments.commandSearch.source = { [weak self] in self?.commandSource }
        attachments.commandSearch.prepare = { [weak self] in self?.readListedCommands(isOpening: true) }
        attachments.commandSearch.choose = commandList.choose
        attachments.onStartCommand = { [weak self] in
            guard let self, !ComposerKeys.canSend(self.card.field.text) else { return }
            self.write("/")
        }
        mentionList.isCovered = { [weak self] in self?.commandList.query != nil }
        mentionList.source = { [weak self] in
            guard let self, self.optionsNow()?.input.showsMentionControl == true else { return nil }
            return ComposerMentionList.Source(draft: self.draft, roots: self.mentionRoots)
        }
        field.textChanged.addHandler { [weak self] _, _ in self?.textChanged() }
        typing.keep = { [weak self] in self?.keepTyped() }
        field.paste.addHandler { [weak self] _, args in self?.attachments.paste(args) }
        attachments.takeDrops(on: card)
        card.place(chips: attachments.chipRow)
        attachments.windowHandle = windowHandle
        attachments.target = { [weak self] in
            guard let self, let options = self.optionsNow() else { return nil }
            return (self.draft, options.input)
        }
        card.leading.spacing = NewTaskParts.chipSpacing
        card.extras.children.append(failure.view)
        guidance.onManageHarnesses = { [weak self] in self?.onManageHarnesses?() }
        card.extras.children.append(guidance.view)
        card.extras.sizeChanged.addHandler { [weak self] _, args in
            if let width = args?.newSize.width { self?.guidance.fit(width: Double(width)) }
        }
        signInRow.place(in: card.extras)
        signInRow.view.margin = Thickness(left: 0, top: 0, right: 0, bottom: 12)
        accountLine.view.margin = Thickness(left: 0, top: 0, right: 0, bottom: 6)
        accountLine.view.visibility = .collapsed
        card.extras.children.append(accountLine.view)

        starting.minWidth = 0
        starting.minHeight = 0
        starting.width = 14
        starting.height = 14
        starting.verticalAlignment = .center
        starting.visibility = .collapsed
        try? AutomationProperties.setName(starting, L10n.string("Starting task…"))
        try? ToolTipService.setToolTip(starting, L10n.string("Starting task…"))
        sendButton.click.addHandler { [weak self] _, _ in PressOnce.act { self?.startTask() } }

        chips.redraw = { [weak self] in self?.showControls() }
        chips.place = .newTask
        chips.host = { [weak self] in self?.card.view }
        chips.relabeled = { [weak self] in self?.card.fitFooter() }
        chips.namesModelKey = true
        chips.choose = { [weak self] id, value, _ in self?.apply(value, to: id) }
        chips.prepare = { [weak self] in await self?.readModels() }
        if choosesInPicker { chips.modelSource = modelPickerSource() }
    }

    func openModelMenu() {
        chips.openModelMenu()
    }

    func emphasize(_ emphasis: ComposerCard.Emphasis) { card.emphasis = emphasis }

    func focus() {
        try? view.updateLayout()
        _ = try? card.field.focus(.programmatic)
    }

    func focusShown() {
        if replyTaskID == nil { focus() } else { reply?.focus() }
    }

    func show() {
        isShown = true
        keepTyped()
        let descriptors = model.runtimeSelections.newTaskDescriptors
        harnesses = descriptors.map(\.id)
        let projects = visibleProjects
        draft.prepare(defaultProject: projects.first, availableHarnesses: harnesses)
        draft.dropUnavailableProject(visible: projects)
        if let harness = draft.harness, !harnesses.contains(harness) { harnesses.append(harness) }
        log.write("new task harnesses: \(descriptors.map(\.displayName).joined(separator: ", "))")
        if card.text != draft.text {
            textInDraft = draft.text
            card.put(draft.text)
        }
        shownRecent = nil
        shownRecentRows = nil
        shownTitle = nil
        shownControls = nil
        home.reset()
        folderGit = (nil, .none)
        repository = (nil, false)
        followText()
        follow()
        tick()
        readConditions()
        checkUsage(.ifStale)
        refreshSettings()
        guard descriptors.isEmpty, !lookedForRuntimes else { return }
        lookedForRuntimes = true
        Task { [weak self, model] in
            await model.runtimeSelections.findNewest()
            guard let self, self.isShown, !model.runtimeSelections.newTaskDescriptors.isEmpty else { return }
            self.show()
        }
    }

    func hide() {
        keepTyped()
        attachments.leaveCommands()
        if chips.leaveTask() { showControls() }
        followGeneration += 1
        textReads += 1
        missedChange = false
        isShown = false
        ticking?.cancel()
        ticking = nil
        home.hide()
        today.show(nil)
        if replyTaskID != nil { placeReply(nil) }
    }

    private func tick() {
        ticking?.cancel()
        ticking = isUnseen ? nil : Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                guard let self else { return }
                self.catchUp()
            }
        }
    }

    private func catchUp() {
        redrawLists()
        readConditions()
        if model.tokenUsage.isEnabled, Date().timeIntervalSince(usageCheckedAt) >= TokenUsagePace.span {
            checkUsage(.ifOlderThan(TokenUsagePace.span))
        }
    }

    private func checkUsage(_ policy: AccountCheckPolicy) {
        usageCheckedAt = Date()
        Task { [model] in await model.checkUsageAccounts(policy: policy) }
    }

    private func readConditions() {
        Task { [weak self] in
            let conditions = await MacConditionReader.notices()
            guard let self, self.isShown, conditions != self.conditions else { return }
            self.conditions = conditions
            self.redrawLists()
        }
    }

    private func readFolderGit(_ folder: URL?) {
        guard folder != folderGit.folder else { return }
        folderGit = (folder, .none)
        guard let folder else { return }
        Task { [weak self] in
            let state = await NewTaskFolderGitState.read(folder)
            guard let self, self.isShown, self.folderGit.folder == folder, self.folderGit.state != state else { return }
            self.folderGit.state = state
            self.redrawLists()
        }
    }

    private func redrawLists() {
        if isUnseen { missedChange = true } else { follow() }
    }

    private func followText() {
        textReads += 1
        let current = textReads
        let text = withObservationTracking { draft.text } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.textReads == current else { return }
                self.followText()
            }
        }
        if text != textInDraft {
            textInDraft = text
            if card.text != text { card.put(text, isSameDraft: true) }
        }
        showSendable()
    }

    private func follow() {
        missedChange = false
        pace.draw { drawFollowed() }
    }

    private func followSoon(_ generation: Int) {
        guard followGeneration == generation else { return }
        guard !isUnseen else { return missedChange = true }
        pace.drawSoon { [weak self] in
            guard let self, self.followGeneration == generation else { return }
            self.redrawLists()
        }
    }

    private func takeInstalledHarnesses() {
        let installed = model.runtimeSelections.newTaskDescriptors.map(\.id)
        let missing = [chosenHarness].compactMap(\.self).filter { !installed.contains($0) }
        guard installed + missing != harnesses else { return }
        harnesses = installed + missing
        log.write("new task harnesses now: \(harnesses.map(\.displayName).joined(separator: ", "))")
        guard chosenHarness == nil else { return }
        draft.harness = harnesses.first
        refreshSettings()
    }

    private func leaveUnavailableProject() {
        let folder = draft.workspaceURL
        draft.dropUnavailableProject(visible: visibleProjects)
        guard draft.workspaceURL != folder else { return }
        log.write("new task place: its project is gone")
        refreshSettings()
    }

    private func drawFollowed() {
        takeInstalledHarnesses()
        leaveUnavailableProject()
        followGeneration += 1
        let current = followGeneration
        let (recent, heading, controls, carried, (reading, sessions, day)) = withObservationTracking {
            _ = model.runtimeSelections.newTaskDescriptors
            return (recentShown(), titleShown(), controlsShown(), draft.attachments, homeShown())
        } onChange: { [weak self] in
            Task { @MainActor in self?.followSoon(current) }
        }
        home.show(reading)
        today.show(isInTray || isUnseen ? nil : day)
        readFolderGit(draft.startsChat ? nil : draft.workspaceURL)
        if let id = replyTaskID, !sessions.contains(where: { $0.id == id }) {
            Task { @MainActor [weak self] in self?.leaveGoneReply() }
        }
        let showsRecent = reading.showsRecentTasks
        if recent != shownRecent || showsRecent != shownRecentRows {
            shownRecent = recent
            shownRecentRows = showsRecent
            showRecent(showsRecent)
        }
        if heading != shownTitle {
            shownTitle = heading
            showTitle()
        }
        noteUsable(controls)
        chips.showInPicker(controls.options)
        if controls != shownControls { showControls() }
        attachments.redraw(carried)
        showSendable()
    }

    private func noteUsable(_ controls: Controls) {
        let needed = usable.needsSignIn
        usable = (controls.canStart, controls.needsSignIn)
        if needed, !controls.needsSignIn { draft.clearFailure() }
    }

    private func recentShown() -> [String] {
        model.recentSidebarSessions.prefix(6).map { session in
            [session.id.uuidString, session.title, session.status.displayName, model.projects.displayName(for: session)]
                .joined(separator: "\u{1F}")
        }
    }

    private func homeShown() -> (NewTaskHomeFrame.Reading, [SessionRecord], DateInterval?) {
        let model = model
        var activity = model.newTaskHomeActivity()
        activity.now = home.moment(activity.now)
        activity.notices = {
            NewTaskHomeListsProjection.usageNotices(
                choices: model.connections.menuBarUsageChoices(for: HarnessCatalog.builtIns.map(\.id)))
        }
        activity.usage = model.tokenUsage.isEnabled ? { model.tokenUsageOverview() } : nil
        activity.onOpenUsage = { [weak self] in self?.onOpenUsage?() }
        let folder = draft.startsChat ? nil : draft.workspaceURL
        let place = NewTaskHomeFrame.Place(
            folder: folder, git: folder == folderGit.folder ? folderGit.state : .none,
            projectID: draft.startsChat ? nil : selectedProjectID, startsChat: draft.startsChat,
            isInRepository: worktreeChoice != nil, startsInNewWorktree: worktreeChoice == true)
        let today = today.read(now: activity.now, accent: CalendarParts.color(nil), isDark: view.actualTheme == .dark)
        let reading = home.read(activity, hasProjects: !visibleProjects.isEmpty, place: place, replyTaskID: replyTaskID,
                                conditions: conditions, mail: today.mail, calendar: today.calendar)
        return (reading, activity.sessions, reading.showsDay ? today.day : nil)
    }

    private var selectedProject: Project? {
        let projects = visibleProjects
        return draft.projectID.flatMap { id in projects.first { $0.id == id } }
            ?? draft.workspaceURL.flatMap { folder in projects.first { $0.contains(root: folder) } }
    }

    private var selectedProjectID: UUID? { selectedProject?.id }

    private func titleShown() -> [String] {
        [draft.startsChat ? "chat" : "", draft.workspaceURL?.path ?? "", draft.projectID?.uuidString ?? "",
         draft.parentTask?.id.uuidString ?? "", draft.parentTask?.title ?? "",
         isInRepository(draft.startsChat ? nil : draft.workspaceURL) ? "repository" : ""]
            + visibleProjects.map { "\($0.id) \($0.name)" }
    }

    private func controlsShown() -> Controls {
        let harness = chosenHarness
        let connections = model.connections
        let choices = harness.map { connections.choices(for: [$0]) } ?? []
        let project = draft.startsChat ? nil : selectedProject
        let limit = draft.planLimit(in: connections)
        let other = harness.flatMap { harness in limit.flatMap { connections.alternative(to: $0, for: harness) } }
        return Controls(harnesses: harnesses, harness: harness, options: optionsNow(),
                        accounts: choices.map { "\($0.composerTitle) \($0.canSelect)" },
                        account: harness.flatMap { connections.selection[$0] },
                        needsSignIn: harness.map { harness in
                            runtimeURL != nil && !connections.startsNewTasksAutomatically(for: harness)
                                && signIn.needsSignIn(harness)
                        } ?? false,
                        canStart: harness.map { connections.canStartNewTask(on: $0) } ?? true,
                        isCreating: draft.isCreating, failure: draft.creationFailed ? draft.creationError ?? "" : nil,
                        notice: draft.notice, limit: limit, offersAccount: other != nil, hasRuntime: runtimeURL != nil,
                        send: ComposerSendKeys.shared.choice, folders: folders(of: project),
                        worktree: worktreeChoice(in: project), accountLine: automaticAccountLine,
                        destination: isDesign ? destinationShown() : nil)
    }

    private func destinationShown() -> Destination {
        let projects = visibleProjects
        return Destination(place: draft.placeName(in: projects), isChat: draft.startsChat,
                           chosen: draft.startsChat ? nil : draft.project(in: projects)?.id.uuidString,
                           projects: projects.map { "\($0.id) \($0.name)" })
    }

    private func isInRepository(_ folder: URL?) -> Bool {
        if let folder, !DiskLook.isQuick(folder) { return RememberedFolders.shared.isInRepository(folder) }
        if folder != repository.folder {
            repository = (folder, folder.map { GitWorktreeOriginResolver.isInRepository($0) } ?? false)
        }
        return repository.contains
    }

    private var worktreeChoice: Bool? { worktreeChoice(in: draft.startsChat ? nil : selectedProject) }

    private func worktreeChoice(in project: Project?) -> Bool? {
        guard let project, isInRepository(draft.workspaceURL) else { return nil }
        return draft.startsInNewWorktree(projectID: project.id)
    }

    private func folders(of project: Project?) -> Folders? {
        guard let project, project.hasMultipleRoots else { return nil }
        return Folders(all: project.roots, chosen: draft.workspaceURL ?? project.primaryRoot)
    }

    private func start(in folder: URL) {
        log.write("new task folder: chosen")
        draft.workspaceURL = folder
        refreshSettings()
    }

    private func startInNewWorktree(_ chosen: Bool) {
        guard let project = selectedProjectID else { return }
        log.write("new task worktree: \(chosen ? "new" : "local")")
        draft.setStartsInNewWorktree(chosen, projectID: project)
    }

    private func showRecent(_ isShown: Bool) {
        let sessions = isShown ? Array(model.recentSidebarSessions.prefix(6)) : nil
        recent.show(sessions, place: { [model] in model.projects.displayName(for: $0) }) { [weak self] in self?.onOpenTask?($0) }
    }

    private func perform(_ action: NewTaskHomeAction) {
        switch action {
        case let .openTask(id):
            if replyTaskID == id { showReply(nil, markingRead: false) }
            onOpenTask?(id)
        case let .reply(id):
            guard let reply, splits.activeSplit?.pane(hosting: id) == nil else { return perform(.openTask(id)) }
            if replyTaskID == id { reply.focus() } else { showReply(id) }
        case let .chooseProject(id):
            closeReply()
            guard let project = visibleProjects.first(where: { $0.id == id }) else { return }
            draft.choose(project)
            log.write("new task place: \(QAEventLog.masked(project.name))")
            refreshSettings()
            _ = try? card.field.focus(.programmatic)
        case .chooseChat:
            closeReply()
            draft.chooseChat()
            log.write("new task place: chat")
            refreshSettings()
            _ = try? card.field.focus(.programmatic)
        case let .draft(prompt):
            draft.insertPrompt(prompt)
            _ = try? card.field.focus(.programmatic)
        case let .openSchedule(id):
            onOpenSchedule?(id)
        case .useNewWorktree:
            startInNewWorktree(true)
            _ = try? card.field.focus(.programmatic)
        case let .openEvent(event):
            onOpenEvent?(event)
        }
    }

    private func attachReply() {
        guard let reply else { return }
        reply.view.visibility = .collapsed
        reply.onOpen = { [weak self] id in self?.perform(.openTask(id)) }
        reply.onClose = { [weak self] in self?.showReply(nil) }
        reply.onReplied = { [weak self] in self?.replied() }
        reply.onTab = { [weak self] id in self?.home.enterLists(at: id) ?? false }
        home.followTab(from: reply.field)
        bottom.children.append(reply.view)
    }

    private var replyHeight: Double {
        Double(NewTaskHomeLayout.replyHeight(CGFloat(view.actualHeight)))
    }

    private func showReply(_ id: SessionRecord.ID?, markingRead: Bool = true) {
        guard id != replyTaskID else { return }
        if markingRead, let old = replyTaskID, let session = model.store.sessions.first(where: { $0.id == old }),
           session.hasUnreadUpdate {
            let status = SidebarTaskIndicatorProjection.status(
                of: session, detail: model.taskAttentionDetails[old], isShellBusy: model.shellBusySessionIDs.contains(old))
            if status != .awaitingApproval, status != .needsInput { Task { await model.store.markRead(ids: [old]) } }
        }
        placeReply(id)
        if id == nil {
            takeKeyboard()
        } else if !WindowKeyboard.waits(for: view, isNew: true, { [weak self] in self?.focusShown() }) {
            reply?.focus()
        }
        redrawLists()
    }

    private func takeKeyboard() {
        if WindowKeyboard.mayMove(in: card.field) { _ = try? card.field.focus(.programmatic) }
    }

    private func leaveGoneReply() {
        guard let id = replyTaskID, !model.store.sessions.contains(where: { $0.id == id }) else { return }
        guard WindowKeyboard.standing != .holds else { return showReply(nil, markingRead: false) }
        if reply?.hasKeyboard == true { KeyboardRest.take(in: view) }
        placeReply(nil)
        redrawLists()
    }

    func openFind() -> Bool { replyTaskID != nil && reply?.openFind() == true }

    func findNext(backward: Bool) -> Bool { replyTaskID != nil && reply?.findNext(backward: backward) == true }

    func closeReply() {
        if replyTaskID != nil { showReply(nil) }
    }

    private func placeReply(_ id: SessionRecord.ID?) {
        replyTaskID = id
        guard let reply else { return }
        reply.setHeight(replyHeight)
        reply.show(id)
        reply.view.visibility = id == nil ? .collapsed : .visible
        hero.visibility = id == nil ? .visible : .collapsed
    }

    private func replied() {
        let answered = replyTaskID
        answeredTaskID = answered
        Task { @MainActor [weak self] in
            guard let self, let answered, self.answeredTaskID == answered else { return }
            self.answeredTaskID = nil
            guard self.replyTaskID == answered else { return }
            self.showReply(TaskAttentionProjection.nextSession(
                in: self.model.sidebarSessions, excluding: answered, details: self.model.taskAttentionDetails,
                shellBusy: self.model.shellBusySessionIDs))
        }
    }

    private func showTitle() {
        let kind = NewTaskHeroTitleKind(startsChat: draft.startsChat, workspaceURL: draft.workspaceURL,
                                        isInRepository: isInRepository(draft.startsChat ? nil : draft.workspaceURL),
                                        projectName: { [model] in model.projects.displayName(for: $0) })
        let chip: (title: String, glyph: String)? = draft.workspaceURL != nil ? nil
            : draft.startsChat ? (L10n.string("Chat (no project)"), "\u{E8BD}")
            : (L10n.string("Choose project"), ComposerParts.Glyph.folder)
        if !isDesign {
            heroTitle.show(kind, chip: chip, clear: { [weak self] in self?.startChat() }) { [weak self] in
                self?.destinationMenu() ?? MenuFlyout()
            }
        }
        heroTitle.showParent(draft.parentTask?.title) { [weak self] in self?.draft.parentTask = nil }
        fitTitle()
    }

    private func fitTitle() {
        heroTitle.fit(width: home.composerWidth)
    }

    private func startChat() {
        draft.chooseChat()
        log.write("new task place: chat")
        refreshSettings()
    }

    private func destinationMenu() -> MenuFlyout {
        let menu = DesignMenus.menu(of: .home)
        menu.items.append(ComposerParts.menuItem(L10n.string("Choose folder…")) { [weak self] in
            self?.chooseFolder()
        })
        let chat = ToggleMenuFlyoutItem()
        chat.text = L10n.string("Chat (no project)")
        chat.isChecked = draft.startsChat
        chat.click.addHandler { [weak self] _, _ in self?.startChat() }
        menu.items.append(chat)
        let projects = visibleProjects
        if !projects.isEmpty {
            menu.items.append(MenuFlyoutSeparator())
            let current = draft.startsChat ? nil : (draft.projectID.flatMap { id in projects.first { $0.id == id } }
                ?? draft.workspaceURL.flatMap { folder in projects.first { $0.contains(root: folder) } })?.id
            for project in projects {
                let item = RadioMenuFlyoutItem()
                item.text = project.name
                item.groupName = "project"
                item.isChecked = project.id == current
                item.click.addHandler { [weak self] _, _ in
                    guard let self else { return }
                    self.draft.choose(project)
                    self.log.write("new task place: \(QAEventLog.masked(project.name))")
                    self.refreshSettings()
                }
                menu.items.append(item)
            }
        }
        return menu
    }

    private func chooseFolder() {
        let draft = draft
        Task {
            guard let folder = await WindowsFolderPicker.chooseFolder(window: windowHandle(), title: L10n.string("Choose project"))
            else { return }
            draft.parentTask = nil
            draft.workspaceURL = folder
            draft.projectID = visibleProjects.first { $0.contains(root: folder) }?.id
            log.write("new task place: \(QAEventLog.masked(folder.lastPathComponent))")
            refreshSettings()
        }
    }

    private func optionsNow() -> ComposerSessionOptions? {
        chosenHarness.map { harness in
            ComposerSessionOptionsProjection.newTask(harness: harness, choice: draft.modelChoices[harness],
                                                     catalogs: model.modelCatalogs,
                                                     connection: model.connections.selected(for: harness),
                                                     workspaceURL: draft.workspaceURL)
        }
    }

    private func showControls() {
        guard !chips.holdsForMenu(optionsNow()) else { return }
        let controls = controlsShown()
        shownControls = controls
        let keepsFocus = accountPicker?.keepsFocus == true
        let held = card.heldControl
        let harness = chosenHarness
        card.field.placeholderText = NewTaskComposerText.placeholder(harnessName: harness?.displayName)
        let keys = ComposerSendKeys.shared.choice.keys
        ComposerKeys.tell(card.field, sending: "Press %@ to start the task", with: keys)
        ComposerParts.name(sendButton, L10n.string("Start task"), sending: keys)
        let options = optionsNow()
        card.leading.children.clear()
        attachments.show(policy: options?.input)
        card.leading.children.append(attachments.plusButton)
        if let destination = controls.destination {
            let control = NewTaskParts.destinationControl(destination.place, isChat: destination.isChat, menu: destinationMenu())
            chips.hold(for: control.flyout)
            card.leading.children.append(control)
        }
        if let folders = controls.folders {
            let folder = NewTaskParts.folderControl(folders.all, chosen: folders.chosen) { [weak self] in self?.start(in: $0) }
            chips.hold(for: folder.flyout)
            card.leading.children.append(folder)
        }
        if let choice = controls.worktree {
            let place = NewTaskParts.worktreeControl(startsInNew: choice) { [weak self] in self?.startInNewWorktree($0) }
            chips.hold(for: place.flyout)
            card.leading.children.append(place)
        }
        let choices = harness.map { choosesInPicker ? [] : [harnessControl(), accountControl($0)] } ?? [harnessControl()]
        for control in choices {
            chips.hold(for: control.flyout)
            card.leading.children.append(control)
        }
        if let options { for control in chips.leading(options) { card.leading.children.append(control) } }
        card.trailing.children.clear()
        if let options { for control in chips.trailing(options) { card.trailing.children.append(control) } }
        ConnectorSetupParts.show(starting, when: draft.isCreating)
        card.trailing.children.append(starting)
        card.trailing.children.append(sendButton)
        card.fitTaskControls(modelLabel: chips.modelLabel)
        card.giveKeyboard(to: held)
        if keepsFocus, card.field.focusState == .unfocused { accountPicker?.takeFocus() }

        if let harness, let limit = draft.planLimit(in: model.connections) {
            var switchAccount: (@MainActor () -> Void)?
            if model.connections.alternative(to: limit, for: harness) != nil {
                switchAccount = { [weak self] in
                    guard let self, let choice = self.model.connections.alternative(to: limit, for: harness) else { return }
                    self.model.connections.choose(choice)
                    self.accountChosen()
                }
            }
            card.showLimit(limit, switchAccount: switchAccount) { [weak self] in self?.startTask(allowing: limit) }
        } else {
            card.showLimit(nil)
        }
        showDraftNotice()
        guidance.show(harnesses.isEmpty ? .connection : harness != nil && runtimeURL == nil ? .runtime : nil)
        let startsAutomatically = harness.map { model.connections.startsNewTasksAutomatically(for: $0) } == true
        signInRow.show(startsAutomatically ? nil : harness)
        showAccountLine()
        showSendable()
    }

    private func showDraftNotice() {
        card.showNotice(draft.notice)
        guard draft.notice == nil, draft.creationFailed else { return failure.hide() }
        let harness = draft.harness, message = draft.creationError
        failure.show(message ?? L10n.string("The task could not start. Your draft is still here."),
                     report: .problem(surface: .home, harness: harness, failure: .init(kind: "taskStart"), message: message),
                     reportPublicly: { WindowsProblemReport.open(harness: harness, message: message) })
    }

    private var automaticAccountLine: String? {
        guard let harness = chosenHarness else { return nil }
        let options = draft.modelChoices[harness]?.providerOptions(for: harness)
        let assignment = startingAccount
            ?? model.newTaskAccountPreview(harness: harness, model: options.flatMap { AppModel.modelOption($0, harness: harness) })
        return assignment.map { $0.accountName + " · " + $0.reasonLine() }
    }

    private func showAccountLine() {
        let line = automaticAccountLine
        accountLine.view.visibility = line == nil ? .collapsed : .visible
        if let line { accountLine.show(line) }
    }

    private var choosesInPicker: Bool { ComposerLook.shown.isDesign && NewDesign.shows(.modelPicker) }

    private func modelPickerSource() -> DesignModelPickerSource {
        let model = model
        var source = DesignModelPickerSource(isNewTask: true)
        source.harnesses = { [weak self] in self?.harnesses ?? [] }
        source.usage = { kind in
            model.connections.choice(for: kind, connection: model.connections.selected(for: kind)).quotas
        }
        source.modelName = { kind, value in
            let catalogs = model.modelCatalogs
            if kind == .antigravityCLI { return catalogs.antigravity.first { $0.value == value }?.name }
            let connection = model.connections.selected(for: kind)
            return HarnessModelNames(harness: kind, claude: catalogs.claudeModels(for: connection),
                                     codex: catalogs.codexModels(for: connection)).modelName(value)
        }
        source.recents = { [weak self] in
            let harnesses = self?.harnesses ?? []
            return ModelPickerCombination.recent(from: model.store.sessions.filter { harnesses.contains($0.harness) }, harness: nil)
        }
        source.chooseHarness = { [weak self] in self?.choose($0) == true }
        source.applyRecent = { [weak self] recent, _ in self?.apply(recent) == true }
        source.manageHarnesses = { [weak self] in self?.onManageHarnesses?() }
        source.account = { [weak self] leave in self?.pickerAccount(leave) }
        return source
    }

    private func apply(_ recent: ModelPickerCombination) -> Bool {
        var chosen = draft.modelChoices[recent.harness] ?? NewTaskModelChoice(model: nil)
        chosen.model = recent.model
        chosen.effort = recent.effort
        draft.modelChoices[recent.harness] = chosen
        draft.notice = nil
        log.write("new task model: a recent one")
        guard draft.switchHarness(to: recent.harness) else { return false }
        refreshSettings()
        return true
    }

    private func pickerAccount(_ leave: @escaping @MainActor () -> Void) -> DesignModelPickerAccount? {
        guard let harness = chosenHarness else { return nil }
        let display = accountDisplay(harness)
        return DesignModelPickerAccount(key: harness.rawValue, title: display.title, name: display.accessibilityTitle,
                                        attach: { [weak self] button in
            self?.makeAccountPicker(for: harness, on: button, leave: leave)
        })
    }

    private func accountDisplay(_ harness: HarnessKind) -> ProviderConnectionDisplay {
        let connections = model.connections
        let selected = connections.choices(for: [harness]).first { $0.connection?.id == connections.selection[harness] }
        return ProviderConnectionDisplay(choice: selected, automatic: connections.startsNewTasksAutomatically(for: harness))
    }

    private func makeAccountPicker(for harness: HarnessKind, on button: Button,
                                   leave: (@MainActor () -> Void)? = nil) -> NewTaskAccountPicker {
        var source = NewTaskAccountPicker.Source.local(
            model, signIn: signIn, harness: harness, chosen: { [weak self] in self?.accountChosen() },
            manage: { [weak self] adding in
                leave?()
                self?.onManageAccounts?(harness, adding)
            })
        source.leave = leave
        if let leave {
            let perform = source.perform
            source.perform = { action, choice, root in
                if action == .signIn(.showDetails) { leave() }
                perform(action, choice, root)
            }
        }
        return NewTaskAccountPicker(button, source, log: log)
    }

    private func harnessControl() -> Button {
        let harness = chosenHarness
        return NewTaskParts.harnessControl(harness, name: harness?.displayName,
                                           choices: harnesses.map { (kind: $0, name: $0.displayName) },
                                           manage: { [weak self] in self?.onManageHarnesses?() },
                                           choose: { [weak self] in self?.choose($0) })
    }

    @discardableResult
    private func choose(_ harness: HarnessKind) -> Bool {
        log.write("new task harness: \(harness.displayName)")
        guard draft.switchHarness(to: harness) else { return false }
        refreshSettings()
        return true
    }

    private func accountControl(_ harness: HarnessKind) -> Button {
        let display = accountDisplay(harness)
        let control = ComposerParts.control(title: display.title, glyph: "\u{E77B}", chevron: true,
                                            name: L10n.string("Choose account"))
        try? ToolTipService.setToolTip(control, display.accessibilityTitle)
        accountPicker = makeAccountPicker(for: harness, on: control)
        return control
    }

    private func showSendable() {
        ComposerParts.enableSend(sendButton, usable.canStart && draft.canCreate(runtimeURL: runtimeURL), beside: card.field)
    }

    private func keepTyped() { keep(card.text) }

    private func keep(_ text: String) {
        guard textInDraft != nil, text != textInDraft else { return }
        textInDraft = text
        draft.text = text
    }

    private func textChanged() {
        let typed = card.text
        keep(typed)
        showCommands(typed)
        mentionList.update(typed)
        showSendable()
    }

    private func write(_ text: String) {
        card.field.text = text
        card.field.selectionStart = Int32(text.utf16.count)
        textChanged()
        _ = try? card.field.focus(.programmatic)
    }

    private var commandPlace: CommandPlace? {
        guard let harness = chosenHarness, optionsNow()?.commands != nil, let folder = draft.workspaceURL,
              let runtime = runtimeURL else { return nil }
        return CommandPlace(folder: folder, runtime: runtime, connection: model.connections.selected(for: harness))
    }

    private var commandSource: ComposerCommandList.Source? {
        guard let place = commandPlace else { return nil }
        guard let readCommands, readCommands.place == place else { return ComposerCommandList.Source(commands: []) }
        return readCommands.source
    }

    private func showCommands(_ typed: String? = nil) {
        let wasOpen = commandList.query != nil
        commandList.show(typed ?? card.text, source: commandSource, isFocused: card.field.focusState != .unfocused)
        attachments.commandSearch.refresh()
        if commandList.query != nil { readListedCommands(isOpening: !wasOpen) }
    }

    private func readListedCommands(isOpening: Bool) {
        guard let place = commandPlace,
              readCommands?.place != place || (isOpening && readCommands?.source.error != nil) else { return }
        log.write("commands: read")
        finishReading(ComposerCommandList.Source(commands: [], isLoading: true), at: place)
        Task {
            do {
                let commands = try await model.readHomeComposerCommands(
                    workspaceURL: place.folder, runtimeURL: place.runtime, connection: place.connection)
                finishReading(ComposerCommandList.Source(commands: commands), at: place)
            } catch {
                finishReading(ComposerCommandList.Source(commands: [], error: error.localizedDescription), at: place)
            }
        }
    }

    private func finishReading(_ source: ComposerCommandList.Source, at place: CommandPlace) {
        guard source.isLoading || readCommands?.place == place else { return }
        readCommands = (place, source)
        commandList.show(card.text, source: commandSource, isFocused: card.field.focusState != .unfocused)
        attachments.commandSearch.refresh()
    }

    private var mentionRoots: [URL] {
        guard let folder = draft.workspaceURL else { return [] }
        let project = visibleProjects.first { $0.contains(root: folder) }
        return [folder] + (project?.roots.filter { !Project.isSamePath($0, folder) } ?? [])
    }

    private func refreshSettings() {
        settingsGeneration += 1
        let generation = settingsGeneration
        guard let harness = chosenHarness else { return }
        let connection = model.connections.selected(for: harness)
        let folder = draft.workspaceURL
        Task {
            await model.modelCatalogs.refreshDefaults(for: harness, connection: connection, workspaceURL: folder)
            guard generation == settingsGeneration else { return }
            leaveUnofferedModel()
            showControls()
        }
    }

    private func accountChosen() {
        draft.notice = nil
        refreshSettings()
        guard let harness = chosenHarness, draft.modelChoices[harness]?.model != nil else { return }
        Task {
            await readModels()
            if leaveUnofferedModel() { showControls() }
        }
    }

    @discardableResult
    private func leaveUnofferedModel() -> Bool {
        guard let harness = chosenHarness, !model.connections.startsNewTasksAutomatically(for: harness),
              draft.leaveUnofferedModel(of: harness, on: model.connections.selected(for: harness),
                                        catalogs: model.modelCatalogs) else { return false }
        log.write("new task model: the account doesn't offer it, back to the default")
        return true
    }

    private func apply(_ value: String, to settingID: String) {
        guard let harness = chosenHarness else { return }
        switch AppModelRemoteBridge.choosing([settingID: value], harness: harness, from: draft.modelChoices[harness],
                                             model: model, connection: model.connections.selected(for: harness),
                                             folder: draft.workspaceURL, allowsConfirmed: true) {
        case let .success(chosen):
            draft.modelChoices[harness] = chosen
            draft.notice = nil
            log.write("new task \(settingID): \(value)")
        case let .failure(error):
            card.showNotice(error.message)
        }
    }

    private func readModels() async {
        guard let harness = chosenHarness, let runtime = runtimeURL else { return }
        await model.refreshModelsIfStale(harness: harness, runtimeURL: runtime,
                                      connection: model.connections.selected(for: harness),
                                      workspaceURL: draft.workspaceURL)
    }

    private func startTask(allowing approval: PlanLimit? = nil, saying pressed: String? = nil) {
        let text = card.settle(draft.text, after: textInDraft)
        textInDraft = text
        if draft.text != text { draft.text = text }
        if let arriving = draft.attaching.current {
            Task { if await arriving.settled() { startTask(allowing: approval, saying: pressed ?? text) } }
            return
        }
        guard let harness = chosenHarness, !draft.refusesAttachments(options: optionsNow()) else { return }
        guard let runtime = runtimeURL else {
            card.showNotice(L10n.format("%@ is not available in Yardlet.", harness.displayName))
            return
        }
        guard model.connections.canStartNewTask(on: harness) else { return log.write("new task: the account can't be used") }
        guard !leaveUnofferedModel() else { return showControls() }
        guard let begun = draft.beginSubmission(runtimeURL: runtime,
                                                connection: model.connections.selected(for: harness),
                                                startsInNewWorktree: worktreeChoice == true, saying: pressed) else { return }
        log.write("new task: \(harness.displayName)"
            + (begun.workspaceURL.map { " in \(QAEventLog.masked($0.lastPathComponent))" } ?? "")
            + (begun.startsInNewWorktree ? ", in a new worktree" : ""))
        let previousError = model.bootstrapError
        let wantsWorktree = begun.startsChat ? false : selectedProjectID.map { draft.startsInNewWorktree(projectID: $0) } == true
        showControls()
        let endAsk = WindowKeyboard.ask()
        Task {
            defer { endAsk() }
            var submission = begun
            if wantsWorktree, let folder = begun.workspaceURL, !DiskLook.isQuick(folder) {
                await RememberedFolders.shared.refresh(folder)
                submission.startsInNewWorktree = isInRepository(folder)
            }
            submission.approvedLimit = approval
            submission.takesDraftWorkspace = takesWorkspace()
            submission.windowID = splits.id
            submission.isStillShown = { [weak self] in self?.isShown == true }
            let chosenModel = AppModel.modelOption(submission.providerOptions, harness: harness)
            if let account = await model.newTaskAccount(harness: harness, model: chosenModel) {
                submission.connection = account.connection
                submission.accountAssignment = account.assignment
                startingAccount = account.assignment
                showAccountLine()
            } else if let refusal = model.newTaskRefusal(harness: harness, model: chosenModel) {
                log.write("new task refused: \(QAEventLog.masked(refusal))")
                draft.complete(submission, succeeded: false, error: refusal)
                return showControls()
            }
            do {
                let created = try await model.createTask(submission)
                let unstartedError = created == nil ? model.errorBySessionID[submission.taskID] : nil
                let failure = created == nil
                    ? unstartedError ?? (model.bootstrapError != previousError ? model.bootstrapError : nil)
                        ?? L10n.string("The task could not start.")
                    : nil
                draft.complete(submission, succeeded: created != nil || unstartedError != nil, error: failure)
                if created != nil {
                    log.write("new task started")
                    onStarted?(submission.taskID)
                } else {
                    log.write("new task failed: \(QAEventLog.masked(failure ?? ""))")
                    if unstartedError != nil { onStarted?(submission.taskID) }
                }
            } catch let limit as PlanLimit {
                draft.hold(submission, at: limit)
            } catch {
                draft.fail(submission, with: error)
            }
            startingAccount = nil
            showControls()
        }
    }
}
