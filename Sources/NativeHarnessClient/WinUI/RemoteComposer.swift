import Foundation
import Observation
import UWP
import WinUI
import YardletRemote

@MainActor
final class RemoteComposer {
    let view: FrameworkElement
    var editBanner: Grid { edit.view }

    private let model: RemoteHostModel
    private let drafts: RemoteComposerDrafts
    private let log: QAEventLog
    private let card: ComposerCard
    private let chips = ComposerOptionChips()
    private let attachments: ComposerAttachments
    private let sendButton = ComposerParts.sendButton(name: L10n.string("Send"))
    private let stopButton = ComposerParts.stopButton(name: L10n.string("Stop"))
    private let followUpButton = ComposerFollowUpButton()
    private let sending = ConversationStyle.spinner(size: 14)
    private lazy var edit = ComposerEditBanner { [weak self] in self?.cancelEdit() }
    private var taskID: String?
    private var shown: Shown?
    private var usageRing: ContextUsageRing?
    private var textInDraft: String?
    private let typing = DraftTyping()
    private var shownDraftNotice: String?
    private var hostSuggestion: String??
    private var generation = 0
    private var missedChange = false
    var isPaused = false {
        didSet {
            guard !isPaused, isPaused != oldValue else { return }
            readFor = nil
            if missedChange { follow() } else if let shown { readHostComposer(shown) }
        }
    }
    private let commands: RemoteTaskCommands
    private let commandList = ComposerCommandList()
    private lazy var mentionList = ComposerMentionList(field: card.field, log: log)
    private let mentionIndex = RemoteComposerMentionIndex()
    private var readFor: (task: String, state: String)?
    private var queuedEdit: RemoteQueuedEdit? { taskID.flatMap { drafts.queuedEdits[$0] } }
    private var tasks = RemoteComposerTasks() {
        didSet { if tasks.isSending(taskID) != oldValue.isSending(taskID) { redrawControls() } }
    }
    private var isSending: Bool { tasks.isSending(taskID) }
    private var autosave: Task<Void, Never>?
    private var keyboardPlace = NewPlace()
    var mayTakeKeyboard: @MainActor () -> Bool = { true }
    private let queueRows = ComposerQueueRows()
    private let switching: RemoteHarnessSwitch

    var openStarted: @MainActor (String, _ from: String) -> Void = { _, _ in }

    var windowHandle: () -> UInt64 {
        get { attachments.windowHandle }
        set { attachments.windowHandle = newValue }
    }

    private struct Shown: Equatable {
        var taskID: String
        var harness: HarnessKind
        var harnessName: String
        var options: ComposerSessionOptions?
        var send: ComposerSendKeys.Choice
        var suggestion: String?
        var isConnected: Bool
        var isRunning: Bool
        var isStopping: Bool
        var policy: FollowUpPolicy
        var preferred: FollowUpMode
        var queued: [RemoteItem]
        var isQueuePaused: Bool
        var isEditingQueued: Bool
        var asked: Set<String>
        var isAskingToResume: Bool
        var extended: Bool
        var compact: Compact?
        var acceptsImages: Bool
        var acceptsFiles: Bool
        var hasConnectors: Bool
        var switching: RemoteHarnessSwitch.State?

        struct Compact: Equatable {
            var isAvailable: Bool
            var reason: String
        }

        var returnMode: FollowUpMode { policy.steers ? preferred : .queue }
        var acceptsAttachments: Bool { acceptsImages || acceptsFiles }
        var inputPolicy: HarnessComposerInputPolicy {
            HarnessComposerInputPolicy(harness: harness, negotiatedImageInput: acceptsImages, uploadsFiles: acceptsFiles)
        }
    }

    init(model: RemoteHostModel, drafts: RemoteComposerDrafts, harnessesHere: @escaping @MainActor () -> Set<HarnessKind>,
         log: QAEventLog) {
        self.model = model
        self.drafts = drafts
        self.log = log
        attachments = ComposerAttachments(log: log)
        switching = RemoteHarnessSwitch(model: model, drafts: drafts, harnessesHere: harnessesHere, log: log)
        commands = RemoteTaskCommands { [model] in await model.composerCommands($0) }
        let card = ComposerCard(metrics: .task)
        self.card = card
        view = card.placed()
        make()
    }

    private func make() {
        let field = card.field
        commands.onChange = { [weak self] in
            self?.showCommands()
            self?.showPlus()
        }
        field.loaded.addHandler { [weak self] _, _ in
            if let self, self.card.emphasis != .unfocused, !SidebarRowSteps.holdsKeyboard(in: self.card.field),
               self.mayTakeKeyboard(), WindowKeyboard.mayMove(in: self.card.field) {
                self.focus()
            }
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
            guard let self, let taskID = self.taskID, self.model.offersWorkspaceFiles else { return nil }
            return ComposerMentionList.Source(draft: self.drafts.draft(for: taskID), search: { [weak self] query in
                guard let self else { return WorkspaceFileSearchResult() }
                return await self.mentionIndex.search(query, model: self.model, taskID: taskID)
            })
        }
        attachments.removeMention = { [weak self] match in
            guard let self, let taskID = self.taskID else { return }
            self.drafts.draft(for: taskID).hostMentions.removeAll { $0.id == match.id }
        }
        attachments.hasDraft = { [weak self] in self.map { ComposerKeys.canSend($0.card.field.text) } ?? false }
        attachments.onLeave = { [weak self] in self?.takeKeyboard() }
        attachments.commandSearch.source = { [weak self] in self?.commandSource }
        attachments.commandSearch.prepare = { [weak self] in self?.readCommands() }
        attachments.commandSearch.choose = { [weak self] in self?.insert($0) }
        attachments.onStartCommand = { [weak self] in
            guard let self, !ComposerKeys.canSend(self.card.field.text) else { return }
            self.write("/")
            self.focus()
            self.showCommands()
        }
        attachments.connectorList.source = { [weak self] in
            self?.taskID.flatMap { self?.model.composerStates[$0]?.connectorList }
        }
        attachments.connectorList.onSwitch = { [weak self] id, on in
            self?.setConnector(id, on: on)
        }
        field.paste.addHandler { [weak self] _, args in self?.attachments.paste(args) }
        attachments.takeDrops(on: card)
        card.place(chips: attachments.chipRow)
        attachments.offersFolders = false
        attachments.target = { [weak self] in
            guard let self, let taskID = self.taskID, let shown = self.shown, shown.taskID == taskID,
                  shown.acceptsAttachments else { return nil }
            let draft = self.drafts.draft(for: taskID)
            let isEditing = self.queuedEdit != nil || self.drafts.edits[taskID] != nil
            return !isEditing || !draft.attachments.isEmpty ? (draft, shown.inputPolicy) : nil
        }
        attachments.refusal = { [weak self] in
            guard let self, let taskID = self.taskID,
                  self.queuedEdit != nil || self.drafts.edits[taskID] != nil else { return nil }
            return (self.drafts.draft(for: taskID), RemoteMessageEdit.onlyWords)
        }
        let lists: ComposerKeys.Lists = { [weak self] key, otherwise in
            guard let self else { return false }
            self.textChanged()
            return self.commandList.take(key) || self.mentionList.take(key, otherwise: otherwise)
        }
        ComposerKeys.prepare(field, list: lists,
                             suggestion: { [weak self] in self?.takeSuggestion() ?? false },
                             send: { [weak self] in self?.enter() },
                             alternate: { [weak self] in self?.alternate() ?? false },
                             escape: { [weak self] in self?.escape() ?? false })
        sendButton.click.addHandler { [weak self] _, _ in PressOnce.act { self?.send(nil) } }
        stopButton.click.addHandler { [weak self] _, _ in PressOnce.act { self?.stop() } }
        try? ToolTipService.setToolTip(stopButton, "\(L10n.string("Stop")) (Esc)")
        stopButton.visibility = .collapsed
        sending.margin = Thickness(left: 4, top: 0, right: 4, bottom: 0)
        chips.redraw = { [weak self] in self?.redrawControls() }
        chips.place = .task
        chips.host = { [weak self] in self?.card.view }
        chips.relabeled = { [weak self] in self?.card.fitFooter() }
        queueRows.act = { [weak self] action, message in self?.queued(action, message) }
        chips.choose = { [weak self] id, value, apply in self?.choose(id, value, apply) }
        chips.prepareModels = { [weak self] hasChoices in
            guard let self, let taskID = self.taskID else { return }
            await self.model.readTaskSettings(taskID, prepare: !hasChoices, modelsOnly: true)
        }
        chips.prepare = { [weak self] in await self?.prepare() }
        connectSwitching()
    }

    private func connectSwitching() {
        card.place(belowLimit: switching.header.view)
        chips.modelSource.switching = { [weak switching] in switching?.picker }
        switching.header.field = { [weak self] in self?.card.field }
        switching.say = { [weak self] words in
            guard let self, !self.chips.hasOpenMenu, ScreenReader.isInFront(self.card.field) else { return }
            ScreenReader.say(words, from: self.card.field)
        }
    }

    func show(_ taskID: String?) {
        guard taskID != self.taskID else { return }
        leaveTask()
        if taskID == nil {
            autosave?.cancel()
            autosave = nil
        }
        self.taskID = taskID
        shown = nil
        shownDraftNotice = nil
        hostSuggestion = .none
        commands.show(taskID)
        readFor = nil
        textInDraft = nil
        card.showNotice(nil)
        follow()
        chips.forgetKeyboard()
    }

    func leaveTask() {
        keepTyped()
        attachments.leaveCommands()
        if let taskID, textInDraft != nil { card.rememberSelection(in: drafts.draft(for: taskID)) }
        drafts.save()
        if chips.leaveTask() { redrawControls() }
    }

    func emphasize(_ emphasis: ComposerCard.Emphasis) { card.emphasis = emphasis }

    var hasKeyboard: Bool { card.field.focusState != .unfocused }

    func focus() {
        if card.field.focusState == .unfocused { keyboardPlace.appear() }
        _ = try? card.field.focus(.programmatic)
    }

    func takeKeyboard() {
        guard !WindowKeyboard.waits(for: card.field, { [weak self] in self?.takeKeyboard() }) else { return }
        keyboardPlace.appear()
        _ = try? card.field.focus(.programmatic)
    }

    private func follow() {
        generation += 1
        missedChange = false
        let current = generation
        guard let taskID else {
            edit.show(canCancel: nil)
            attachments.redraw([])
            switching.show(nil, of: nil)
            redrawControls()
            redrawQueue()
            return
        }
        let draft = drafts.draft(for: taskID)
        if let edit = queuedEdit, edit.hasLostItem(in: model.conversations[taskID], isConnected: model.isConnected) {
            log.write("remote queued edit: its message has gone")
            keepTyped()
            drafts.queuedEdits[taskID] = nil
            edit.leaveLostItem(in: draft)
        }
        let (state, text, notice, carried, mentions, editing, fromHost, suggested) = withObservationTracking {
            _ = model.conversations[taskID]?.isLoaded
            return (read(taskID), draft.text, draft.notice, draft.attachments, draft.hostMentions, drafts.edits[taskID],
             model.composerStates[taskID]?.notice, model.composerStates[taskID]?.nextMessageSuggestion)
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
        let standing = tasks.notice(fromHost: fromHost, for: taskID, over: notice)
        if standing != notice { draft.notice = standing }
        if notice != shownDraftNotice {
            shownDraftNotice = notice
            card.showNotice(notice)
            if let notice, !notice.isEmpty { log.write("remote notice: \(QAEventLog.masked(notice))") }
        }
        attachments.redraw(carried, mentions: mentions)
        edit.show(canCancel: editing == nil ? nil : true)
        if hostSuggestion != .some(suggested) {
            hostSuggestion = .some(suggested)
            draft.nextMessageSuggestion = draft.text.isEmpty ? suggested : nil
        }
        let previous = shown
        shown = state
        if state.isRunning, previous?.isRunning == false { draft.nextMessageSuggestion = nil }
        var before = previous
        before?.suggestion = state.suggestion
        if previous?.switching != state.switching || previous?.taskID != state.taskID {
            switching.show(state.switching, of: state.taskID)
            chips.showInPicker(state.options)
            if (previous?.switching == nil) == (state.switching == nil) { before?.switching = state.switching }
        }
        if let options = state.options, let own = before?.options { before?.options = own.withUsage(of: options) }
        if before != state || (previous?.options != state.options && !showUsage(state)) {
            redrawControls()
        } else if previous?.suggestion != state.suggestion {
            showPrompt()
        }
        if previous?.queued != state.queued || previous?.isQueuePaused != state.isQueuePaused
            || previous?.extended != state.extended || previous?.policy != state.policy
            || previous?.isConnected != state.isConnected || previous?.isEditingQueued != state.isEditingQueued
            || previous?.asked != state.asked || previous?.isAskingToResume != state.isAskingToResume {
            redrawQueue()
        }
        readHostComposer(state)
        showSendable()
    }

    private func read(_ taskID: String) -> Shown {
        let task = model.task(taskID)
        let harness = HarnessKind(rawValue: task?.harness ?? HarnessKind.claudeCode.rawValue)
        let state = model.composerStates[taskID], isRunning = task?.running == true
        return Shown(
            taskID: taskID, harness: harness, harnessName: task?.harnessName ?? model.name,
            options: model.railComposerOptions(taskID), send: ComposerSendKeys.shared.choice,
            suggestion: drafts.draft(for: taskID).shownNextMessageSuggestion(isEnabled: true, isRunning: isRunning),
            isConnected: model.looksConnected, isRunning: isRunning,
            isStopping: isRunning && model.presses.isStopping(RemoteSidebarMirror.sessionID(for: taskID)),
            policy: model.followUpPolicy(taskID), preferred: model.preferredFollowUp,
            queued: model.conversations[taskID]?.queued ?? [], isQueuePaused: state?.queuePaused == true,
            isEditingQueued: drafts.queuedEdits[taskID] != nil,
            asked: Set((model.conversations[taskID]?.queued ?? []).map(\.id).filter { model.isAskingQueue(taskID, itemID: $0) }),
            isAskingToResume: model.isAskingQueue(taskID, itemID: nil),
            extended: model.composerExtensions,
            compact: model.compactOffer(taskID).map { Shown.Compact(isAvailable: $0.isAvailable, reason: $0.unavailableReason) },
            acceptsImages: task?.acceptsImages == true, acceptsFiles: task?.acceptsFiles == true,
            hasConnectors: state?.connectors != nil, switching: switching.read(taskID))
    }

    private func readHostComposer(_ shown: Shown) {
        let task = model.composerCommandsKey(shown.taskID)
        let state = "\(shown.isRunning)|\(shown.queued.map(\.id).joined(separator: ","))"
        guard readFor?.task != task || readFor?.state != state else { return }
        let readsCommands = readFor?.task != task
        readFor = (task, state)
        let taskID = shown.taskID
        Task { [weak self] in
            guard let self else { return }
            if readsCommands, self.taskID == taskID { await self.commands.read() }
            _ = await self.model.readComposerState(taskID)
        }
    }

    private var placeholder: String {
        guard let shown else { return L10n.string("Choose a task") }
        guard shown.isConnected else { return L10n.format("Waiting for %@…", model.name) }
        if shown.isRunning { return shown.policy.runningPlaceholder(preferred: shown.preferred, keys: shown.send.keys) }
        return L10n.format("Ask %@…", shown.harnessName)
    }

    private func showPrompt() {
        var prompt = ComposerPrompt(placeholder: placeholder, suggestion: shown?.suggestion)
        if let shown {
            prompt.hint = shown.isRunning ? shown.policy.returnHint(preferred: shown.preferred, keys: shown.send.keys)
                : ComposerKeys.hint(sending: "Press %@ to send", with: shown.send.keys)
        }
        card.show(prompt)
    }

    private func usageDetails(_ shown: Shown) -> ContextUsageDetails? {
        guard let options = shown.options, let taskID else { return nil }
        return ComposerContextSummary.make(usage: options.contextUsage, reportsContextWindow: options.reportsContextWindow).map {
            ContextUsageDetails(summary: $0, usage: options.contextUsage, breakdowns: options.usageBreakdowns,
                                compact: compact(shown, taskID: taskID))
        }
    }

    private func showUsage(_ shown: Shown) -> Bool {
        guard let usageRing, let details = usageDetails(shown) else { return false }
        usageRing.show(details)
        return true
    }

    private func redrawControls() {
        guard !chips.holdsForMenu(shown?.isConnected == true ? shown?.options : nil) else {
            if let shown { _ = showUsage(shown) }
            return
        }
        let held = card.heldControl
        showPrompt()
        card.leading.children.clear()
        card.trailing.children.clear()
        guard let shown, let taskID else {
            attachments.show(policy: nil)
            card.fitTaskControls(modelLabel: nil)
            return
        }
        let options = shown.options
        usageRing = usageDetails(shown).map(ContextUsageRing.init)
        if options?.mode == .planIndicator {
            chips.turnOffPlanMode = { [weak self] in self?.run("plan-mode") }
        } else {
            chips.turnOffPlanMode = nil
        }
        attachments.show(policy: shown.inputPolicy)
        showPlus()
        attachments.plusButton.isEnabled = shown.isConnected
        card.leading.children.append(attachments.plusButton)
        if let options {
            for control in chips.leading(options) {
                (control as? Control)?.isEnabled = shown.isConnected
                card.leading.children.append(control)
            }
            if let ring = usageRing?.button {
                chips.hold(for: ring.flyout)
                card.trailing.children.append(ring)
            }
            for control in chips.trailing(options) {
                (control as? Control)?.isEnabled = shown.isConnected
                card.trailing.children.append(control)
            }
        }
        if isSending { card.trailing.children.append(sending) }
        if shown.isRunning {
            var pause: (title: String, action: @MainActor () -> Void)?
            if shown.extended, !shown.queued.isEmpty {
                let resumes = shown.isQueuePaused
                pause = (resumes ? L10n.string("Resume") : L10n.string("Pause"),
                         { [weak self] in self?.act(resumes ? "resume" : "pause") })
            }
            followUpButton.button.flyout = ComposerFollowUps.menu(
                policy: shown.policy, returnMode: shown.returnMode, canSteer: true, keys: shown.send.keys, pause: pause
            ) { [weak self] mode in self?.send(mode) }
            chips.hold(for: followUpButton.button.flyout)
            try? ToolTipService.setToolTip(followUpButton.button, "\(L10n.string("Queue or steer")) · "
                + shown.policy.runningPlaceholder(preferred: shown.preferred, keys: shown.send.keys))
            try? AutomationProperties.setHelpText(followUpButton.button, shown.policy.returnHint(preferred: shown.preferred,
                                                                                                keys: shown.send.keys))
            followUpButton.button.visibility = .visible
            card.trailing.children.append(followUpButton.button)
        }
        followUpButton.show(count: shown.queued.count)
        stopButton.visibility = shown.isRunning ? .visible : .collapsed
        try? AutomationProperties.setName(stopButton, L10n.string(shown.isStopping ? "Stopping…" : "Stop"))
        ComposerParts.enableStop(stopButton, shown.isConnected && !shown.isStopping, beside: card.field)
        sendButton.visibility = shown.isRunning ? .collapsed : .visible
        ComposerParts.name(sendButton, L10n.string("Send"), sending: shown.send.keys)
        card.trailing.children.append(stopButton)
        card.trailing.children.append(sendButton)
        card.fitTaskControls(modelLabel: options?.model == nil ? nil : chips.modelLabel)
        showSendable()
        card.giveKeyboard(to: held)
    }

    private func compact(_ shown: Shown, taskID: String) -> ContextUsageDetails.Compact? {
        guard let offer = shown.compact else { return nil }
        return .init(title: L10n.string("Compact session"), isAvailable: offer.isAvailable, reason: offer.reason) { [weak self] in
            self?.log.write("remote compact")
            self?.model.compact(taskID)
        }
    }

    private func hasMessage(_ typed: String) -> Bool {
        guard let taskID else { return false }
        let draft = drafts.draft(for: taskID)
        return ComposerKeys.canSend(typed) || !draft.attachments.isEmpty || !draft.hostMentions.isEmpty
    }

    private func canSend(_ typed: String? = nil) -> Bool {
        guard shown?.isConnected == true, !isSending else { return false }
        let typed = typed ?? card.text
        return queuedEdit == nil ? hasMessage(typed) : canSaveQueued(typed)
    }

    private func canSaveQueued(_ typed: String) -> Bool {
        guard let taskID else { return false }
        return ComposerKeys.canSend(typed) && drafts.draft(for: taskID).attachments.isEmpty
    }

    private func showSendable(_ typed: String? = nil) {
        ComposerParts.enableSend(sendButton, canSend(typed), beside: card.field)
    }

    private func redrawQueue() {
        var rows: [ComposerQueueRows.Row] = []
        if let shown {
            if queuedEdit != nil { rows.append(.editing) }
            if shown.isQueuePaused { rows.append(shown.isAskingToResume ? .resuming : .paused) }
            for (index, item) in shown.queued.enumerated() {
                let row = RemoteQueuedRow(item, at: index, of: shown.queued.count, policy: shown.policy, extended: shown.extended)
                var offers: Set<ComposerQueueRows.Action> = [.moveUp, .moveDown]
                if row.retries { offers.insert(.retry) }
                if row.sendsNow { offers.insert(.sendNow) }
                if row.stopsAndSends { offers.insert(.stopAndSend) }
                if row.edits { offers.insert(.edit) }
                if row.removes { offers.insert(.remove) }
                rows.append(.message(.init(id: item.id, title: item.text ?? "", hasFailed: row.failed, chip: row.chip,
                                           offers: offers,
                                           isConnected: shown.isConnected && !shown.asked.contains(item.id))))
            }
        }
        queueRows.show(rows, of: taskID, in: card.top) { [weak self] in self?.takeKeyboard() }
    }

    private func queued(_ action: ComposerQueueRows.Action, _ itemID: String) {
        switch action {
        case .moveUp: act("moveUp", itemID: itemID)
        case .moveDown: act("moveDown", itemID: itemID)
        case .retry: act("retry", itemID: itemID)
        case .sendNow: queued(itemID, .sendNow)
        case .stopAndSend: queued(itemID, .stopAndSend)
        case .edit: beginQueueEdit(itemID)
        case .remove: queued(itemID, .remove)
        case .resume: act("resume")
        case .cancelEdit: cancelQueueEdit()
        }
    }

    private func queued(_ itemID: String, _ action: RemoteQueuedAction) {
        guard let taskID else { return }
        log.write("remote queued \(action.rawValue)")
        model.askQueue(taskID, itemID: itemID) { [weak model] in
            await model?.perform(.actOnQueued(taskID: taskID, itemID: itemID, action: action)) == true
        }
    }

    private func showPlus() {
        let offers = shown.map { $0.acceptsAttachments || $0.hasConnectors || commands.listed?.isEmpty == false } == true
        attachments.plusButton.visibility = offers ? .visible : .collapsed
    }

    private func setConnector(_ id: UUID, on: Bool) -> Task<Void, Never>? {
        guard let taskID else { return nil }
        log.write("remote composer connector")
        return Task { [model] in
            _ = await model.actOnComposer(taskID, action: "connector", itemID: id.uuidString, value: on ? "on" : "off")
        }
    }

    private func act(_ action: String, itemID: String? = nil, value: String? = nil) {
        guard let taskID else { return }
        log.write("remote composer \(action)")
        model.askQueue(taskID, itemID: itemID) { [weak model] in
            await model?.actOnComposer(taskID, action: action, itemID: itemID, value: value) != nil
        }
    }

    private func beginQueueEdit(_ itemID: String) {
        guard queuedEdit?.itemID != itemID else { return focus() }
        guard let taskID, let item = shown?.queued.first(where: { $0.id == itemID }),
              let edit = RemoteQueuedEdit.begin(item, unless: drafts.edits[taskID], or: queuedEdit,
                                                in: drafts.draft(for: taskID)) else { return }
        drafts.queuedEdits[taskID] = edit
        redrawQueue()
        focus()
    }

    private func cancelQueueEdit() {
        guard let taskID, let edit = drafts.queuedEdits.removeValue(forKey: taskID) else { return }
        edit.cancel(in: drafts.draft(for: taskID))
        redrawQueue()
    }

    @discardableResult
    private func keepTyped() -> Bool { keep(card.text) }

    private func keep(_ text: String) -> Bool {
        guard let taskID, textInDraft != nil, text != textInDraft else { return false }
        textInDraft = text
        drafts.draft(for: taskID).text = text
        keyboardPlace.wasUsed()
        return true
    }

    private func textChanged() {
        let typed = card.text
        if keep(typed) {
            autosave?.cancel()
            autosave = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.drafts.save()
            }
        }
        showCommands(typed)
        mentionList.update(typed)
        showSendable(typed)
    }

    private func takeSuggestion() -> Bool {
        keepTyped()
        guard let taskID, let shown, shown.taskID == taskID,
              let taken = drafts.draft(for: taskID).takeNextMessageSuggestion(isEnabled: true, isRunning: shown.isRunning)
        else { return false }
        log.write("remote suggestion: taken")
        ComposerCard.type(taken, in: card.field)
        textChanged()
        return true
    }

    private func enter() {
        guard keyboardPlace.takesPress else { return }
        send(nil)
    }

    private func alternate() -> Bool {
        guard keyboardPlace.takesPress else { return true }
        guard let shown, shown.isRunning, shown.policy.steers else { return false }
        send(shown.preferred.other)
        return true
    }

    private func escape() -> Bool {
        guard shown?.isRunning == true, shown?.isConnected == true else { return false }
        stop()
        return true
    }

    private func stop() {
        guard let taskID else { return }
        log.write("remote stop")
        model.stopTurn(taskID)
    }

    private func send(_ mode: FollowUpMode?) {
        guard let taskID, let shown else { return }
        let draft = drafts.draft(for: taskID)
        settle(draft)
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let arriving = draft.attaching.current else {
            guard canSend() else { return }
            return send(text, mode, from: draft, to: shown)
        }
        guard shown.isConnected, !isSending else { return }
        let editing = drafts.edits[taskID], editingQueued = queuedEdit
        draft.startSending(text)
        tasks.begin(taskID)
        Task { [weak self] in
            let isAttached = await arriving.settled()
            guard let self else { return }
            tasks.end(taskID)
            guard isAttached, drafts.edits[taskID] == editing, drafts.queuedEdits[taskID] == editingQueued,
                  !text.isEmpty || !draft.attachments.isEmpty || !draft.hostMentions.isEmpty else { return }
            send(text, mode, from: draft, to: shown)
        }
    }

    private func send(_ text: String, _ mode: FollowUpMode?, from draft: TaskComposerDraft, to shown: Shown) {
        let taskID = shown.taskID
        guard draft.attachments.isEmpty || (drafts.edits[taskID] == nil && drafts.queuedEdits[taskID] == nil) else {
            return draft.refuseAttachment(RemoteMessageEdit.onlyWords)
        }
        if draft.text.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft.startSending(text) }
        if let queuedEdit = drafts.queuedEdits[taskID] {
            let mentions = draft.hostMentions
            let value = RemoteComposerMentionIndex.message(text, mentions: mentions)
            log.write("remote queued edit: \(QAEventLog.masked(text))")
            tasks.begin(taskID)
            drafts.queuedEdits[taskID]?.isSending = true
            Task { [weak self, model, drafts] in
                let state = await model.actOnComposer(taskID, action: "edit", itemID: queuedEdit.itemID, value: value)
                defer { self?.tasks.end(taskID) }
                drafts.queuedEdits[taskID]?.isSending = false
                guard let state else {
                    Self.keepRefusal(of: model, in: draft, isShown: self?.taskID == taskID)
                    return
                }
                model.composerStates[taskID] = state
                guard drafts.queuedEdits[taskID]?.itemID == queuedEdit.itemID else { return }
                drafts.queuedEdits[taskID] = nil
                queuedEdit.finish(sent: text, mentions: mentions, in: draft)
                if self?.taskID == taskID { self?.settle(draft) }
            }
            return
        }
        if let editing = drafts.edits[taskID] { return sendEdit(editing, text: text, taskID: taskID) }
        if draft.attachments.isEmpty, draft.hostMentions.isEmpty, let command = typedCommand(text) {
            log.write("remote command: \(QAEventLog.masked(command.name))")
            tasks.begin(taskID)
            Task { [weak self, model] in
                let ran = await model.runComposerCommand(taskID, name: command.name, arguments: command.arguments) {
                    self?.openStarted($0, taskID)
                }
                defer { self?.tasks.end(taskID) }
                guard ran else {
                    Self.keepRefusal(of: model, in: draft, isShown: self?.taskID == taskID)
                    return
                }
                draft.text = draft.unsentText()
                draft.notice = nil
                if self?.taskID == taskID { self?.settle(draft) }
            }
            return
        }
        let attachments = draft.attachments
        let hostMentions = draft.hostMentions
        let messageID = draft.messageID(for: text)
        let message = RemoteComposerMentionIndex.message(text, mentions: hostMentions)
        let followUp = mode.flatMap { RemoteFollowUpMode(rawValue: $0.rawValue) }
        let acceptsImages = shown.acceptsImages, acceptsFiles = shown.acceptsFiles
        log.write("remote sent" + (followUp.map { " (\($0.rawValue))" } ?? "") + ": \(QAEventLog.masked(text))")
        tasks.begin(taskID)
        let sending = RemoteFileSending(draft: draft, messageID: messageID) { [weak self] in
            guard let self else { return false }
            return attachments.isEmpty || (self.taskID == taskID && !self.isPaused)
        }
        Task { [weak self, model] in
            guard let parts = await RemoteAttachments.prepare(attachments, for: model, acceptsImages: acceptsImages,
                                                              acceptsFiles: acceptsFiles, telling: draft,
                                                              sending: sending) else {
                self?.tasks.end(taskID)
                if self?.taskID != taskID, draft.attachmentNotice == nil { Self.keepRefusal(of: model, in: draft, isShown: false) }
                return
            }
            let sent = await model.sendMessage(.sendMessage(
                taskID: taskID, text: message, images: parts.images, followUp: followUp, files: parts.files,
                clientMessageID: messageID), press: sending.press) { sending.goesOnAfterLoss }
            defer { self?.tasks.end(taskID) }
            guard sent else {
                if !attachments.isEmpty, sending.tellUnanswered(by: model) { return }
                Self.keepRefusal(of: model, in: draft, isShown: self?.taskID == taskID)
                return
            }
            draft.text = draft.unsentText()
            if self?.taskID == taskID { self?.settle(draft) }
            draft.attachments.removeAll { attachments.contains($0) }
            draft.hostMentions.removeAll { hostMentions.contains($0) }
            draft.notice = nil
            RemoteAttachments.discard(attachments)
        }
    }

    private static func keepRefusal(of model: RemoteHostModel, in draft: TaskComposerDraft, isShown: Bool) {
        draft.notice = model.refusalForDraft
        if !isShown, draft.notice != nil { model.commandError = nil }
    }

    private func settle(_ draft: TaskComposerDraft) {
        let text = card.settle(draft.text, after: textInDraft)
        textInDraft = text
        if draft.text != text { draft.text = text }
    }

    private func sendEdit(_ edit: RemoteMessageEdit, text: String, taskID: String) {
        let draft = drafts.draft(for: taskID)
        let mentions = draft.hostMentions
        let message = RemoteComposerMentionIndex.message(text, mentions: mentions)
        guard !message.isEmpty else { return }
        log.write("remote edited: \(QAEventLog.masked(text))")
        tasks.begin(taskID)
        Task { [weak self, model, drafts] in
            let taken = await model.editMessage(taskID, turnID: edit.turnID, text: message)
            defer { self?.tasks.end(taskID) }
            guard taken else {
                Self.keepRefusal(of: model, in: draft, isShown: self?.taskID == taskID)
                return
            }
            guard drafts.edits[taskID] == edit else { return }
            drafts.edits[taskID] = nil
            edit.finish(sent: text, mentions: mentions, in: draft)
            if self?.taskID == taskID { self?.settle(draft) }
        }
    }

    private func cancelEdit() {
        guard let taskID, let editing = drafts.edits[taskID] else { return }
        log.write("remote cancel edit")
        editing.cancel(in: drafts.draft(for: taskID))
        drafts.edits[taskID] = nil
        focus()
    }

    private var commandSource: ComposerCommandList.Source? {
        guard commands.listed?.isEmpty == false else { return nil }
        return ComposerCommandList.Source(commands: commands.rows)
    }

    private func showCommands(_ typed: String? = nil) {
        let wasOpen = commandList.query != nil
        commandList.show(typed ?? card.text, source: commandSource, isFocused: card.field.focusState != .unfocused)
        attachments.commandSearch.refresh()
        if !wasOpen, commandList.query != nil { readCommands() }
    }

    private func readCommands() {
        Task { [commands] in await commands.read() }
    }

    private func write(_ text: String) {
        card.field.text = text
        card.field.selectionStart = Int32(text.utf16.count)
        textChanged()
    }

    private func insert(_ command: ProviderComposerCommand) {
        guard let remote = commands.listed?.first(where: { $0.name == command.name }) else { return }
        guard remote.runs == true else {
            card.insert(command)
            textChanged()
            focus()
            return
        }
        guard !isSending else { return WindowsBeep.refuse() }
        if ComposerCommands.query(in: card.field.text) != nil { write("") }
        focus()
        run(remote.name)
    }

    private func typedCommand(_ text: String) -> (name: String, arguments: String?)? {
        guard text.hasPrefix("/"), let commands = commands.listed else { return nil }
        let first = text.prefix { !$0.isWhitespace }
        let name = String(first.dropFirst())
        guard commands.contains(where: { $0.name == name }) else { return nil }
        let rest = text.dropFirst(first.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return (name, rest.isEmpty ? nil : rest)
    }

    private func run(_ name: String) {
        guard let taskID, !isSending else { return }
        log.write("remote command: \(QAEventLog.masked(name))")
        tasks.begin(taskID)
        Task { [weak self, model] in
            _ = await model.runComposerCommand(taskID, name: name, arguments: nil) { self?.openStarted($0, taskID) }
            self?.tasks.end(taskID)
        }
    }

    private func choose(_ id: String, _ value: String, _ apply: ComposerApplyPath) {
        guard let taskID, let choice = apply.choice(id: id, value: value) else { return }
        log.write("remote composer \(id): \(value)")
        model.chooseTaskSetting(taskID, choice)
    }

    private func prepare() async {
        guard let taskID else { return }
        await model.readTaskSettings(taskID, prepare: true)
    }
}
