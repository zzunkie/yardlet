import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class AgentComposer {
    private struct Reading: Equatable {
        var text = ""
        var files: [PersonalAgentDraftFile] = []
        var failure: PersonalAgentFailure?
        var words: String?
        var isPending = false
        var isSending = false
        var isAddingFiles = false
        var isAttaching = false
        var waitsForUploads = false
        var storageFailed = false
        var needsRecovery = false
        var isWorking = false
        var allowsFiles = false
        var send: ComposerSendKeys.Choice

        var isLocked: Bool { isSending || isPending }
    }

    let view = StackPanel()
    private let center: PersonalAgentCenter
    private let windowHandle: @MainActor () -> UInt64
    private let log: QAEventLog
    private let card = ComposerCard(metrics: .task)
    private let notice = Border()
    private let chips = StackPanel()
    private let chipRow = ScrollViewer()
    private static let veil = ThemeColor(light: .ink(0.35), dark: .ink(0.35))
    private let plus = MailParts.iconButton(ComposerParts.Glyph.plus, name: L10n.string("Add files or photos")) {}
    private let stopButton = MailParts.iconButton("\u{E978}", name: L10n.string("Stop")) {}
    private let ring = ConnectorSetupParts.ring(14)
    private let sendButton = ComposerParts.sendButton(name: L10n.string("Send message"))
    private var conversation: PersonalAgentConversation?
    private var agent: PersonalAgent?
    private var shown: Reading?
    private var textInDraft = ""
    private let typing = DraftTyping()
    private var adding: [PersonalAgentIdentity: (work: Int, task: Task<Void, Never>)] = [:]
    private lazy var attachingSign = LateSign { [weak self] _ in
        if let self, let shown { drawChips(shown) }
    }
    private var follows = 0
    private var keyboardPlace = NewPlace()

    private var draft: PersonalAgentDraft? { conversation?.draft }

    init(center: PersonalAgentCenter, windowHandle: @escaping @MainActor () -> UInt64, log: QAEventLog) {
        self.center = center
        self.windowHandle = windowHandle
        self.log = log
        notice.visibility = .collapsed
        WindowsTheme.conversationColumn(notice, top: 6, bottom: 2)
        view.children.append(notice)
        view.children.append(card.placed())

        chips.orientation = .horizontal
        chips.spacing = 6
        chipRow.horizontalScrollBarVisibility = .hidden
        chipRow.horizontalScrollMode = .enabled
        chipRow.verticalScrollBarVisibility = .disabled
        chipRow.verticalScrollMode = .disabled
        chipRow.content = chips
        chipRow.visibility = .collapsed
        card.place(chips: chipRow)

        plus.click.addHandler { [weak self] _, _ in self?.chooseFiles() }
        card.leading.children.append(plus)
        ring.verticalAlignment = .center
        stopButton.click.addHandler { [weak self] _, _ in PressOnce.act { self?.stopTurn() } }
        sendButton.click.addHandler { [weak self] _, _ in PressOnce.act { self?.send() } }
        for control in [stopButton, ring, sendButton] as [FrameworkElement] { card.trailing.children.append(control) }

        ComposerKeys.prepare(card.field, send: { [weak self] in self?.enter() })
        card.field.loaded.addHandler { [weak self] _, _ in
            if let self, self.card.emphasis == .focused, !SidebarRowSteps.holdsKeyboard(in: self.card.field),
               WindowKeyboard.mayMove(in: self.card.field) {
                self.focus()
            }
        }
        card.field.textChanged.addHandler { [weak self] _, _ in self?.typed() }
        typing.keep = { [weak self] in self?.typed() }
        card.field.paste.addHandler { [weak self] _, args in self?.paste(args) }
        card.drop.receiver = { [weak self] in self?.receiver() }
        card.drop.attaching = { [center] in center.fileTarget()?.draft.editor.attaching }
    }

    func show(_ agent: PersonalAgent?, _ conversation: PersonalAgentConversation?) {
        guard agent != self.agent || conversation !== self.conversation else { return }
        if conversation !== self.conversation {
            typed()
            textInDraft = ""
            card.field.text = ""
            card.forgetSteps()
        }
        self.agent = agent
        self.conversation = conversation
        let hint = agent.map { L10n.format("Message %@…", $0.name) } ?? L10n.string("Message your personal agent…")
        card.field.placeholderText = hint
        try? AutomationProperties.setName(card.field, hint)
        shown = nil
        follow()
    }

    func focus() {
        if card.field.focusState == .unfocused { keyboardPlace.appear() }
        _ = try? card.field.focus(.programmatic)
    }

    private func takeKeyboard() {
        if !WindowKeyboard.waits(for: view, { [weak self] in self?.takeKeyboard() }) { focus() }
    }

    func emphasize(_ emphasis: ComposerCard.Emphasis) { card.emphasis = emphasis }

    func stop() { follows += 1 }

    func follow() {
        follows += 1
        let current = follows
        let next = withObservationTracking { read() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, current == self.follows else { return }
                self.follow()
            }
        }
        if let next { draw(next) }
    }

    private func read() -> Reading? {
        guard let agent, let conversation else { return nil }
        let draft = conversation.draft
        return Reading(text: draft.editor.text, files: draft.files, failure: draft.failure, words: draft.editor.notice,
                       isPending: draft.pending != nil, isSending: draft.isSending,
                       isAddingFiles: draft.isAddingFiles, isAttaching: draft.editor.attaching.isUnderWay,
                       waitsForUploads: draft.waitsForUploads, storageFailed: draft.storageFailed,
                       needsRecovery: draft.needsRecovery,
                       isWorking: agent.capabilities.contains(.stopTurn) && center.liveStatus.isActive,
                       allowsFiles: conversation.allowsAttachments && agent.capabilities.contains(.attachments),
                       send: ComposerSendKeys.shared.choice)
    }

    private func draw(_ next: Reading) {
        guard next != shown else { return }
        let old = shown
        shown = next
        if next.text != textInDraft {
            textInDraft = next.text
            if card.text != next.text { card.put(next.text) }
        }
        if old?.send != next.send { ComposerKeys.tell(card.field, sending: "Press %@ to send", with: next.send.keys) }
        card.field.isReadOnly = next.isLocked
        ConnectorSetupParts.enable(plus, !next.isLocked && next.allowsFiles
            && next.files.count < PersonalAgentFileRules.maximumCount)
        if !next.isWorking, stopButton.focusState != .unfocused { takeKeyboard() }
        ConnectorSetupParts.show(stopButton, when: next.isWorking)
        ConnectorSetupParts.show(ring, when: next.isSending)
        sendButton.opacity = next.isPending ? 0 : 1
        sendButton.isHitTestVisible = !next.isPending
        if old?.files != next.files || old?.isLocked != next.isLocked { drawChips(next) }
        attachingSign.show(next.isAttaching)
        card.showNotice(next.words)
        drawNotice(next)
        showSendable()
    }

    private func drawChips(_ next: Reading) {
        let held = HeldChip(in: chips)
        chips.children.clear()
        for file in next.files { chips.children.append(chip(file, isLocked: next.isLocked)) }
        if attachingSign.isShown, next.isAttaching, let attaching = draft?.editor.attaching {
            chips.children.append(ComposerAttachments.chip(attaching))
        }
        ConnectorSetupParts.show(chipRow, when: chips.children.size > 0)
        if let held, !held.returns(to: chips) { takeKeyboard() }
    }

    private func chip(_ file: PersonalAgentDraftFile, isLocked: Bool) -> FrameworkElement {
        let remove: @MainActor () -> Void = { [weak self] in self?.center.removeFile(file.id) }
        let chip: FrameworkElement
        if file.isImage {
            let tile = ComposerAttachments.thumbnail(file.copy, name: file.shownName, remove: remove)
            if file.isInProgress {
                let cover = Border()
                cover.cornerRadius = ComposerParts.corners(8)
                cover.background = Self.veil.brush
                cover.isHitTestVisible = false
                let ring = ConversationStyle.spinner(size: 14)
                ring.foreground = ComposerParts.white.brush
                ring.isHitTestVisible = false
                ring.horizontalAlignment = .center
                ring.verticalAlignment = .center
                tile.children.append(cover)
                tile.children.append(ring)
            } else if file.failure != nil {
                let mark = ComposerParts.glyph(ComposerParts.Glyph.failed, size: 13, color: ComposerParts.red)
                mark.horizontalAlignment = .left
                mark.verticalAlignment = .bottom
                mark.margin = Thickness(left: 3, top: 0, right: 0, bottom: 3)
                mark.isHitTestVisible = false
                tile.children.append(mark)
            }
            chip = tile
        } else {
            let failed = file.failure != nil
            chip = ComposerAttachments.labelChip(
                file.shownName, glyph: failed ? ComposerParts.Glyph.failed : ComposerParts.Glyph.file,
                tint: failed ? ComposerParts.red : WindowsTheme.secondaryText, isBusy: file.isInProgress, remove: remove)
        }
        chip.isHitTestVisible = !isLocked
        try? AutomationProperties.setName(chip, [file.shownName, file.stateName].compactMap { $0 }.joined(separator: ", "))
        try? ToolTipService.setToolTip(chip, [file.shownName, file.stateName].compactMap { $0 }.joined(separator: " · "))
        return chip
    }

    private func drawNotice(_ next: Reading) {
        let made = makeNotice(next), held = KeptKeyboard(in: notice)
        notice.child = made
        ConnectorSetupParts.show(notice, when: made != nil)
        if let held, !held.returns(to: notice) { takeKeyboard() }
    }

    private func makeNotice(_ next: Reading) -> Border? {
        func button(_ title: String, _ action: @escaping @MainActor () -> Void) -> Button {
            ConversationStyle.grayButton(L10n.string(title), action: action)
        }
        let retryUpload = button("Retry upload") { [weak self] in self?.center.retryUploads() }
        if next.storageFailed {
            guard next.needsRecovery else {
                return AgentParts.notice(PersonalAgentFailure.draftStorage.message, buttons: [
                    button("Try again") { [weak self] in _ = self?.draft?.save() }
                ])
            }
            return AgentParts.notice(
                L10n.string("The saved draft could not be read. Keep it as a backup to start a new draft."),
                buttons: [button("Start a new draft") { [weak self] in self?.startNewDraft() }])
        }
        if let failure = next.failure {
            var buttons: [FrameworkElement] = []
            if next.isPending, !next.isSending {
                buttons = [button("Edit message") { [weak self] in self?.editMessage() },
                           button("Retry message") { [weak self] in self?.send() }]
            } else if failure == .attachmentsIncomplete, next.files.contains(where: { $0.failure != nil }), next.allowsFiles {
                buttons = [retryUpload]
            }
            return AgentParts.notice(failure.message, buttons: buttons)
        }
        if next.waitsForUploads {
            return AgentParts.notice(L10n.string("Sending when the files finish uploading…"), isWorking: true)
        }
        guard !next.isPending, let failure = next.files.lazy.compactMap(\.failure).first else { return nil }
        return AgentParts.notice(failure.message, buttons: next.allowsFiles ? [retryUpload] : [])
    }

    private func hasMessage(_ typed: String? = nil) -> Bool {
        shown?.files.isEmpty == false || ComposerKeys.canSend(typed ?? card.text)
    }

    private func showSendable(_ typed: String? = nil) {
        guard let shown else { return }
        ComposerParts.enableSend(sendButton, !shown.isLocked && !shown.isAddingFiles && !shown.isAttaching && !shown.storageFailed
                                 && hasMessage(typed), beside: card.field)
    }

    private func typed() {
        let text = card.text
        if let draft, text != textInDraft {
            textInDraft = text
            draft.editor.text = text
            keyboardPlace.wasUsed()
        }
        showSendable(text)
    }

    private func enter() {
        if keyboardPlace.takesPress { send() }
    }

    private func send(_ pressed: String? = nil) {
        typed()
        let words = pressed ?? card.text
        if let draft, let arriving = draft.editor.attaching.current {
            Task { [weak self] in
                if await arriving.settled(), self?.draft === draft { self?.send(words) }
            }
            return
        }
        guard let draft, !draft.isSending, !draft.isAddingFiles, !draft.storageFailed,
              hasMessage(words) || draft.pending != nil else { return }
        log.write("agent message: sending")
        Task { await center.send(saying: words) }
    }

    private func stopTurn() {
        Task { await center.cancelTurn() }
    }

    private func paste(_ args: TextControlPasteEventArgs?) {
        guard let attach = receiver(), let clipboard = WindowsClipboard.attachment(window: windowHandle()) else { return }
        args?.handled = true
        attach(clipboard)
    }

    private func receiver() -> ComposerDrop.Receiver? {
        guard shown?.isLocked == false, shown?.allowsFiles == true, let target = center.fileTarget() else { return nil }
        return { [weak self, center] input in
            if case let .files(urls) = input {
                self?.attach(urls, to: target)
            } else if case let .unsaved(names) = input {
                target.draft.editor.refuseAttachment(WindowsClipboard.unsavedNotice(names))
            } else if let png = input.png {
                self?.add(to: target) { await center.attachImage(to: target, encode: png) }
            }
        }
    }

    private func chooseFiles() {
        guard let target = center.fileTarget() else { return }
        Task {
            guard let urls = await WindowsFolderPicker.chooseItems(window: windowHandle(), title: L10n.string("Add files or photos"),
                                                                   folders: false) else { return }
            attach(urls, to: target)
        }
    }

    private func attach(_ urls: [URL], to target: PersonalAgentFileTarget) {
        add(to: target) { [center] in
            let sources = Self.sources(await WindowsShortcutFiles.followed(urls, toFolders: false))
            return await center.attach(sources, to: target)
        }
    }

    private func add(to target: PersonalAgentFileTarget, _ add: @escaping @MainActor () async -> Bool) {
        let editor = target.draft.editor, work = editor.attaching.begin(), agent = target.agent.id, before = adding[agent]?.task
        adding[agent] = (work, Task { [weak self] in
            await before?.value
            let isAdded = editor.attaching.holds(work) ? await add() : false
            if self?.adding[agent]?.work == work { self?.adding[agent] = nil }
            editor.attaching.end(work, succeeded: isAdded)
        })
    }

    nonisolated static func sources(_ urls: [URL]) -> [PersonalAgentFileSource] {
        urls.map { PersonalAgentFileSource(url: $0, declaredType: FileTypes.mimeType(forExtension: $0.pathExtension)) }
    }

    private func editMessage() {
        AgentParts.confirm(L10n.string("Return to editing?"),
                           L10n.string("The earlier message may already have arrived. Check the conversation before sending it again. Your text will stay here."),
                           action: L10n.string("Edit message"), over: view) { [weak self] in
            if self?.draft?.resumeEditing() == true { self?.focus() }
        }
    }

    private func startNewDraft() {
        AgentParts.confirm(L10n.string("Start a new draft?"),
                           L10n.string("The unreadable draft will be kept as a backup. The text currently in this editor will become the new draft."),
                           action: L10n.string("Start a new draft"), over: view) { [weak self] in
            if self?.draft?.recoverStorage() == true { self?.focus() }
        }
    }
}
