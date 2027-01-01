import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class RemoteNewTaskPane {
    let view = Grid()
    var onStarted: ((String) -> Void)?
    var onOpenTask: ((String) -> Void)?
    var onOpenSchedule: ((UUID) -> Void)?
    var onOpenEvent: ((CalendarEvent) -> Void)?
    var onManageAccounts: ((HarnessKind) -> Void)?
    var onOpenUsage: @MainActor () -> Void = {}
    var mayTakeKeyboard: @MainActor () -> Bool = { true }
    private let model: RemoteHostModel
    private let drafts: RemoteComposerDrafts
    private let log: QAEventLog
    private var form: RemoteNewTaskForm?
    private let card = ComposerCard(metrics: .newTask)
    private let commandList = ComposerCommandList()
    private var isReadingCommands = false
    private lazy var mentionList = ComposerMentionList(field: card.field, log: log)
    private let mentionIndex = RemoteComposerMentionIndex()
    private let chips = ComposerOptionChips()
    private var accountPicker: NewTaskAccountPicker?
    private let attachments: ComposerAttachments
    private let recent = NewTaskRecentTasks()
    private let isDesign: Bool
    private let home: any NewTaskHomePage
    private let today: HomeToday
    let heroTitle: NewTaskTitle
    private let accountLine = MiddleLabel(size: 12, weight: 400)
    private let refusal = TextBlock()
    private let worktree = CheckBox()
    private let sendButton = ComposerParts.sendButton(name: L10n.string("Start task"))
    private let starting = ProgressRing()
    private var generation = 0
    private let pace = RedrawPace()
    private var shownTitle: Title?
    private var shownControls: Controls?
    private var shownRecent: [String]?
    private var shownRefusal: String?
    private var shownNotice: String?
    private var textInDraft: String?
    private let typing = DraftTyping()
    private var readKey: RemoteNewTaskForm.OptionsKey?
    private var asking: String?
    private var loggedReady = false
    private var ticking: Task<Void, Never>?
    private var autosave: Task<Void, Never>?
    var isUnseen = false {
        didSet {
            guard isUnseen != oldValue, form != nil else { return }
            if isUnseen { today.show(nil) } else { follow() }
        }
    }

    var windowHandle: () -> UInt64 {
        get { attachments.windowHandle }
        set { attachments.windowHandle = newValue }
    }

    private struct Title: Equatable {
        var kind: NewTaskHeroTitleKind
        var isChat: Bool
        var projectID: String?
        var projects: [String]
    }

    private struct Controls: Equatable {
        var harnesses: [RemoteHarnessOption]
        var harness: String?
        var harnessName: String?
        var worktree: Bool?
        var accounts: [RemoteAccount]
        var accountID: String?
        var accountLine: String?
        var extended: Bool
        var settings: [RemoteSetting]
        var picks: [String: String]
        var options: ComposerSessionOptions
        var isStarting: Bool
        var isStartHeld: Bool
        var isConnected: Bool
        var send: ComposerSendKeys.Choice
        var acceptsImages: Bool
        var acceptsFiles: Bool
        var offersCommands: Bool
        var isChat: Bool

        var acceptsAttachments: Bool { acceptsImages || acceptsFiles }
        var inputPolicy: HarnessComposerInputPolicy {
            HarnessComposerInputPolicy(harness: HarnessKind(rawValue: harness ?? HarnessKind.claudeCode.rawValue),
                                       negotiatedImageInput: acceptsImages, uploadsFiles: acceptsFiles)
        }
    }

    private struct Reading {
        var title: Title
        var controls: Controls
        var text: String
        var carried: [CodexUserInput]
        var mentions: [WorkspaceFileMatch]
        var home: NewTaskHomeFrame.Reading
        var day: DateInterval?
        var recent: [SessionRecord]
        var refusal: String?
        var notice: String?
        var canStart: Bool
        var key: RemoteNewTaskForm.OptionsKey
        var confirmation: RemoteSetting?
    }

    init(model: RemoteHostModel, drafts: RemoteComposerDrafts, log: QAEventLog) {
        self.model = model
        self.drafts = drafts
        self.log = log
        attachments = ComposerAttachments(log: log)
        today = HomeToday(mailbox: model.mailbox, calendar: model.calendar)
        isDesign = NewDesign.shows(.home)
        heroTitle = NewTaskTitle(isDesign: isDesign)
        home = NewTaskHomePages.make(pullRequests: nil, readsFolders: false, log: log)
        make()
    }

    private func make() {
        home.projects.children.insertAt(1, recent.view)
        home.onAction = { [weak self] action in self?.perform(action) }
        home.onRedraw = { [weak self] in self?.follow() }
        home.onReturnToBox = { [weak self] in
            self?.focus()
            return self?.hasKeyboard == true
        }
        view.children.append(home.view)
        WindowsTheme.followColors(self) { [weak self] in
            Task { @MainActor in self?.follow() }
        }

        let bottom = home.bottom
        bottom.children.append(heroTitle.view)
        heroTitle.giveKeyboard = { [weak self] in self?.focus() }
        let composer = card.view
        composer.margin = Thickness(left: 0, top: isDesign ? 8 : 20, right: 0, bottom: 0)
        bottom.children.append(composer)
        refusal.textWrapping = .wrap
        refusal.isTextSelectionEnabled = true
        WindowsTheme.dressSelection(of: refusal)
        WholeWords.offerCopy(on: refusal, changes: true)
        refusal.fontSize = 12
        refusal.foreground = ComposerParts.orange.brush
        refusal.margin = Thickness(left: 0, top: 10, right: 0, bottom: 0)
        refusal.visibility = .collapsed
        bottom.children.append(refusal)
        bottom.sizeChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.heroTitle.fit(width: self.home.composerWidth)
        }

        let field = card.field
        let lists: ComposerKeys.Lists = { [weak self] key, otherwise in
            guard let self else { return false }
            self.textChanged()
            return self.commandList.take(key) || self.mentionList.take(key, otherwise: otherwise)
        }
        ComposerKeys.prepare(field, list: lists, send: { [weak self] in self?.start() }, tab: { [weak self] in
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
        attachments.commandSearch.prepare = { [weak self] in self?.readListedCommands() }
        attachments.commandSearch.choose = commandList.choose
        attachments.onStartCommand = { [weak self] in
            guard let self, !ComposerKeys.canSend(self.card.field.text) else { return }
            self.write("/")
        }
        mentionList.isCovered = { [weak self] in self?.commandList.query != nil }
        mentionList.source = { [weak self] in
            guard let self, self.model.composerExtensions, self.model.offersWorkspaceFiles, let form = self.form, !form.isChat,
                  let projectID = form.projectID else { return nil }
            return ComposerMentionList.Source(draft: self.drafts.newTask, search: { [weak self] query in
                guard let self else { return WorkspaceFileSearchResult() }
                return await self.mentionIndex.search(query, key: projectID) { [model = self.model] in
                    await model.response(to: .projectWorkspaceFiles(projectID: projectID))
                }
            })
        }
        attachments.removeMention = { [weak self] match in
            self?.drafts.newTask.hostMentions.removeAll { $0.id == match.id }
        }
        field.textChanged.addHandler { [weak self] _, _ in self?.textChanged() }
        typing.keep = { [weak self] in self?.keepTyped() }
        field.paste.addHandler { [weak self] _, args in self?.attachments.paste(args) }
        attachments.takeDrops(on: card)
        card.place(chips: attachments.chipRow)
        attachments.offersFolders = false
        attachments.target = { [weak self] in
            guard let self, let controls = self.shownControls, controls.acceptsAttachments else { return nil }
            return (self.drafts.newTask, controls.inputPolicy)
        }
        accountLine.view.margin = Thickness(left: 0, top: 0, right: 0, bottom: 6)
        accountLine.view.visibility = .collapsed
        card.extras.children.append(accountLine.view)
        card.leading.spacing = NewTaskParts.chipSpacing

        worktree.content = ComposerParts.label(L10n.string("New worktree"), size: 12, color: WindowsTheme.text, weight: 400)
        worktree.minWidth = 0
        worktree.verticalAlignment = .center
        worktree.margin = Thickness(left: 4, top: 0, right: 2, bottom: 0)
        try? AutomationProperties.setName(worktree, L10n.string("New worktree"))
        worktree.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.form?.worktree = self.worktree.isChecked == true
        }

        starting.minWidth = 0
        starting.minHeight = 0
        starting.width = 14
        starting.height = 14
        starting.verticalAlignment = .center
        starting.visibility = .collapsed
        try? AutomationProperties.setName(starting, L10n.string("Starting task…"))
        try? ToolTipService.setToolTip(starting, L10n.string("Starting task…"))
        sendButton.click.addHandler { [weak self] _, _ in PressOnce.act { self?.start() } }

        chips.redraw = { [weak self] in self?.showControls() }
        chips.place = .newTask
        chips.host = { [weak self] in self?.card.view }
        chips.relabeled = { [weak self] in self?.card.fitFooter() }
        chips.choose = { [weak self] id, value, _ in self?.form?.choose(.providerOption(id: id, value: value)) }
        chips.prepare = { [weak self] in await self?.form?.readOptions() }
    }

    func show(projectID: String? = nil) {
        let form = RemoteNewTaskForm(model: model, draft: drafts.newTask)
        form.openTask = { [weak self, weak form] taskID in self?.started(taskID, from: form) }
        if let projectID {
            if !form.take(chosenProjectID: projectID) { form.appear() }
        } else {
            form.appear()
        }
        self.form = form
        shownTitle = nil
        shownControls = nil
        shownRecent = nil
        shownRefusal = nil
        shownNotice = nil
        card.showNotice(nil)
        textInDraft = nil
        readKey = nil
        asking = nil
        loggedReady = false
        home.reset()
        log.write("remote new task")
        follow()
        tick()
        takeKeyboard()
    }

    private func started(_ taskID: String, from form: RemoteNewTaskForm?) {
        keepTyped()
        let draft = drafts.newTask
        guard self.form == nil || self.form === form || (draft.text.isEmpty && draft.attachments.isEmpty) else { return }
        onStarted?(taskID)
    }

    func take(projectID: String?) {
        guard let form else { return show(projectID: projectID) }
        if let projectID { _ = form.take(chosenProjectID: projectID) }
        takeKeyboard()
    }

    private func takeKeyboard() {
        if !SidebarRowSteps.holdsKeyboard(in: card.field), mayTakeKeyboard(), WindowKeyboard.mayMove(in: card.field) { focus() }
    }

    func hide() {
        keepTyped()
        attachments.leaveCommands()
        if chips.leaveTask() { showControls() }
        generation += 1
        ticking?.cancel()
        ticking = nil
        home.hide()
        today.show(nil)
        form?.leave()
        form = nil
        isReadingCommands = false
        accountPicker = nil
        autosave?.cancel()
        autosave = nil
        drafts.save()
    }

    private func tick() {
        ticking?.cancel()
        ticking = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                self?.follow()
            }
        }
    }

    private func follow() {
        pace.draw { drawFollowed() }
    }

    private func followSoon(_ current: Int) {
        guard generation == current else { return }
        pace.drawSoon { [weak self] in
            guard let self, self.generation == current else { return }
            self.follow()
        }
    }

    private func drawFollowed() {
        generation += 1
        let current = generation
        guard let form else { return }
        form.dropUnavailableProject()
        let reading = withObservationTracking {
            read(form)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followSoon(current) }
        }
        if reading.text != textInDraft {
            textInDraft = reading.text
            if card.text != reading.text { card.put(reading.text, isSameDraft: true) }
        }
        home.show(reading.home)
        today.show(isUnseen ? nil : reading.day)
        showRecent(reading.home.showsRecentTasks ? reading.recent : [])
        if reading.title != shownTitle {
            shownTitle = reading.title
            showTitle(reading.title)
        }
        if reading.controls != shownControls {
            shownControls = reading.controls
            showControls()
            showCommands()
            mentionList.update(card.text)
        }
        attachments.redraw(reading.carried, mentions: reading.mentions)
        ComposerParts.enableSend(sendButton, reading.canStart, beside: card.field)
        if reading.refusal != shownRefusal {
            shownRefusal = reading.refusal
            WholeWords.show(reading.refusal ?? "", in: refusal)
            refusal.visibility = (reading.refusal ?? "").isEmpty ? .collapsed : .visible
            if let refused = reading.refusal, !refused.isEmpty { log.write("remote new task refused: \(QAEventLog.masked(refused))") }
        }
        if reading.notice != shownNotice {
            shownNotice = reading.notice
            card.showNotice(reading.notice)
        }
        form.dropHeldStart(ifChanged: true)
        if reading.key != readKey {
            readKey = reading.key
            Task { await form.readOptions() }
        }
        if let confirmation = reading.confirmation, asking != confirmation.id { ask(confirmation, form: form) }
    }

    private func read(_ form: RemoteNewTaskForm) -> Reading {
        let controls = Controls(
            harnesses: form.options?.harnesses ?? [], harness: form.harnessID, harnessName: form.harnessName,
            worktree: form.worktree, accounts: form.options?.accounts ?? [], accountID: form.accountID,
            accountLine: form.options?.accountLine, extended: model.composerExtensions,
            settings: form.options?.settings ?? [], picks: form.picks, options: form.sessionOptions,
            isStarting: form.isStarting, isStartHeld: form.isStartHeld,
            isConnected: model.looksConnected, send: ComposerSendKeys.shared.choice,
            acceptsImages: form.chosenHarness?.acceptsImages == true, acceptsFiles: form.chosenHarness?.acceptsFiles == true,
            offersCommands: form.offersCommands, isChat: form.isChat)
        let projects = form.projects
        let title = Title(kind: form.heroKind, isChat: form.isChat, projectID: form.projectID,
                          projects: projects.map { "\($0.id) \($0.kind) \($0.name)" })
        var activity = model.newTaskHomeActivity()
        activity.now = home.moment(activity.now)
        activity.onOpenUsage = { [weak self] in self?.onOpenUsage() }
        let today = today.read(now: activity.now, accent: CalendarParts.color(nil), isDark: view.actualTheme == .dark,
                               isAllowed: !model.needsMailCalendarPermission)
        let listed = home.read(activity, hasProjects: projects.contains { $0.kind != .chats },
                               place: .init(projectID: form.isChat ? nil : form.projectID.flatMap(UUID.init(uuidString:)),
                                            startsChat: form.isChat), replyTaskID: nil, conditions: [],
                               mail: today.mail, calendar: today.calendar)
        return Reading(title: title, controls: controls, text: form.draft.text, carried: form.draft.attachments,
                       mentions: form.draft.hostMentions, home: listed, day: listed.showsDay ? today.day : nil,
                       recent: activity.sessions.sorted { $0.updatedAt > $1.updatedAt },
                       refusal: model.refusal(for: nil), notice: form.draft.notice, canStart: form.canStart, key: form.optionsKey,
                       confirmation: form.startConfirmation)
    }

    private func showRecent(_ sessions: [SessionRecord]) {
        guard !sessions.isEmpty || shownRecent != [] else { return }
        let names = Dictionary(model.sidebar.groups.flatMap { group in group.sessions.map { ($0.id, group.displayName) } },
                               uniquingKeysWith: { first, _ in first })
        let rows = sessions.map { [$0.id.uuidString, $0.title, $0.status.displayName, names[$0.id] ?? ""]
            .joined(separator: "\u{1F}") }
        guard rows != shownRecent else { return }
        shownRecent = rows
        recent.show(sessions.isEmpty ? nil : sessions, place: { names[$0.id] ?? L10n.string("Chats") }) { [weak self] in
            self?.open($0)
        }
    }

    private func open(_ id: UUID) {
        let taskID = model.tasks.first { RemoteSidebarMirror.sessionID(for: $0.id) == id }?.id ?? id.uuidString
        if let onOpenTask { onOpenTask(taskID) } else { model.select(.task(taskID)) }
    }

    private func perform(_ action: NewTaskHomeAction) {
        guard let form else { return }
        switch action {
        case let .openTask(id), let .reply(id):
            open(id)
        case let .draft(prompt):
            form.draft.text = form.draft.text.isEmpty ? prompt : form.draft.text + "\n\n" + prompt
            focus()
        case .useNewWorktree:
            if form.worktree != nil { form.worktree = true }
            focus()
        case let .chooseProject(id):
            form.projectID = id.uuidString
            focus()
        case .chooseChat:
            form.projectID = RemoteTaskProjection.chatsProjectID
            focus()
        case let .openSchedule(id):
            onOpenSchedule?(id)
        case let .openEvent(event):
            onOpenEvent?(event)
        }
    }

    var hasKeyboard: Bool { card.field.focusState != .unfocused }

    func focus() {
        try? view.updateLayout()
        _ = try? card.field.focus(.programmatic)
    }

    private func showTitle(_ title: Title) {
        if isDesign {
            let place = title.isChat ? L10n.string("Chat (no project)")
                : title.kind.parts.project ?? L10n.string("Choose project")
            return heroTitle.showPlace(place, isChat: title.isChat) { [weak self] in self?.projectMenu() ?? MenuFlyout() }
        }
        let chip: (title: String, glyph: String)? = title.isChat ? (L10n.string("Chat (no project)"), "\u{E8BD}") : nil
        let clear: @MainActor () -> Void = { [weak self] in self?.form?.projectID = RemoteTaskProjection.chatsProjectID }
        heroTitle.show(title.kind, chip: chip, clear: clear) { [weak self] in self?.projectMenu() ?? MenuFlyout() }
        heroTitle.fit(width: home.composerWidth)
    }

    private func projectMenu() -> MenuFlyout {
        let menu = DesignMenus.menu(of: .home)
        guard let form else { return menu }
        let isChat = form.isChat
        for project in form.projects where project.kind != .chats {
            let item = RadioMenuFlyoutItem()
            item.text = project.name
            item.groupName = "project"
            item.isChecked = !isChat && project.id == form.projectID
            let id = project.id
            item.click.addHandler { [weak self] _, _ in
                self?.log.write("remote new task place: \(QAEventLog.masked(project.name))")
                self?.form?.projectID = id
            }
            menu.items.append(item)
        }
        if menu.items.size > 0 { menu.items.append(MenuFlyoutSeparator()) }
        let chat = RadioMenuFlyoutItem()
        chat.text = L10n.string("Chat (no project)")
        chat.groupName = "project"
        chat.isChecked = isChat
        chat.click.addHandler { [weak self] _, _ in
            self?.log.write("remote new task place: chat")
            self?.form?.projectID = RemoteTaskProjection.chatsProjectID
        }
        menu.items.append(chat)
        return menu
    }

    private func showControls() {
        guard let controls = shownControls, !chips.holdsForMenu(controls.extended ? controls.options : nil) else { return }
        let keepsFocus = accountPicker?.keepsFocus == true
        let held = card.heldControl
        card.field.placeholderText = NewTaskComposerText.placeholder(harnessName: controls.harnessName)
        ComposerKeys.tell(card.field, sending: "Press %@ to start the task", with: controls.send.keys)
        ComposerParts.name(sendButton, L10n.string("Start task"), sending: controls.send.keys)
        card.leading.children.clear()
        attachments.show(policy: controls.inputPolicy)
        attachments.plusButton.visibility = controls.acceptsAttachments || controls.offersCommands ? .visible : .collapsed
        attachments.plusButton.isEnabled = controls.acceptsAttachments || !controls.isChat && !controls.isStarting
        card.leading.children.append(attachments.plusButton)
        if let checked = controls.worktree {
            worktree.isChecked = checked
            worktree.isEnabled = !controls.isStarting
            card.leading.children.append(worktree)
        }
        let harness = NewTaskParts.harnessControl(
            controls.harness.map(HarnessKind.init(rawValue:)), name: controls.harnessName,
            choices: controls.harnesses.map { (kind: HarnessKind(rawValue: $0.harness), name: $0.harnessName) }) { [weak self] kind in
            self?.log.write("remote new task harness: \(kind.rawValue)")
            self?.form?.chooseHarness(kind.rawValue)
        }
        chips.hold(for: harness.flyout)
        card.leading.children.append(harness)
        if !controls.accounts.isEmpty {
            let accounts = accountControl(controls)
            chips.hold(for: accounts.flyout)
            card.leading.children.append(accounts)
        }
        if controls.extended {
            for control in chips.leading(controls.options) { card.leading.children.append(control) }
        } else {
            for setting in controls.settings {
                let control = settingControl(setting, value: controls.picks[setting.id] ?? setting.value)
                chips.hold(for: control.flyout)
                card.leading.children.append(control)
            }
        }
        card.trailing.children.clear()
        if controls.extended {
            for control in chips.trailing(controls.options) { card.trailing.children.append(control) }
        }
        ConnectorSetupParts.show(starting, when: controls.isStarting || controls.isStartHeld)
        card.trailing.children.append(starting)
        card.trailing.children.append(sendButton)
        card.fitTaskControls(modelLabel: controls.extended ? chips.modelLabel : nil)
        card.giveKeyboard(to: held)
        if keepsFocus, card.field.focusState == .unfocused { accountPicker?.takeFocus() }
        accountLine.show(controls.accountLine ?? "")
        accountLine.view.visibility = (controls.accountLine ?? "").isEmpty ? .collapsed : .visible
        if !loggedReady, !controls.harnesses.isEmpty {
            loggedReady = true
            log.write("remote new task ready: \(controls.harnessName ?? "")")
        }
    }

    private func accountControl(_ controls: Controls) -> Button {
        let accounts = controls.accounts
        let title = accounts.first { $0.id == controls.accountID }?.name
            ?? accounts.first { $0.current == true }?.name ?? L10n.string("Account unavailable")
        let control = ComposerParts.control(title: title, glyph: "\u{E77B}", chevron: true, name: L10n.string("Choose account"))
        try? ToolTipService.setToolTip(control, title)
        guard let form else { return control }
        let harness = HarnessKind(rawValue: controls.harness ?? HarnessKind.claudeCode.rawValue)
        accountPicker = NewTaskAccountPicker(control, .host(form, harness: harness) { [weak self] in
            self?.onManageAccounts?(harness)
        }, log: log)
        return control
    }

    private func settingControl(_ setting: RemoteSetting, value: String) -> Button {
        let control = ComposerParts.control(title: setting.choices.first { $0.value == value }?.name ?? value,
                                            chevron: true, tint: WindowsTheme.text, name: setting.name)
        try? ToolTipService.setToolTip(control, setting.name)
        let menu = DesignMenus.menu(of: .home)
        menu.placement = .top
        for choice in setting.choices {
            let item = RadioMenuFlyoutItem()
            item.text = choice.name
            item.groupName = setting.id
            item.isChecked = choice.value == value
            if let description = choice.description { HoverHint.show(description, on: item) }
            let id = setting.id, picked = choice.value
            item.click.addHandler { [weak self] _, _ in
                self?.log.write("remote new task \(id): \(picked)")
                self?.form?.pick(id, picked)
            }
            menu.items.append(item)
        }
        control.flyout = menu
        return control
    }

    private func write(_ text: String) {
        card.field.text = text
        card.field.selectionStart = Int32(text.utf16.count)
        textChanged()
        _ = try? card.field.focus(.programmatic)
    }

    private var commandSource: ComposerCommandList.Source? {
        guard let form, form.offersCommands, !form.isChat else { return nil }
        return ComposerCommandList.Source(commands: form.commandRows, isLoading: isReadingCommands && form.commands.isEmpty)
    }

    private func showCommands(_ typed: String? = nil) {
        let wasOpen = commandList.query != nil
        commandList.show(typed ?? card.text, source: commandSource, isFocused: card.field.focusState != .unfocused)
        attachments.commandSearch.refresh()
        if !wasOpen, commandList.query != nil { readListedCommands() }
    }

    private func readListedCommands() {
        guard !isReadingCommands, let form else { return }
        isReadingCommands = true
        showCommands()
        Task { [weak self] in
            await form.loadCommands()
            guard let self, self.form === form else { return }
            self.isReadingCommands = false
            self.showCommands()
        }
    }

    @discardableResult
    private func keepTyped() -> Bool { keep(card.text) }

    private func keep(_ text: String) -> Bool {
        guard textInDraft != nil, text != textInDraft else { return false }
        textInDraft = text
        drafts.newTask.text = text
        return true
    }

    private func textChanged() {
        let typed = card.text
        defer {
            showCommands(typed)
            mentionList.update(typed)
        }
        guard keep(typed) else { return }
        autosave?.cancel()
        autosave = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.drafts.save()
        }
    }

    private func start() {
        guard let form else { return }
        let text = card.settle(form.draft.text, after: textInDraft)
        textInDraft = text
        if form.draft.text != text { form.draft.text = text }
        guard let arriving = form.draft.attaching.current else { return start(form) }
        Task { if await arriving.settled() { start(form, saying: text) } }
    }

    private func start(_ form: RemoteNewTaskForm, saying pressed: String? = nil) {
        guard form.canStart(saying: pressed) else { return }
        log.write("remote new task start: \(QAEventLog.masked(form.draft.text.trimmingCharacters(in: .whitespacesAndNewlines)))")
        form.draft.notice = nil
        form.start(saying: pressed)
    }

    private func ask(_ setting: RemoteSetting, form: RemoteNewTaskForm) {
        guard let confirm = setting.choices.first(where: { $0.value == setting.value })?.confirm else {
            form.startConfirmation = nil
            return
        }
        asking = setting.id
        log.write("remote new task asks: \(confirm.title)")
        let dialog = ContentDialog()
        dialog.title = confirm.title
        dialog.content = confirm.message
        dialog.primaryButtonText = confirm.button
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.place(over: view.xamlRoot)
        Task { [weak self] in
            let result = try? await dialog.showAsync()?.get()
            self?.asking = nil
            guard self?.form === form else { return }
            if result == .primary { form.confirmStart() } else { form.startConfirmation = nil }
        }
    }
}
