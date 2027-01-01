import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class TaskComposer {
    private let missingFolder = FolderMissingLine()
    var noticeView: FrameworkElement { missingFolder.view }
    var accountMoveView: Grid { accountMove.view }
    var onLoseKeyboard: @MainActor () -> Void = {}
    private let accountMove = AccountMoveLine()
    var statusView: Border { status.view }
    private let status: CodexStatusTray
    var sandboxView: Border { sandbox.view }
    private let sandbox: CodexSandboxTray
    var editBanner: Grid { edit.view }
    private lazy var edit = ComposerEditBanner { [weak self] in self?.cancelEdit() }
    let view: FrameworkElement
    var emphasis: ComposerCard.Emphasis {
        get { card.emphasis }
        set { card.emphasis = newValue }
    }

    private let model: AppModel
    private let log: QAEventLog
    private let card: ComposerCard
    private let chips = ComposerOptionChips()
    private let attachments: ComposerAttachments
    private let commandList = ComposerCommandList()
    private lazy var mentionList = ComposerMentionList(field: card.field, log: log)
    private var isPreparingCommands = false
    private let sendButton: Button
    private let stopButton: Button
    private let followUpButton = ComposerFollowUpButton()
    private var sessionID: SessionRecord.ID?
    private let place: Place
    private let switching: TaskHarnessSwitch?
    private var textInDraft: String?
    private let typing = DraftTyping()
    private var generation = 0
    private var missedChange = false
    var isPaused = false {
        didSet { if !isPaused, missedChange { follow() } }
    }
    private var shown: Shown?
    private var usageRing: ContextUsageRing?
    private var shownDraftNotice: String?

    var onSent: (() -> Void)?
    var onEscape: (() -> Void)?
    var onTab: (() -> Bool)?
    var onManageConnectors: ((_ adding: Bool) -> Void)?
    var onShowHarnessSettings: ((SessionRecord.ID, HarnessSettingsSection) -> Void)?
    var onRename: ((SessionRecord.ID) -> Void)?
    var onChooseAccount: ((SessionRecord.ID) -> Void)?
    var onOpenAccounts: ((HarnessKind) -> Void)?
    var onManageHarnesses: (() -> Void)?
    var onBranch: ((SessionRecord.ID, BranchPoint) -> Void)?
    var onContinueElsewhere: ((SessionRecord.ID) -> Void)?
    var onOpenSideChat: (() -> Void)?

    enum Place { case task, home, sideChat, panelTask }

    var windowHandle: () -> UInt64 {
        get { attachments.windowHandle }
        set { attachments.windowHandle = newValue }
    }

    private var gitFolder: (url: URL, isRepository: Bool)?
    private var keyboardPlace = NewPlace()
    private var continueKeyboard: KeyboardPromise?
    private let queueRows = ComposerQueueRows()

    private struct Shown: Equatable {
        var id: SessionRecord.ID
        var options: ComposerSessionOptions
        var send: ComposerSendKeys.Choice
        var suggestion: String?
        var isRunning: Bool
        var isStopping: Bool
        var isShellMode: Bool
        var isShellRunning: Bool
        var canSteer: Bool
        var isAttached: Bool
        var isEditing: Bool
        var isHeld: Bool
        var queue: [QueuedFollowUp]
        var isQueuePaused: Bool
        var missingFolder: MissingFolder?
        var accountMove: String?
        var codexCommands: CodexComposerCommandContext?
        var approvalWait: ApprovalWaitSend?
        var switching: TaskHarnessSwitch.State?
    }

    private struct MissingFolder: Equatable {
        var missing: TaskFolderMissing
        var isRecreating: Bool
        var isWorking: Bool
    }

    init(model: AppModel, log: QAEventLog, place: Place = .task) {
        self.model = model
        self.log = log
        self.place = place
        sendButton = ComposerParts.sendButton(name: L10n.string("Send"))
        stopButton = ComposerParts.stopButton(name: L10n.string("Stop"))
        try? ToolTipService.setToolTip(stopButton, "\(L10n.string("Stop")) (Esc)")
        let card = ComposerCard(metrics: .task)
        self.card = card
        attachments = ComposerAttachments(log: log)
        status = CodexStatusTray(model: model, log: log)
        sandbox = CodexSandboxTray(model: model, log: log)
        switching = TaskHarnessSwitch.part(model, log: log, in: place)
        view = card.placed()
        make()
    }

    private func make() {
        sandbox.onLoseKeyboard = { [weak self] in self?.focus() }
        WindowsTheme.conversationColumn(noticeView, top: 8)
        WindowsTheme.conversationColumn(accountMove.view, top: 8)
        accountMove.giveKeyboard = { [weak self] in self?.focus() }
        accountMove.onLoseKeyboard = { [weak self] in self?.onLoseKeyboard() }
        missingFolder.giveKeyboard = { [weak self] in self?.focus() }

        let field = card.field
        field.loaded.addHandler { [weak self] _, _ in
            guard let self, self.place == .task else { return }
            if self.emphasis != .unfocused, !SidebarRowSteps.holdsKeyboard(in: self.card.field),
               WindowKeyboard.mayMove(in: self.card.field) { self.focus() }
            self.log.write("ready")
        }
        field.textCompositionStarted.addHandler { [weak self] _, _ in self?.log.write("composition started") }
        field.textCompositionChanged.addHandler { [weak self] _, _ in
            guard let self, self.log.isOn else { return }
            self.log.write("composition changed: \(TypedText.logged(self.card.field.text))")
        }
        field.textCompositionEnded.addHandler { [weak self] _, _ in
            guard let self, self.log.isOn else { return }
            self.log.write("composition ended: \(TypedText.logged(self.card.field.text))")
        }
        field.textChanged.addHandler { [weak self] _, _ in self?.textChanged() }
        typing.keep = { [weak self] in self?.keepTyped() }
        field.gotFocus.addHandler { [weak self] _, _ in self?.showCommands() }
        field.lostFocus.addHandler { [weak self] _, _ in self?.showCommands() }
        card.suggestions.children.append(commandList.view)
        card.suggestions.children.append(mentionList.view)
        commandList.choose = { [weak self] in self?.insert($0) }
        mentionList.isCovered = { [weak self] in self?.commandList.query != nil }
        mentionList.source = { [weak self] in
            guard let self, let session = self.session, let shown = self.shown, shown.id == session.id, !shown.isShellMode,
                  shown.options.input.showsMentionControl else { return nil }
            return ComposerMentionList.Source(draft: self.model.composerDrafts.tasks.draft(for: session.id),
                                              roots: [session.workspaceURL] + session.additionalRootURLs)
        }
        attachments.removeComment = { [weak self] id in
            guard let self, let task = self.sessionID else { return }
            self.model.composerDrafts.tasks.draft(for: task).browserComments.removeAll { $0.id == id }
        }
        attachments.captureReplacement = { [weak self] id in
            guard let self, let task = self.sessionID else { return { _ in } }
            let draft = self.model.composerDrafts.tasks.draft(for: task)
            return { draft.replaceCapture(of: id, with: $0) }
        }
        attachments.commentsOwner = { [weak self] in self?.view }
        attachments.reviewCommentRemoval = { [weak self] in
            guard let self, let task = self.sessionID else { return { _ in } }
            let draft = self.model.composerDrafts.tasks.draft(for: task)
            return { removed in draft.diffComments.removeAll { comment in removed.contains { $0.id == comment.id } } }
        }
        attachments.removeReviewComment = { [weak self] id in
            guard let self, let task = self.sessionID else { return }
            self.model.composerDrafts.tasks.draft(for: task).diffComments.removeAll { $0.id == id }
        }
        attachments.hasDraft = { [weak self] in self.map { ComposerKeys.canSend($0.card.field.text) } ?? false }
        attachments.onLeave = { [weak self] in self?.takeKeyboard() }
        attachments.commandSearch.source = { [weak self] in self?.commandSource() }
        attachments.commandSearch.prepare = { [weak self] in self?.prepareListedCommands() }
        attachments.commandSearch.choose = { [weak self] in self?.insert($0) }
        attachments.onStartCommand = { [weak self] in self?.startCommand() }
        field.paste.addHandler { [weak self] _, args in self?.attachments.paste(args) }
        attachments.takeDrops(on: card)
        field.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, TaskKeys.command(args.key, in: .composer) == .leaveBash, self.card.field.text.isEmpty,
                  self.leaveShellMode() else { return }
            args.handled = true
        }
        card.place(chips: attachments.chipRow)
        attachments.target = { [weak self] in
            guard let self, let id = self.sessionID, let shown = self.shown, shown.id == id else { return nil }
            return (self.model.composerDrafts.tasks.draft(for: id), shown.options.input)
        }
        attachments.connectorList.source = { [weak self] in
            guard let self, let session = self.session, let shown = self.shown, shown.id == session.id else { return nil }
            return self.model.composerConnectorList(for: session, slot: shown.options.connectors)
        }
        attachments.connectorList.refresh = { [weak self] in
            guard let self, let session = self.session else { return }
            await self.model.refreshMCPServers(for: session)
        }
        attachments.connectorList.onSwitch = { [weak self] id, on in
            guard let self, let session = self.session else { return nil }
            self.log.write("composer connector: \(on ? "on" : "off")")
            self.model.connectorCenter?.setConnector(id, on: on, inTask: session.id)
            return nil
        }
        attachments.connectorList.onSignIn = { [weak self] id in self?.signInConnector(id) }
        attachments.connectorList.onManage = { [weak self] adding in self?.onManageConnectors?(adding) }
        let lists: ComposerKeys.Lists = { [weak self] key, otherwise in
            guard let self else { return false }
            self.textChanged()
            return self.commandList.take(key) || self.mentionList.take(key, otherwise: otherwise)
        }
        ComposerKeys.prepare(field, isMarkdown: { [weak self] in self?.card.isShellMode == false }, list: lists,
                             suggestion: { [weak self] in self?.takeSuggestion() ?? false },
                             send: { [weak self] in self?.enter() },
                             alternate: { [weak self] in self?.alternate() ?? false },
                             escape: { [weak self] in self?.escape() ?? false },
                             tab: { [weak self] in
                                 guard let self, self.commandList.query == nil, !self.mentionList.isOpen else { return false }
                                 return self.onTab?() ?? false
                             })

        sendButton.click.addHandler { [weak self] _, _ in PressOnce.act { self?.submit(.automatic) } }
        stopButton.click.addHandler { [weak self] _, _ in PressOnce.act { self?.stop() } }
        stopButton.visibility = .collapsed

        chips.redraw = { [weak self] in self?.redrawControls() }
        chips.host = { [weak self] in self?.card.view }
        chips.relabeled = { [weak self] in self?.card.fitFooter() }
        chips.namesModelKey = place == .task
        chips.place = .task
        queueRows.act = { [weak self] action, message in self?.queued(action, message) }
        chips.choose = { [weak self] id, value, apply in self?.choose(id, value, apply) }
        chips.prepareModels = { [weak self] in await self?.prepareModels(hasChoices: $0) }
        chips.prepare = { [weak self] in await self?.prepareSettings() }
        if NewDesign.shows(.modelPicker) { chips.modelSource = modelPickerSource() }
        connectSwitching()
        chips.insertSkill = { [weak self] skill in
            guard let self, let session = self.session else { return }
            self.log.write("skill: chosen")
            self.run(.skill(name: skill.name, path: skill.path), in: session)
        }
    }

    private func connectSwitching() {
        guard let switching else { return }
        card.place(belowLimit: switching.header.view)
        switching.header.field = { [weak self] in self?.card.field }
        switching.openAccounts = { [weak self] in self?.onOpenAccounts?($0) }
        switching.say = { [weak self] words in
            guard let self, !self.chips.hasOpenMenu, ScreenReader.isInFront(self.card.field) else { return }
            ScreenReader.say(words, from: self.card.field)
        }
    }

    func add(_ text: String) {
        guard let sessionID else { return }
        let draft = model.composerDrafts.tasks.draft(for: sessionID)
        let isEmpty = draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        draft.text = isEmpty ? text : draft.text + "\n\n" + text
        focus()
    }

    func attach(_ selection: String, from title: String) {
        guard let sessionID else { return }
        TerminalSelectionText.attach(selection, from: title, to: model.composerDrafts.tasks.draft(for: sessionID))
        focus()
    }

    var field: TextBox { card.field }

    func focus() {
        if card.field.focusState == .unfocused { keyboardPlace.appear() }
        _ = try? card.field.focus(.programmatic)
    }

    private func takeKeyboard() {
        guard !WindowKeyboard.waits(for: card.field, { [weak self] in self?.takeKeyboard() }) else { return }
        keyboardPlace.appear()
        _ = try? card.field.focus(.programmatic)
    }

    func show(_ id: SessionRecord.ID?) {
        guard id != sessionID else { return }
        keepTyped()
        if let sessionID, textInDraft != nil {
            card.rememberSelection(in: model.composerDrafts.tasks.draft(for: sessionID))
        }
        sessionID = id
        shown = nil
        shownDraftNotice = nil
        isPreparingCommands = false
        attachments.leaveCommands()
        chips.leaveTask()
        status.show(place == .home ? nil : id)
        sandbox.show(place == .home ? nil : id)
        card.showNotice(nil)
        textInDraft = nil
        follow()
        refreshFolder()
    }

    func leaveTask() {
        attachments.leaveCommands()
        sandbox.leaveTask()
        if chips.leaveTask() { redrawControls() }
    }

    var offersOtherHarness: Bool {
        guard switching != nil, let session else { return false }
        return model.hasAnotherHarness(than: session)
    }

    func openModelMenu() {
        chips.openModelMenu()
    }

    func prepareModels(hasChoices: Bool) async {
        guard let session else { return }
        await model.prepareModelPicker(for: session, hasChoices: hasChoices)
    }

    func refreshFolder() {
        guard let sessionID else { return }
        sandbox.lookAgain()
        Task { await model.refreshTaskFolder(sessionID) }
    }

    private var session: SessionRecord? {
        sessionID.flatMap { id in model.store.sessions.first { $0.id == id } }
    }

    private func follow() {
        generation += 1
        missedChange = false
        let current = generation
        guard let id = sessionID else {
            card.showLimit(nil)
            switching?.show(nil, of: nil)
            card.show(ComposerPrompt(placeholder: L10n.string("Choose a task")))
            card.showNotice(nil)
            showEdit(nil)
            showCommands()
            attachments.redraw([])
            missingFolder.show(nil)
            accountMove.show(nil)
            ComposerParts.enableSend(sendButton, false)
            card.showWait(nil, isWaiting: false)
            return
        }
        let draft = model.composerDrafts.tasks.draft(for: id)
        let (state, text, notice, carried, comments, reviewed, edit, limit, offersAccount, isReadingEdit) = withObservationTracking {
            let limit = draft.blockedAction.flatMap { action in session.flatMap { model.planLimit(for: $0, action: action) } }
            _ = (draft.isCheckingFiles, draft.attaching.isUnderWay)
            return (read(id), draft.text, draft.notice, draft.attachments, draft.browserComments, draft.diffComments,
                    draft.editState, limit, limit != nil && session.flatMap { model.alternativeAccount(for: $0) } != nil,
                    draft.isReadingEdit)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                if self.isPaused { self.missedChange = true } else { self.follow() }
            }
        }
        if text != textInDraft {
            let returns = textInDraft == nil
            textInDraft = text
            if returns || card.text != text { card.put(text, selecting: returns ? draft.selection : nil, isSameDraft: !returns) }
            if returns { card.forgetSteps() }
        }
        if let session, let action = draft.blockedAction, let limit, !draft.submission.isEmpty, state?.isShellMode != true {
            var switchAccount: (@MainActor () -> Void)?
            if offersAccount {
                switchAccount = { [weak self] in self?.onChooseAccount?(session.id) }
            }
            var continueElsewhere: (@MainActor () -> Void)?
            if offersOtherHarness { continueElsewhere = { [weak self] in self?.chips.openModelMenu() } }
            card.showLimit(limit, continueElsewhere: continueElsewhere, switchAccount: switchAccount) { [weak self] in
                self?.submit(action, allowing: limit)
            }
        } else {
            card.showLimit(nil)
        }
        if notice != shownDraftNotice {
            shownDraftNotice = notice
            card.showNotice(notice)
            if let notice, !notice.isEmpty { log.write("notice: \(QAEventLog.masked(notice))") }
        }
        attachments.redraw(carried, comments: comments, reviewComments: reviewed)
        showEdit(edit, isReading: isReadingEdit)
        guard let state else { return }
        let previous = shown
        shown = state
        attachments.connectorList.changed()
        if previous?.switching != state.switching || previous?.id != state.id {
            switching?.show(state.switching, of: state.id)
            chips.showInPicker(state.options)
        }
        if previous?.options.input.carriesImages != state.options.input.carriesImages,
           let refusal = state.options.input.imageRefusal(for: draft.submission) { draft.notice = refusal }
        if previous?.suggestion != state.suggestion { showPrompt() }
        let queueChanged = previous?.queue != state.queue
        if queueChanged { followUpButton.show(count: personQueue.count) }
        if previous?.options.withUsage(of: state.options) != state.options || (previous?.options != state.options && !showUsage(state))
            || previous?.send != state.send || previous?.isRunning != state.isRunning
            || previous?.isShellMode != state.isShellMode || previous?.isShellRunning != state.isShellRunning
            || previous?.canSteer != state.canSteer || previous?.isAttached != state.isAttached
            || previous?.isStopping != state.isStopping
            || previous?.isEditing != state.isEditing
            || previous?.queue.isEmpty != state.queue.isEmpty
            || (previous?.accountMove == nil) != (state.accountMove == nil) {
            redrawControls()
        } else if queueChanged {
            card.fitTaskControls(modelLabel: chips.modelLabel)
        }
        if queueChanged || previous?.isQueuePaused != state.isQueuePaused
            || previous?.options.followUp != state.options.followUp {
            redrawQueue()
        }
        if previous?.id != state.id || previous?.missingFolder != state.missingFolder { showMissingFolder() }
        if previous?.id == state.id, let path = state.missingFolder?.missing.path, path != previous?.missingFolder?.missing.path {
            refreshFolder()
        }
        if previous?.id != state.id || previous?.accountMove != state.accountMove { showAccountMove() }
        readGitFolder()
        let typed = card.text
        showCommands(typed)
        showSendable(typed)
    }

    private func read(_ id: SessionRecord.ID) -> Shown? {
        guard let session = model.store.sessions.first(where: { $0.id == id }) else { return nil }
        let isRunning = session.status == .running || session.status == .waitingForApproval
        let isAttached = model.isAttached(id)
        let codexState = session.harness == .codex ? model.codexRailStateBySessionID[id] : nil
        let codexCapabilities = model.composerCodexCapabilities(for: session)
        let codexUsage = codexState?.thread?.turns.last(where: { $0.tokenUsage != nil })?.tokenUsage
            ?? model.restoredCodexTokenUsageBySessionID[id]
        let entries = session.status == .waitingForApproval ? model.transcriptBySessionID[id] ?? [] : []
        let options = ComposerSessionOptionsProjection.make(
            harness: session.harness, session: session, codexCapabilities: codexCapabilities,
            providerCapabilities: model.composerProviderCapabilities(for: session),
            providerUsage: model.providerUsageBySessionID[id], codexTokenUsage: codexUsage, entries: entries,
            isAttached: isAttached)
        let canSteer = session.harness == .codex ? codexState?.activeTurnID != nil
            : session.harness == .claudeCode && isAttached
        let draft = model.composerDrafts.tasks.draft(for: id), send = ComposerSendKeys.shared.choice
        let isShellMode = options.bashMode && draft.isBashMode
        return Shown(id: id, options: options, send: send,
                     suggestion: draft.shownNextMessageSuggestion(isEnabled: send.suggests, isRunning: isRunning),
                     isRunning: isRunning, isStopping: isRunning && model.presses.isStopping(session.id),
                     isShellMode: isShellMode,
                     isShellRunning: options.bashMode && model.isShellCommandRunning(in: session),
                     canSteer: canSteer, isAttached: isAttached, isEditing: draft.editState != nil,
                     isHeld: model.isHeld(session, by: TaskBlocker.holdingOffActions),
                     queue: model.followUps.queue(for: id), isQueuePaused: model.followUps.isPaused(id),
                     missingFolder: model.missingTaskFolders[id].map {
                         MissingFolder(missing: $0, isRecreating: model.recoveringTaskFolders.contains(id),
                                       isWorking: AppModel.isWorking(session))
                     },
                     accountMove: model.shownAccountMove(for: session)?.text,
                     codexCommands: options.commands?.selection != .runCodexCommand ? nil : CodexComposerCommandContext(
                         hasThread: session.providerSessionID != nil, isRunning: isRunning,
                         canOpenSideChat: onOpenSideChat != nil, workspaceURL: session.workspaceURL, modelCatalog: codexCapabilities.modelCatalog,
                         modes: codexCapabilities.modes, selectedModeID: codexCapabilities.selectedModeID,
                         tokenUsage: codexUsage, skills: codexCapabilities.skills),
                     approvalWait: ComposerLook.shown.isDesign ? model.approvalWaitSend(for: session) : nil,
                     switching: switching?.read(session))
    }

    private var followUpMode: FollowUpMode { shown?.accountMove == nil ? model.followUpMode : .queue }

    private func showAccountMove() {
        accountMove.show(session.flatMap(model.shownAccountMove))
        log.write("account move: \(shown?.accountMove.map { QAEventLog.masked($0) } ?? "none")")
    }

    func signInConnector(_ id: UUID) {
        guard let center = model.connectorCenter, let record = center.record(id) else { return }
        if center.needsAccountApp(for: record) || record.needsSetupBeforeConnecting
            || (record.authorization == .token && record.status == .signInRequired) {
            onManageConnectors?(false)
        } else {
            center.reconnect(id)
        }
    }

    private func showEdit(_ editing: ConversationEditState?, isReading: Bool = false) {
        edit.show(canCancel: editing.map { $0.preparedProviderSessionID == nil }, isReading: isReading)
    }

    private func cancelEdit() {
        guard let session else { return }
        log.write("cancel edit")
        model.cancelConversationEdit(in: session)
        focus()
    }

    private func showMissingFolder() {
        guard let session, let state = shown?.missingFolder else { return missingFolder.show(nil) }
        var notice = TaskFolderMissingNotice.local(state.missing, for: session, model: model, openTask: { [weak self] next in
            guard let self, self.session?.id == session.id else { return }
            if let asked = self.continueKeyboard { WindowKeyboard.noteReveal(of: asked) }
            self.onContinueElsewhere?(next)
        }, pickFolder: { [weak self] use in
            guard let window = self?.windowHandle() else { return }
            Task {
                let folder = await WindowsFolderPicker.chooseFolder(window: window, title: L10n.string("Choose project"))
                guard let folder else { return }
                self?.continueKeyboard = WindowKeyboard.promise()
                use(folder.standardizedFileURL)
            }
        })
        for choice in [\TaskFolderMissingNotice.continueInMoved, \.continueInOrigin] {
            guard let goOn = notice[keyPath: choice] else { continue }
            notice[keyPath: choice] = { [weak self] in
                self?.continueKeyboard = WindowKeyboard.promise()
                goOn()
            }
        }
        if let archive = notice.archiveTask {
            notice.archiveTask = {
                _ = WindowKeyboard.ask(lasting: .seconds(30))
                archive()
            }
        }
        missingFolder.show(notice)
        log.write("task folder missing: \(QAEventLog.masked(state.missing.path))")
    }

    private var runningFollowUp: ComposerFollowUpOptions? {
        guard let shown, shown.isRunning, !shown.isShellMode else { return nil }
        return shown.options.followUp
    }

    private func usageDetails(_ shown: Shown) -> ContextUsageDetails? {
        let options = shown.options
        return ComposerContextSummary.make(usage: options.contextUsage, reportsContextWindow: options.reportsContextWindow).map {
            ContextUsageDetails(
                summary: $0, usage: options.contextUsage, breakdowns: options.usageBreakdowns,
                compact: compact(options, isRunning: shown.isRunning, isAttached: shown.isAttached, isEditing: shown.isEditing),
                limit: options.contextLimit, chooseLimit: { [weak self] value in self?.chooseContextLimit(value, options) })
        }
    }

    private func showUsage(_ shown: Shown) -> Bool {
        guard let usageRing, let details = usageDetails(shown) else { return false }
        usageRing.show(details)
        return true
    }

    private func redrawControls() {
        guard !chips.holdsForMenu(shown?.options) else {
            if let shown { _ = showUsage(shown) }
            return
        }
        let held = card.heldControl
        guard let shown, let session else {
            card.leading.children.clear()
            card.trailing.children.clear()
            attachments.show(policy: nil)
            card.fitTaskControls(modelLabel: nil)
            return
        }
        let options = shown.options
        let keys = shown.send.keys
        card.show(isShellMode: shown.isShellMode)
        showPrompt()
        chips.turnOffPlanMode = session.harness == .codex ? { [weak self] in self?.runCodexCommand(.planMode) } : nil
        if onShowHarnessSettings != nil { chips.manageSkills = { [weak self] in self?.manageSkills() } }
        card.leading.children.clear()
        attachments.show(policy: options.input)
        card.leading.children.append(attachments.plusButton)
        for control in chips.leading(options) { card.leading.children.append(control) }

        card.trailing.children.clear()
        usageRing = usageDetails(shown).map(ContextUsageRing.init)
        if let ring = usageRing?.button {
            chips.hold(for: ring.flyout)
            card.trailing.children.append(ring)
        }
        for control in chips.trailing(options) { card.trailing.children.append(control) }
        if let running = runningFollowUp {
            followUpButton.button.flyout = ComposerFollowUps.menu(
                policy: running.policy, returnMode: running.policy.steers ? followUpMode : .queue,
                canSteer: shown.canSteer, keys: keys) { [weak self] mode in self?.submit(mode.action) }
            chips.hold(for: followUpButton.button.flyout)
            try? ToolTipService.setToolTip(followUpButton.button, "\(L10n.string("Queue or steer")) · "
                + running.runningPlaceholder(preferred: followUpMode, keys: keys))
            try? AutomationProperties.setHelpText(followUpButton.button, running.returnHint(preferred: followUpMode, keys: keys))
            followUpButton.button.visibility = .visible
            card.trailing.children.append(followUpButton.button)
        }
        let stops = shown.isRunning || shown.isShellRunning
        let stop = L10n.string(shown.isShellRunning ? "Stop shell command" : "Stop")
        let isStopping = shown.isStopping && !shown.isShellRunning
        try? AutomationProperties.setName(stopButton, isStopping ? L10n.string("Stopping…") : stop)
        try? ToolTipService.setToolTip(stopButton, "\(stop) (Esc)")
        stopButton.visibility = stops ? .visible : .collapsed
        ComposerParts.enableStop(stopButton, !isStopping, beside: card.field)
        sendButton.visibility = stops ? .collapsed : .visible
        ComposerParts.name(sendButton, L10n.string("Send"), sending: keys)
        card.trailing.children.append(stopButton)
        card.trailing.children.append(sendButton)
        card.fitTaskControls(modelLabel: chips.modelLabel)
        card.giveKeyboard(to: held)
    }

    private func showPrompt() {
        guard let shown else { return }
        let keys = shown.send.keys, running = runningFollowUp
        let placeholder = shown.isShellMode ? L10n.string("Enter a shell command")
            : running?.runningPlaceholder(preferred: followUpMode, keys: keys) ?? shown.options.placeholder
        let hint = shown.isShellMode ? L10n.string("Shell mode. Press Escape to return to chat.")
            : running?.returnHint(preferred: followUpMode, keys: keys)
            ?? ComposerKeys.hint(sending: "Press %@ to send", with: keys)
        card.show(ComposerPrompt(placeholder: placeholder, suggestion: shown.suggestion, hint: hint))
    }

    func chooseContextLimit(_ value: String, _ options: ComposerSessionOptions) {
        guard let id = options.contextLimit?.selector.id else { return }
        choose(id, value, .providerOption)
    }

    func compact(_ options: ComposerSessionOptions, isRunning: Bool, isAttached: Bool,
                 isEditing: Bool) -> ContextUsageDetails.Compact? {
        guard let path = options.compact else { return nil }
        let reason = isRunning ? L10n.format("Available when %@ finishes this turn", options.harnessName)
            : L10n.string(isEditing ? "A message is being edited in this task." : "Available when reconnected")
        return .init(title: L10n.string("Compact session"), isAvailable: !isRunning && !isEditing && isAttached,
                     reason: reason) { [weak self] in
            guard let self, let session = self.session, let now = self.read(session.id),
                  !now.isRunning, !now.isEditing, now.isAttached else { return }
            switch path {
            case let .providerCommand(command):
                Task { await self.model.sendPersonsMessage(HarnessUserInput(text: command), to: session) }
            case .codexCommand:
                self.runCodexCommand(.compact)
            }
        }
    }

    private func showSendable(_ typed: String) {
        let held = shown?.isHeld ?? true
        let draft = sessionID.map { model.composerDrafts.tasks.draft(for: $0) }
        let carries = draft.map { !$0.attachments.isEmpty || $0.sendsComments || $0.attaching.isUnderWay } ?? false
        ComposerParts.enableSend(sendButton, sessionID != nil && !held && draft?.isCheckingFiles != true
            && (ComposerKeys.canSend(typed) || carries), beside: card.field)
        showWait(hasMessage: ComposerKeys.canSend(typed) || draft.map { !$0.attachments.isEmpty || $0.sendsComments } ?? false)
    }

    private func showWait(hasMessage: Bool) {
        let shown = shown.flatMap { $0.id == sessionID ? $0 : nil }
        card.showWait(ComposerWaitWords(shown?.approvalWait, isRunning: shown?.isRunning == true,
                                        isShellMode: shown?.isShellMode == true, hasMessage: hasMessage),
                      isWaiting: shown?.approvalWait != nil)
    }

    private var personQueue: [QueuedFollowUp] {
        (shown?.queue ?? []).filter(\.isListedInComposer)
    }

    private func redrawQueue() {
        var rows: [ComposerQueueRows.Row] = []
        if let shown, let followUp = shown.options.followUp {
            if shown.isQueuePaused, !shown.queue.isEmpty { rows.append(.paused) }
            for (index, item) in shown.queue.enumerated() where item.isListedInComposer {
                rows.append(.message(.init(
                    id: item.id.uuidString, title: ComposerQueueChip.title(of: item.draft), hasFailed: item.state == .failed,
                    isFromTask: item.isNotFromPerson,
                    chip: ComposerQueueChip.make(policy: followUp.policy, queue: shown.queue, at: index, canSend: true),
                    offers: [.moveUp, .moveDown, .retry, .sendNow, .stopAndSend, .edit, .remove])))
            }
        }
        queueRows.show(rows, of: sessionID?.uuidString, in: card.top) { [weak self] in self?.takeKeyboard() }
    }

    private func queued(_ action: ComposerQueueRows.Action, _ message: String) {
        guard let session else { return }
        if action == .resume { return model.resumeQueue(for: session) }
        guard let id = UUID(uuidString: message) else { return }
        switch action {
        case .moveUp: move(id, by: -1)
        case .moveDown: move(id, by: 1)
        case .sendNow: Task { await model.sendQueuedNow(id, for: session) }
        case .stopAndSend: Task { await model.stopAndSendQueued(id, for: session) }
        case .retry: model.retryQueued(id, for: session)
        case .edit: _ = model.editQueued(id, for: session)
        case .remove: Task { await model.removeQueued(id, for: session) }
        case .resume, .cancelEdit: break
        }
    }

    private func move(_ id: UUID, by step: Int) {
        guard let session, let index = shown?.queue.firstIndex(where: { $0.id == id }) else { return }
        model.moveQueued(id, in: session, to: index + step)
    }

    @discardableResult
    func keepTyped() -> TaskComposerDraft? { keep(card.text) }

    private func keep(_ text: String) -> TaskComposerDraft? {
        guard let sessionID, textInDraft != nil, text != textInDraft else { return nil }
        let draft = model.composerDrafts.tasks.draft(for: sessionID)
        textInDraft = text
        draft.text = text
        keyboardPlace.wasUsed()
        return draft
    }

    private func textChanged() {
        let previous = textInDraft ?? "", typed = card.text
        if let draft = keep(typed), shown?.id == sessionID, shown?.options.bashMode == true,
           draft.enterBashModeIfTyped(after: previous) {
            log.write("shell mode: on")
            return write(draft.text)
        }
        showCommands(typed)
        mentionList.update(typed)
        showSendable(typed)
    }

    private static let commandsLeftOutInHome = Set([CodexComposerCommand.rename, .status, .fork, .newChat].map(\.name))

    private func commandSource(_ typed: String? = nil) -> ComposerCommandList.Source? {
        guard let shown, !shown.isShellMode, let options = shown.options.commands else { return nil }
        let commands: [ProviderComposerCommand] = switch options.source {
        case .codexCatalog:
            commandContext(typed).map(CodexComposerCommands.catalog)?.filter {
                place != .home || !Self.commandsLeftOutInHome.contains($0.name)
            } ?? []
        case let .provider(listed):
            listed + (onShowHarnessSettings == nil ? [] : options.harnessSettingsCommands.map(\.command))
        }
        return ComposerCommandList.Source(commands: commands, isLoading: isPreparingCommands, error: options.error,
                                          neverText: options.source == .codexCatalog ? CodexComposerCommands.neverText : [])
    }

    private func commandContext(_ typed: String? = nil) -> CodexComposerCommandContext? {
        guard let sessionID, var context = shown?.codexCommands else { return nil }
        context.isGitRepository = gitFolder?.isRepository ?? false
        context.hasDraftContent = model.composerDrafts.tasks.draft(for: sessionID).editState != nil
            || TypedText.isMessage(typed ?? card.text)
        return context
    }

    private func readGitFolder(again: Bool = false) {
        guard let folder = shown?.codexCommands?.workspaceURL,
              folder != gitFolder?.url || (again && gitFolder?.isRepository == false) else { return }
        gitFolder = (folder, false)
        Task {
            let isRepository = await Task.detached(priority: .utility) {
                CodexComposerCommands.isInsideGitRepository(folder)
            }.value
            guard isRepository, gitFolder?.url == folder else { return }
            gitFolder = (folder, true)
            showCommands()
        }
    }

    private func showCommands(_ typed: String? = nil) {
        let before = commandList.query, typed = typed ?? card.text
        commandList.show(typed, source: commandSource(typed), isFocused: card.field.focusState != .unfocused)
        attachments.commandSearch.refresh()
        guard let query = commandList.query, query != before else { return }
        if before == nil {
            log.write("commands: open")
            readGitFolder(again: true)
        }
        prepareListedCommands(isOpening: before == nil)
    }

    private func prepareListedCommands(isOpening: Bool = true) {
        guard let commands = shown?.options.commands else { return }
        if (isOpening && commands.preparesWhenListOpens)
            || (commands.readsCatalogWhenTypedDetached && shown?.isAttached == false && (isOpening || listsNoCommands)) {
            prepareCommands()
        }
    }

    private var listsNoCommands: Bool {
        if case let .provider(commands)? = shown?.options.commands?.source { commands.isEmpty } else { false }
    }

    private func prepareCommands() {
        guard !isPreparingCommands, let session else { return }
        switch shown?.options.commands?.preparation {
        case .codexCommands?:
            Task { await model.prepareCodexComposerCommands(for: session) }
        case .providerSettings?:
            isPreparingCommands = true
            showCommands()
            Task {
                await prepareSettings()
                guard sessionID == session.id else { return }
                isPreparingCommands = false
                showCommands()
            }
        case nil:
            break
        }
    }

    private func startCommand() {
        guard !ComposerKeys.canSend(card.field.text) else { return }
        write("/")
        focus()
        showCommands()
    }

    private func write(_ text: String) {
        card.field.text = text
        card.field.selectionStart = Int32(text.utf16.count)
        textChanged()
    }

    private func insert(_ command: ProviderComposerCommand) {
        guard let session, let commands = shown?.options.commands else { return }
        log.write("command: \(QAEventLog.masked(command.name))")
        if let onShowHarnessSettings, let section = commands.harnessSettingsSection(for: command.invocation) {
            clearTypedCommand()
            onShowHarnessSettings(session.id, section)
            return
        }
        if commands.selection == .runCodexCommand, let context = commandContext(),
           let codexCommand = CodexComposerCommands.command(for: command, in: context) {
            clearTypedCommand()
            run(codexCommand, in: session)
            return
        }
        card.insert(command)
        textChanged()
        focus()
    }

    private func clearTypedCommand() {
        if ComposerCommands.query(in: card.field.text) != nil { write("") }
    }

    private func run(_ command: CodexComposerCommand, in session: SessionRecord) {
        switch command {
        case .model, .reasoning:
            chips.openModelMenu(atModels: command == .model)
        case let .skill(name, path):
            model.composerDrafts.tasks.draft(for: session.id).attachments.append(.skill(name: name, path: URL(filePath: path)))
            focus()
        case .rename:
            onRename?(session.id)
        case .fork:
            onBranch?(session.id, .latest)
        case .newChat:
            onBranch?(session.id, .start)
        case .sideChat:
            onOpenSideChat?()
        default:
            focus()
            runCodexCommand(command)
        }
    }

    private func manageSkills() {
        guard let sessionID else { return }
        onShowHarnessSettings?(sessionID, .skills)
    }

    private func takeSuggestion() -> Bool {
        keepTyped()
        guard let sessionID, let shown, shown.id == sessionID,
              let taken = model.composerDrafts.tasks.draft(for: sessionID).takeNextMessageSuggestion(
                  isEnabled: shown.send.suggests, isRunning: shown.isRunning) else { return false }
        log.write("suggestion: taken")
        textInDraft = taken
        ComposerCard.type(taken, in: card.field)
        textChanged()
        return true
    }

    private func enter() {
        guard keyboardPlace.takesPress else { return }
        if allowsWaitingApproval() { return }
        submit(.automatic)
        PressOnce.takes()
    }

    private func alternate() -> Bool {
        guard keyboardPlace.takesPress else { return true }
        if ComposerSendKeys.shared.choice.keys == .return, allowsWaitingApproval() { return true }
        guard let action = runningFollowUp?.alternateAction(preferred: followUpMode,
                                                             canSteer: shown?.canSteer ?? false) else { return false }
        submit(action)
        return true
    }

    private func escape() -> Bool {
        if let onEscape {
            onEscape()
            return true
        }
        if shown?.isShellRunning == true {
            stop()
            return true
        }
        guard shown?.isRunning == true else { return leaveShellMode() }
        if let sessionID, model.answerOldestApproval(in: sessionID, allowing: false) { return true }
        stop()
        return true
    }

    private func leaveShellMode() -> Bool {
        guard let sessionID, shown?.isShellMode == true,
              model.composerDrafts.tasks.draft(for: sessionID).leaveBashMode() else { return false }
        log.write("shell mode: off")
        return true
    }

    private func allowsWaitingApproval() -> Bool {
        guard let sessionID, let shown, shown.isRunning, !shown.isShellMode else { return false }
        let draft = model.composerDrafts.tasks.draft(for: sessionID)
        guard !draft.attaching.isUnderWay, ComposerKeys.answersRequest(text: card.field.text, draft: draft.submission)
        else { return false }
        return !PressOnce.takes() || model.answerOldestApproval(in: sessionID, allowing: true)
    }

    private func submit(_ action: CodexComposerAction, allowing approval: PlanLimit? = nil) {
        let text = card.text
        guard let session else {
            if ComposerKeys.canSend(text) { log.write("sent: \(QAEventLog.masked(text))") }
            card.field.text = ""
            return
        }
        let draft = model.composerDrafts.tasks.draft(for: session.id)
        if shown?.isShellMode == true { return runShellCommand(text, from: draft, in: session) }
        if draft.attachments.isEmpty, let onShowHarnessSettings,
           let section = shown?.options.commands?.harnessSettingsSection(for: text) {
            draft.clear()
            textInDraft = draft.text
            card.field.text = draft.text
            onShowHarnessSettings(session.id, section)
            return
        }
        guard !model.isHeld(session, by: TaskBlocker.holdingOffActions) else { return }
        draft.text = text
        guard let sending = model.sendDraft(of: session, action: action, allowing: approval, taken: { [weak self] in
            if let self, self.sessionID == session.id { self.onSent?() }
        }) else { return }
        let noticeAsSent = draft.notice
        textInDraft = draft.text
        if card.text != draft.text { card.put(draft.text) }
        let sent = (action == .automatic ? "sent" : "sent (\(action.rawValue))") + ": "
            + QAEventLog.masked(text.trimmingCharacters(in: .whitespacesAndNewlines))
        Task { [log] in
            await sending.value
            if let notice = draft.notice, notice != noticeAsSent {
                log.write("not \(sent): \(QAEventLog.masked(notice))")
            } else {
                log.write(sent)
            }
        }
    }

    private func runShellCommand(_ text: String, from draft: TaskComposerDraft, in session: SessionRecord) {
        let command = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty, !model.isHeld(session, by: TaskBlocker.holdingOffActions) else { return }
        draft.text = text
        if !draft.attachments.isEmpty {
            draft.notice = L10n.string("A shell command takes plain text only, so nothing was run. Remove the attachments.")
        } else if model.isShellCommandRunning(in: session) {
            draft.notice = L10n.string("A shell command is already running")
        } else {
            draft.clear()
            write(draft.text)
            onSent?()
            log.write("shell command: started")
            model.runShellCommand(command, in: session)
        }
    }

    private func stop() {
        guard let session else { return }
        if model.isShellCommandRunning(in: session) {
            log.write("shell command: stop")
            return model.stopShellCommand(in: session)
        }
        guard session.status == .running || session.status == .waitingForApproval else { return }
        log.write("stop: \(QAEventLog.masked(session.title))")
        Task { await model.stopByPress(session) }
    }

    func choose(_ id: String, _ value: String, _ apply: ComposerApplyPath) {
        guard let session, let choice = apply.choice(id: id, value: value) else { return }
        log.write("composer \(id): \(value)")
        take([choice], in: session)
    }

    private func take(_ choices: [ComposerSessionChoice], in session: SessionRecord) {
        Task {
            for choice in choices {
                switch choice {
                case let .codexModel(selection): await model.selectCodexModel(selection, for: session)
                case let .codexRunLocation(location): await model.selectCodexRunLocation(location, for: session)
                case let .providerOption(id, value): await model.setProviderOption(id, value: value, for: session)
                }
            }
        }
    }

    private func modelPickerSource() -> DesignModelPickerSource {
        var source = DesignModelPickerSource()
        source.recents = { [weak self] in
            guard let self, let session = self.session else { return [] }
            return ModelPickerCombination.recent(from: self.model.store.sessions, harness: session.harness)
        }
        source.applyRecent = { [weak self] recent, slot in
            guard let self, let session = self.session else { return false }
            self.log.write("composer model: a recent one")
            self.take(ModelPickerLayout.choices(applying: recent, menu: slot.menu, apply: slot.apply), in: session)
            return false
        }
        if let switching {
            source.switching = { [weak switching] in switching?.picker }
            source.manageHarnesses = { [weak self] in self?.onManageHarnesses?() }
        }
        guard place == .task else { return source }
        source.account = { [weak self] leave in
            guard let self, let session = self.session else { return nil }
            let account = self.model.connections.railAccount(for: session.harness, connection: session.connection)
            let choose: @MainActor () -> Void = { [weak self] in
                leave()
                self?.onChooseAccount?(session.id)
            }
            return DesignModelPickerAccount(key: session.id.uuidString, title: account.label, name: account.name,
                                            press: TaskAccountSwitch.supports(session.harness) ? choose : nil)
        }
        return source
    }

    func prepareSettings() async {
        guard let session else { return }
        switch ComposerSessionOptionsProjection.wiring(for: session.harness).settings {
        case .codexModels: await model.loadCodexModels(for: session)
        case .providerCapabilities: await model.loadProviderCapabilities(for: session)
        }
    }

    func runCodexCommand(_ command: CodexComposerCommand) {
        guard let session else { return }
        Task { await model.runCodexComposerCommand(command, in: session) }
    }
}
