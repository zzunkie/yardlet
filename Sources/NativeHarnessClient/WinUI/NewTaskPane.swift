import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class NewTaskPane {
    let view = Grid()
    var onStarted: (() -> Void)?
    var onOpenTask: ((SessionRecord.ID) -> Void)?
    var onOpenSchedule: ((UUID) -> Void)?
    var onOpenEvent: ((CalendarEvent) -> Void)?
    var onImportConversation: (() -> Void)?
    var onImportFromOtherApps: (() -> Void)?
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
    private let attachments: ComposerAttachments
    private let recent = StackPanel()
    private let home: NewTaskHomeFrame
    private var bottom: StackPanel { home.bottom }
    private let hero = StackPanel()
    private let heroTitle = NewTaskTitle()
    private let sendButton = ComposerParts.sendButton(name: L10n.string("Start task"))
    private let starting = ProgressRing()
    private let guidance = NewTaskGuidance()
    private let accountLine = ComposerParts.label("", size: 12)
    private var startingAccount: AccountAssignment?
    private let signInRow: SignInRow
    private var harnesses: [HarnessKind] = []
    private var lookedForRuntimes = false
    private var textInDraft: String?
    private var settingsGeneration = 0
    private var followGeneration = 0
    private var repository: (folder: URL?, contains: Bool) = (nil, false)
    private var shownRecent: [String]?
    private var shownRecentRows: Bool?
    private var ticking: Task<Void, Never>?
    private var folderGit: (folder: URL?, state: NewTaskFolderGitState) = (nil, .none)
    private var conditions: [NewTaskHomeNotice] = []
    private var usageCheckedAt = Date.distantPast
    private let calendarViewer = UUID()
    private var readDay: DateInterval?
    var isInTray = false {
        didSet {
            guard isInTray != oldValue, ticking != nil else { return }
            if isInTray { readToday(nil) } else { follow() }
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
        var hasRuntime: Bool
        var send: ComposerSendKeys.Choice
        var worktree: Bool?
        var accountLine: String?
    }

    init(model: AppModel, splits: SplitStore, log: QAEventLog, signIn: HarnessSignIn, windowHandle: @escaping () -> UInt64) {
        self.model = model
        self.splits = splits
        self.log = log
        self.signIn = signIn
        signInRow = SignInRow(signIn: signIn)
        self.windowHandle = windowHandle
        attachments = ComposerAttachments(log: log)
        home = NewTaskHomeFrame(pullRequests: model.pullRequests, log: log)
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
        recent.spacing = 2
        home.projects.children.insertAt(1, recent)
        home.onAction = { [weak self] action in self?.perform(action) }
        home.onRedraw = { [weak self] in self?.redrawLists() }
        view.children.append(home.view)
        view.actualThemeChanged.addHandler { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.ticking != nil else { return }
                self.redrawLists()
            }
        }

        hero.children.append(heroTitle.view)
        let composer = card.view
        composer.margin = Thickness(left: 0, top: 20, right: 0, bottom: 0)
        hero.children.append(composer)
        bottom.children.append(hero)
        bottom.sizeChanged.addHandler { [weak self] _, _ in self?.fitTitle() }
        view.sizeChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.reply?.setHeight(self.replyHeight)
        }

        let field = card.field
        let lists: @MainActor (ComposerListKey) -> Bool = { [weak self] key in
            guard let self else { return false }
            self.textChanged()
            return self.commandList.take(key) || self.mentionList.take(key)
        }
        ComposerKeys.prepare(field, list: lists, send: { [weak self] in self?.startTask() })
        field.gotFocus.addHandler { [weak self] _, _ in self?.showCommands() }
        field.lostFocus.addHandler { [weak self] _, _ in self?.showCommands() }
        card.suggestions.children.append(commandList.view)
        card.suggestions.children.append(mentionList.view)
        commandList.choose = { [weak self] command in
            guard let self else { return }
            self.log.write("command: \(command.name)")
            self.write(ComposerCommands.inserting(command, in: self.card.field.text))
        }
        attachments.canStartCommand = { [weak self] in
            guard let self, self.commandSource != nil else { return nil }
            return !ComposerKeys.canSend(self.card.field.text)
        }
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
        field.paste.addHandler { [weak self] _, args in self?.attachments.paste(args) }
        attachments.takeDrops(on: card)
        card.attachments.child = attachments.chipRow
        attachments.windowHandle = windowHandle
        attachments.target = { [weak self] in
            guard let self, let options = self.optionsNow() else { return nil }
            return (self.draft, options.input)
        }
        guidance.onManageHarnesses = { [weak self] in self?.onManageHarnesses?() }
        card.extras.children.append(guidance.view)
        card.extras.sizeChanged.addHandler { [weak self] _, args in
            if let width = args?.newSize.width { self?.guidance.fit(width: Double(width)) }
        }
        signInRow.place(in: card.extras)
        signInRow.view.margin = Thickness(left: 0, top: 0, right: 0, bottom: 12)
        accountLine.margin = Thickness(left: 0, top: 0, right: 0, bottom: 6)
        accountLine.visibility = .collapsed
        card.extras.children.append(accountLine)

        starting.isActive = true
        starting.minWidth = 0
        starting.minHeight = 0
        starting.width = 14
        starting.height = 14
        starting.verticalAlignment = .center
        starting.visibility = .collapsed
        try? ToolTipService.setToolTip(sendButton, L10n.string("Start task"))
        sendButton.click.addHandler { [weak self] _, _ in self?.startTask() }

        chips.redraw = { [weak self] in self?.showControls() }
        chips.host = { [weak self] in self?.card.view }
        chips.choose = { [weak self] id, value, _ in self?.apply(value, to: id) }
        chips.prepare = { [weak self] in await self?.readModels() }
    }

    func openModelMenu() {
        chips.openModelMenu()
    }

    func focus() {
        _ = try? card.field.focus(.programmatic)
    }

    func show() {
        let descriptors = model.runtimeSelections.newTaskDescriptors
        harnesses = descriptors.map(\.id)
        let projects = visibleProjects
        draft.prepare(defaultProject: projects.first, availableHarnesses: harnesses)
        draft.dropUnavailableProject(visible: projects)
        if let harness = draft.harness, !harnesses.contains(harness) { draft.harness = harnesses.first }
        log.write("new task harnesses: \(descriptors.map(\.displayName).joined(separator: ", "))")
        if card.field.text != draft.text {
            textInDraft = draft.text
            card.field.text = draft.text
        }
        shownRecent = nil
        shownRecentRows = nil
        shownTitle = nil
        shownControls = nil
        home.reset()
        folderGit = (nil, .none)
        follow()
        tick()
        readConditions()
        checkUsage(.ifStale)
        refreshSettings()
        guard descriptors.isEmpty, !lookedForRuntimes else { return }
        lookedForRuntimes = true
        Task {
            await model.runtimeSelections.findNewest()
            if !model.runtimeSelections.newTaskDescriptors.isEmpty { show() }
        }
    }

    func hide() {
        followGeneration += 1
        ticking?.cancel()
        ticking = nil
        home.hide()
        readToday(nil)
        if replyTaskID != nil { placeReply(nil) }
    }

    private func readToday(_ day: DateInterval?) {
        guard day != readDay else { return }
        readDay = day
        if let day { model.calendar.show(day, for: calendarViewer) } else { model.calendar.stopShowing(for: calendarViewer) }
    }

    private func tick() {
        ticking?.cancel()
        ticking = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                guard let self else { return }
                self.redrawLists()
                self.readConditions()
                if self.model.tokenUsage.isEnabled, Date().timeIntervalSince(self.usageCheckedAt) >= TokenUsagePace.span {
                    self.checkUsage(.ifOlderThan(TokenUsagePace.span))
                }
            }
        }
    }

    private func checkUsage(_ policy: AccountCheckPolicy) {
        usageCheckedAt = Date()
        Task { [model] in await model.checkUsageAccounts(policy: policy) }
    }

    private func readConditions() {
        Task { [weak self] in
            let conditions = await MacConditionReader.notices()
            guard let self, self.ticking != nil, conditions != self.conditions else { return }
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
            guard let self, self.ticking != nil, self.folderGit.folder == folder, self.folderGit.state != state else { return }
            self.folderGit.state = state
            self.redrawLists()
        }
    }

    private func redrawLists() {
        follow()
    }

    private func follow() {
        followGeneration += 1
        let current = followGeneration
        let (recent, heading, controls, text, carried, (reading, sessions, day)) = withObservationTracking {
            (recentShown(), titleShown(), controlsShown(), draft.text, draft.attachments, homeShown())
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.followGeneration == current else { return }
                self.follow()
            }
        }
        if text != textInDraft {
            textInDraft = text
            if card.field.text != text { card.field.text = text }
        }
        home.show(reading)
        readToday(isInTray ? nil : day)
        readFolderGit(draft.startsChat ? nil : draft.workspaceURL)
        if let id = replyTaskID, !sessions.contains(where: { $0.id == id }) {
            Task { @MainActor [weak self] in self?.showReply(nil, markingRead: false) }
        }
        let showsRecent = reading.showsRecentTasks
        if recent != shownRecent || showsRecent != shownRecentRows {
            shownRecent = recent
            shownRecentRows = showsRecent
            showRecent(withRows: showsRecent)
        }
        if heading != shownTitle {
            shownTitle = heading
            showTitle()
        }
        noteUsable(controls)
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
        model.store.listedSessions.prefix(6).map { session in
            [session.id.uuidString, session.title, session.status.displayName, model.projects.displayName(for: session)]
                .joined(separator: "\u{1F}")
        }
    }

    private func homeShown() -> (NewTaskHomeFrame.Reading, [SessionRecord], DateInterval?) {
        let model = model
        var activity = model.newTaskHomeActivity()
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
        let mail = model.mailbox.isEnabled ? DeskProjection.unreadMail(model.mailbox.threads) : []
        let day = model.calendar.isEnabled ? DeskProjection.today(of: activity.now) : nil
        let calendar = day.map { day in
            DeskCalendar(events: model.calendar.events(in: day), colors: CalendarParts.colors(of: model.calendar),
                         accent: CalendarParts.color(nil), isDark: view.actualTheme == .dark)
        }
        let reading = home.read(activity, hasProjects: !visibleProjects.isEmpty, place: place, replyTaskID: replyTaskID,
                                conditions: conditions, mail: mail, calendar: calendar)
        return (reading, activity.sessions, reading.desk == nil ? nil : day)
    }

    private var selectedProjectID: UUID? {
        let projects = visibleProjects
        return (draft.projectID.flatMap { id in projects.first { $0.id == id } }
            ?? draft.workspaceURL.flatMap { folder in projects.first { $0.contains(root: folder) } })?.id
    }

    private func titleShown() -> [String] {
        [draft.startsChat ? "chat" : "", draft.workspaceURL?.path ?? "", draft.projectID?.uuidString ?? "",
         draft.parentTask?.id.uuidString ?? "", draft.parentTask?.title ?? ""]
            + visibleProjects.map { "\($0.id) \($0.name)" }
    }

    private func controlsShown() -> Controls {
        let harness = chosenHarness
        let connections = model.connections
        let choices = harness.map { connections.choices(for: [$0]) } ?? []
        return Controls(harnesses: harnesses, harness: harness, options: optionsNow(),
                        accounts: choices.map { "\($0.title) \($0.canSelect)" },
                        account: harness.flatMap { connections.selection[$0] },
                        needsSignIn: harness.map { harness in
                            runtimeURL != nil && !connections.startsNewTasksAutomatically(for: harness)
                                && signIn.needsSignIn(harness)
                        } ?? false,
                        canStart: harness.map { connections.canStartNewTask(on: $0) } ?? true,
                        isCreating: draft.isCreating, failure: draft.creationFailed ? draft.creationError ?? "" : nil,
                        notice: draft.notice, limit: draft.planLimit(in: connections), hasRuntime: runtimeURL != nil,
                        send: ComposerSendKeys.shared.choice, worktree: worktreeChoice, accountLine: automaticAccountLine)
    }

    private func isInRepository(_ folder: URL?) -> Bool {
        if folder != repository.folder {
            repository = (folder, folder.map { GitWorktreeOriginResolver.isInRepository($0) } ?? false)
        }
        return repository.contains
    }

    private var worktreeChoice: Bool? {
        guard !draft.startsChat, let project = selectedProjectID, isInRepository(draft.workspaceURL) else { return nil }
        return draft.startsInNewWorktree(projectID: project)
    }

    private func startInNewWorktree(_ chosen: Bool) {
        guard let project = selectedProjectID else { return }
        log.write("new task worktree: \(chosen ? "new" : "local")")
        draft.setStartsInNewWorktree(chosen, projectID: project)
    }

    private func showRecent(withRows: Bool) {
        recent.children.clear()
        let header = Grid()
        let wide = ColumnDefinition()
        wide.width = GridLength(value: 1, gridUnitType: .star)
        header.columnDefinitions.append(wide)
        let links = ColumnDefinition()
        links.width = GridLength(value: 0, gridUnitType: .auto)
        header.columnDefinitions.append(links)
        header.margin = Thickness(left: 10, top: 0, right: 0, bottom: 6)
        if withRows { header.children.append(ComposerParts.label(L10n.string("Recent tasks"), size: 12, weight: 600)) }
        let link = ComposerParts.control(title: L10n.string("Import conversation…"), name: L10n.string("Import conversation"))
        try? ToolTipService.setToolTip(link, L10n.string("Continue a conversation started in another app or CLI."))
        link.click.addHandler { [weak self] _, _ in self?.onImportConversation?() }
        let apps = ComposerParts.control(title: L10n.string("Import Conversations from Other Apps…"),
                                         name: L10n.string("Import Conversations from Other Apps"))
        try? ToolTipService.setToolTip(apps, L10n.string("Bring in the conversations open in the Claude and Codex apps."))
        apps.click.addHandler { [weak self] _, _ in self?.onImportFromOtherApps?() }
        let imports = ConversationStyle.row([link, apps], spacing: 2)
        try? Grid.setColumn(imports, 1)
        header.children.append(imports)
        recent.children.append(header)
        guard withRows else { return }
        for session in model.store.listedSessions.prefix(6) {
            let id = session.id
            recent.children.append(NewTaskParts.recentRow(session, place: model.projects.displayName(for: session)) {
                [weak self] in self?.onOpenTask?(id)
            })
        }
    }

    private func perform(_ action: NewTaskHomeAction) {
        switch action {
        case let .openTask(id):
            if replyTaskID == id { showReply(nil, markingRead: false) }
            onOpenTask?(id)
        case let .reply(id):
            guard let reply else { return perform(.openTask(id)) }
            if replyTaskID == id { reply.focus() } else { showReply(id) }
        case let .chooseProject(id):
            if replyTaskID != nil { showReply(nil) }
            guard let project = visibleProjects.first(where: { $0.id == id }) else { return }
            draft.choose(project)
            log.write("new task place: \(project.name)")
            refreshSettings()
            _ = try? card.field.focus(.programmatic)
        case .chooseChat:
            if replyTaskID != nil { showReply(nil) }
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
        if id == nil { _ = try? card.field.focus(.programmatic) } else { reply?.focus() }
        redrawLists()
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
        heroTitle.show(kind, chip: chip, clear: { [weak self] in self?.startChat() }) { [weak self] in
            self?.destinationMenu() ?? MenuFlyout()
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
        let menu = MenuFlyout()
        menu.items.append(ComposerParts.menuItem(L10n.string("Choose folder…")) { [weak self] in
            Task { @MainActor in self?.chooseFolder() }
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
                    self.log.write("new task place: \(project.name)")
                    self.refreshSettings()
                }
                menu.items.append(item)
            }
        }
        return menu
    }

    private func chooseFolder() {
        guard let folder = WindowsFolderPicker.chooseFolder(window: windowHandle(), title: L10n.string("Choose project"))
        else { return }
        draft.parentTask = nil
        draft.workspaceURL = folder
        draft.projectID = visibleProjects.first { $0.contains(root: folder) }?.id
        log.write("new task place: \(folder.lastPathComponent)")
        refreshSettings()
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
        guard !chips.holdsForMenu() else { return }
        shownControls = controlsShown()
        let harness = chosenHarness
        card.field.placeholderText = NewTaskComposerText.placeholder(harnessName: harness?.displayName)
        ComposerKeys.tell(card.field, sending: "Press %@ to start the task", with: ComposerSendKeys.shared.choice.keys)
        let options = optionsNow()
        card.leading.children.clear()
        attachments.show(policy: options?.input)
        card.leading.children.append(attachments.plusButton)
        for control in [harnessControl(), harness.map(accountControl)].compactMap({ $0 }) {
            chips.hold(for: control.flyout)
            card.leading.children.append(control)
        }
        if let choice = worktreeChoice {
            card.leading.children.append(NewTaskParts.worktreeControl(startsInNew: choice) { [weak self] in
                self?.startInNewWorktree($0)
            })
        }
        if let options { for control in chips.leading(options) { card.leading.children.append(control) } }
        card.trailing.children.clear()
        if let options { for control in chips.trailing(options) { card.trailing.children.append(control) } }
        starting.visibility = draft.isCreating ? .visible : .collapsed
        card.trailing.children.append(starting)
        card.trailing.children.append(sendButton)
        card.fitTaskControls(modelLabel: chips.modelLabel)

        if let harness, let limit = draft.planLimit(in: model.connections) {
            var switchAccount: (@MainActor () -> Void)?
            if let choice = model.connections.alternative(to: limit, for: harness) {
                switchAccount = { [weak self] in self?.model.connections.choose(choice) }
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
        guard draft.notice == nil, draft.creationFailed else { return card.showNotice(draft.notice) }
        let harness = draft.harness, message = draft.creationError
        card.showNotice(message ?? L10n.string("The task could not start. Your draft is still here."),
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
        accountLine.visibility = line == nil ? .collapsed : .visible
        guard let line, line != accountLine.text else { return }
        accountLine.text = line
        try? ToolTipService.setToolTip(accountLine, line)
    }

    private func harnessControl() -> Button {
        let harness = chosenHarness
        return NewTaskParts.harnessControl(harness, name: harness?.displayName,
                                           choices: harnesses.map { (kind: $0, name: $0.displayName) }) { [weak self] in
            self?.choose($0)
        }
    }

    private func choose(_ harness: HarnessKind) {
        log.write("new task harness: \(harness.displayName)")
        guard harness != draft.harness else { return }
        draft.harness = harness
        refreshSettings()
    }

    private func accountControl(_ harness: HarnessKind) -> Button {
        let connections = model.connections
        let choices = connections.choices(for: [harness])
        let selected = choices.first { $0.connection?.id == connections.selection[harness] }
        let startsAutomatically = connections.startsNewTasksAutomatically(for: harness)
        let display = ProviderConnectionDisplay(choice: selected, automatic: startsAutomatically)
        let control = ComposerParts.control(title: display.title, glyph: "\u{E77B}", chevron: true,
                                            name: L10n.string("Choose account"))
        try? ToolTipService.setToolTip(control, display.accessibilityTitle)
        let menu = MenuFlyout()
        menu.placement = .top
        if connections.offersAutomaticNewTaskAccount(for: harness) {
            menu.items.append(automaticItem(harness, isChecked: startsAutomatically))
            menu.items.append(MenuFlyoutSeparator())
        }
        for choice in choices {
            let item = RadioMenuFlyoutItem()
            item.text = choice.title
            item.groupName = "account"
            item.isChecked = !startsAutomatically && choice.connection?.id == selected?.connection?.id
            item.isEnabled = choice.canSelect
            item.click.addHandler { [weak self] _, _ in
                guard let self else { return }
                self.model.connections.choose(choice)
                self.log.write("new task account: \(choice.title)")
                self.refreshSettings()
            }
            menu.items.append(item)
        }
        if !choices.isEmpty { menu.items.append(MenuFlyoutSeparator()) }
        if signIn.needsSignIn(harness) {
            menu.items.append(ComposerParts.menuItem(L10n.string("Sign in")) { [weak self] in self?.signIn.start(harness) })
        }
        if HarnessConnectionCapabilities.capabilities(for: harness).supportsSeparateHome {
            menu.items.append(ComposerParts.menuItem(L10n.string("Add another account")) { [weak self] in
                self?.onManageAccounts?(harness, true)
            })
        }
        menu.items.append(ComposerParts.menuItem(L10n.string("Manage accounts")) { [weak self] in
            self?.onManageAccounts?(harness, false)
        })
        control.flyout = menu
        return control
    }

    private func automaticItem(_ harness: HarnessKind, isChecked: Bool) -> RadioMenuFlyoutItem {
        let item = RadioMenuFlyoutItem()
        item.text = L10n.string("Automatic")
        item.groupName = "account"
        item.isChecked = isChecked
        try? ToolTipService.setToolTip(item, L10n.string("Each new task starts on the account with the most room left in its limits"))
        item.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.model.connections.chooseAutomaticNewTaskAccount(for: harness)
            self.log.write("new task account: automatic")
            self.refreshSettings()
        }
        return item
    }

    private func showSendable() {
        ComposerParts.enableSend(sendButton, usable.canStart && draft.canCreate(runtimeURL: runtimeURL))
    }

    private func textChanged() {
        let text = card.field.text
        if text != textInDraft {
            textInDraft = text
            draft.text = text
        }
        showCommands()
        mentionList.update()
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

    private func showCommands() {
        let wasOpen = commandList.query != nil
        commandList.show(card.field.text, source: commandSource, isFocused: card.field.focusState != .unfocused)
        guard commandList.query != nil, let place = commandPlace,
              readCommands?.place != place || (!wasOpen && readCommands?.source.error != nil) else { return }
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
        commandList.show(card.field.text, source: commandSource, isFocused: card.field.focusState != .unfocused)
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
            if generation == settingsGeneration { showControls() }
        }
    }

    private func apply(_ value: String, to settingID: String) {
        guard let harness = chosenHarness else { return }
        switch AppModelRemoteBridge.choosing([settingID: value], harness: harness, from: draft.modelChoices[harness],
                                             model: model, connection: model.connections.selected(for: harness),
                                             folder: draft.workspaceURL, allowsConfirmed: true) {
        case let .success(chosen):
            draft.modelChoices[harness] = chosen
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

    private func startTask(allowing approval: PlanLimit? = nil) {
        draft.text = card.field.text
        guard let harness = chosenHarness, !draft.refusesAttachments(options: optionsNow()) else { return }
        guard let runtime = runtimeURL else {
            card.showNotice(L10n.format("%@ is not available in Yardlet.", harness.displayName))
            return
        }
        guard model.connections.canStartNewTask(on: harness) else { return log.write("new task: the account can't be used") }
        guard let begun = draft.beginSubmission(runtimeURL: runtime,
                                                connection: model.connections.selected(for: harness),
                                                startsInNewWorktree: worktreeChoice == true) else { return }
        log.write("new task: \(harness.displayName)\(begun.workspaceURL.map { " in \($0.lastPathComponent)" } ?? "")"
            + (begun.startsInNewWorktree ? ", in a new worktree" : ""))
        let previousError = model.bootstrapError
        let existingTasks = Set(model.store.sessions.map(\.id))
        showControls()
        Task {
            var submission = begun
            submission.approvedLimit = approval
            submission.takesDraftWorkspace = takesWorkspace()
            submission.windowID = splits.id
            if let account = await model.newTaskAccount(harness: harness,
                model: AppModel.modelOption(submission.providerOptions, harness: harness)) {
                submission.connection = account.connection
                submission.accountAssignment = account.assignment
                startingAccount = account.assignment
                showAccountLine()
            }
            do {
                let created = try await model.createTask(submission)
                let unstartedError = created == nil ? splits.focusedSessionID.flatMap { id in
                    existingTasks.contains(id) ? nil : model.errorBySessionID[id]
                } : nil
                let failure = created == nil
                    ? unstartedError ?? (model.bootstrapError != previousError ? model.bootstrapError : nil)
                        ?? L10n.string("The task could not start.")
                    : nil
                draft.complete(submission, succeeded: created != nil, error: failure)
                if created != nil {
                    log.write("new task started")
                    onStarted?()
                } else {
                    log.write("new task failed: \(failure ?? "")")
                    if unstartedError != nil { onStarted?() }
                }
            } catch let limit as PlanLimit {
                draft.hold(submission, at: limit)
            } catch {
                draft.complete(submission, succeeded: false, error: error.localizedDescription)
            }
            startingAccount = nil
            showControls()
        }
    }
}
