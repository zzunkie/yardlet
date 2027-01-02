import Foundation
import Observation

@MainActor
@Observable
final class TaskComposerDraft {
    var text = "" {
        didSet {
            if savedSelection != nil, !text.utf16.elementsEqual(oldValue.utf16) { savedSelection = nil }
            guard text != oldValue else { return }
            leaving.textChanged(to: text)
            if leaving.words == nil { unanswered = nil }
            if !text.isEmpty { nextMessageSuggestion = nil }
            onChange?()
        }
    }
    var hostMentions: [WorkspaceFileMatch] = [] {
        didSet {
            guard hostMentions != oldValue else { return }
            if leaving.words == nil || !oldValue.allSatisfy(hostMentions.contains) { unanswered = nil }
        }
    }
    var attachments: [CodexUserInput] = [] {
        didSet {
            guard attachments != oldValue else { return }
            if leaving.words == nil || !oldValue.allSatisfy(attachments.contains) { unanswered = nil }
            onChange?()
        }
    }
    var notice: String?
    @ObservationIgnored var attachmentNotice: String?
    let attaching = WorkUnderWay()
    var blockedAction: CodexComposerAction?
    private(set) var isCheckingFiles = false
    private(set) var isReadingEdit = false
    private(set) var isStartingTask = false
    @ObservationIgnored private var startNumber = 0
    @ObservationIgnored var startChoices: RemoteStartChoices?
    var editState: ConversationEditState? { didSet { if editState != oldValue { onChange?() } } }
    var isBashMode = false { didSet { if isBashMode != oldValue { onChange?() } } }
    var diffComments: [DiffComment] = [] { didSet { if diffComments != oldValue { onChange?() } } }
    var browserComments: [BrowserComment] = [] { didSet { if browserComments != oldValue { onChange?() } } }
    var nextMessageSuggestion: String?
    var plannedSwitch: HarnessKind? {
        didSet {
            guard plannedSwitch != oldValue else { return }
            plannedSwitchID = UUID()
            if plannedSwitchFailed { onChange?() }
        }
    }
    @ObservationIgnored var plannedSwitchID = UUID()
    var startsPlannedSwitch = false
    @ObservationIgnored var plannedSwitchPermit: HarnessSwitchPermit?
    @ObservationIgnored var settlesSwitch = false
    var plannedSwitchFailed = false { didSet { if plannedSwitchFailed != oldValue { onChange?() } } }
    @ObservationIgnored var untakenSwitchSend: String?
    @ObservationIgnored var dropsFailedSwitch: Bool?

    func clearPlannedSwitch() {
        plannedSwitchFailed = false
        plannedSwitch = nil
        plannedSwitchPermit = nil
    }
    var switchMode: HarnessSwitchContextMode?
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var commentEdits: [UUID: String] = [:]
    @ObservationIgnored private var savedSelection: NSRange?
    @ObservationIgnored private var leaving = SentWords()
    @ObservationIgnored private var unanswered: Unanswered?

    private struct Unanswered {
        let id = UUID().uuidString
        let words: String
        let attachments: [CodexUserInput]
        let mentions: [WorkspaceFileMatch]
        let choices: [String]
    }

    func messageID(for words: String? = nil, with choices: [String] = []) -> String {
        let words = words ?? typedWords
        if let unanswered, unanswered.words == words, unanswered.choices == choices, unanswered.attachments == attachments,
           unanswered.mentions == hostMentions { return unanswered.id }
        let message = Unanswered(words: words, attachments: attachments, mentions: hostMentions, choices: choices)
        unanswered = message
        return message.id
    }

    private var typedWords: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var wordsOfPress: String { leaving.words ?? typedWords }

    func startSending(_ words: String) { leaving.begin(words, in: text) }

    func unsentText() -> String { leaving.rest(of: text) }

    func awaitsAnswer(to messageID: String) -> Bool { unanswered?.id == messageID }

    func holdsOnly(_ messageID: String) -> Bool {
        guard let unanswered, unanswered.id == messageID else { return false }
        return unanswered.words == typedWords && unanswered.attachments == attachments && unanswered.mentions == hostMentions
    }

    func beginStart() -> Int {
        isStartingTask = true
        startNumber += 1
        return startNumber
    }

    func isLatestStart(_ number: Int) -> Bool { startNumber == number }

    func endStart(_ number: Int) {
        if isLatestStart(number) { isStartingTask = false }
    }

    var selection: Range<String.Index>? {
        savedSelection.flatMap { Range($0, in: text) }
    }

    func rememberSelection(_ range: NSRange, in value: String) {
        guard value.utf16.elementsEqual(text.utf16), Range(range, in: text) != nil else { return }
        savedSelection = range
    }

    var snapshot: TaskDraftSnapshot {
        TaskDraftSnapshot(text: text, attachments: attachments, editState: editState, isBashMode: isBashMode ? true : nil,
                          diffComments: diffComments.isEmpty ? nil : diffComments,
                          browserComments: browserComments.isEmpty ? nil : browserComments)
    }

    func apply(_ snapshot: TaskDraftSnapshot) {
        blockedAction = nil
        savedSelection = nil
        text = snapshot.text
        attachments = snapshot.attachments
        editState = snapshot.editState
        isBashMode = snapshot.isBashMode == true
        diffComments = snapshot.diffComments ?? []
        browserComments = snapshot.browserComments ?? []
        notice = nil
    }

    @discardableResult
    func enterBashModeIfTyped(after previousText: String) -> Bool {
        guard !isBashMode, previousText.isEmpty, text == "!", editState == nil else { return false }
        text = ""
        isBashMode = true
        return true
    }

    @discardableResult
    func leaveBashMode() -> Bool {
        guard isBashMode else { return false }
        isBashMode = false
        return true
    }

    func commentEdit(of id: UUID) -> String? { commentEdits[id] }

    func keepCommentEdit(_ words: String?, of id: UUID) { commentEdits[id] = words }

    func saveCommentEdits() {
        guard sendsComments, !commentEdits.isEmpty else { return }
        diffComments = diffComments.map { comment in
            var comment = comment
            comment.body = commentEdits[comment.id] ?? comment.body
            return comment
        }
    }

    var sendsComments: Bool {
        guard !diffComments.isEmpty || !browserComments.isEmpty, editState == nil, !isBashMode else { return false }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/")
    }

    func shownNextMessageSuggestion(isEnabled: Bool, isRunning: Bool) -> String? {
        guard isEnabled, !isRunning, text.isEmpty, !isBashMode, editState == nil else { return nil }
        return nextMessageSuggestion
    }

    @discardableResult
    func takeNextMessageSuggestion(isEnabled: Bool, isRunning: Bool) -> String? {
        guard let suggestion = shownNextMessageSuggestion(isEnabled: isEnabled, isRunning: isRunning) else { return nil }
        text = suggestion
        return suggestion
    }

    func beginReadingEdit() -> Bool {
        guard !isReadingEdit else { return false }
        isReadingEdit = true
        return true
    }

    func endReadingEdit() { isReadingEdit = false }

    func takeWhenReady(for policy: HarnessComposerInputPolicy,
                       _ take: @escaping @MainActor () -> ComposerSend?) -> Task<ComposerSend?, Never>? {
        guard !isCheckingFiles else { return nil }
        isCheckingFiles = true
        saveCommentEdits()
        let submitted = snapshot, inputs = submission.inputs, arriving = attaching.current
        startSending(submitted.text.trimmingCharacters(in: .whitespacesAndNewlines))
        return Task {
            defer { isCheckingFiles = false }
            return await message(of: submitted, inputs, after: arriving, for: policy, take)
        }
    }

    private func message(of draft: TaskDraftSnapshot, _ held: [CodexUserInput], after arriving: WorkUnderWay.Stretch?,
                         for policy: HarnessComposerInputPolicy,
                         _ take: @MainActor () -> ComposerSend?) async -> ComposerSend? {
        var submitted = draft, inputs = held
        if let arriving {
            guard await arriving.settled() else { return nil }
            submitted.attachments = attachments
            inputs = submission.inputs
        }
        var ready = submitted
        do {
            let checked = try await AttachmentCheck.ready(inputs, for: policy)
            ready.attachments = Array(checked.filter { if case .text = $0 { false } else { true } }.prefix(submitted.attachments.count))
        } catch {
            refuseAttachment(error.localizedDescription)
            return nil
        }
        let typed = snapshot
        guard typed != submitted else {
            if attachments != ready.attachments { attachments = ready.attachments }
            return take()
        }
        guard typed.editState == submitted.editState, typed.isBashMode == submitted.isBashMode else { return nil }
        let unsent = unsentText()
        apply(ready)
        let sentComments = sendsComments
        let message = take()
        let why = notice
        if message == nil || snapshot == ready {
            apply(typed)
        } else {
            if typed.text != submitted.text { text = unsent }
            attachments = typed.attachments.filter { !submitted.attachments.contains($0) }
            diffComments = (typed.diffComments ?? []).filter { !sentComments || submitted.diffComments?.contains($0) != true }
            browserComments = (typed.browserComments ?? []).filter {
                !sentComments || submitted.browserComments?.contains($0) != true
            }
        }
        notice = why
        return message
    }

    var isMessageEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty
    }

    var submission: CodexComposerDraft {
        var inputs = attachments
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard sendsComments else {
            if !trimmed.isEmpty { inputs.insert(.text(trimmed), at: 0) }
            return CodexComposerDraft(inputs: inputs)
        }
        var numbers: [Int?] = []
        var next = CodexComposerDraft(inputs: attachments).imageURLs.count + 1
        for comment in browserComments {
            guard let image = comment.image.flatMap(CodexUserInput.localAttachment(for:)) else {
                numbers.append(nil)
                continue
            }
            inputs.append(image)
            numbers.append(next)
            next += 1
        }
        inputs.insert(.text(DiffCommentPrompt.message(comments: diffComments, browserComments: browserComments,
                                                      browserImageNumbers: numbers, request: trimmed)), at: 0)
        return CodexComposerDraft(inputs: inputs)
    }

    func clear() {
        blockedAction = nil
        if sendsComments {
            diffComments = []
            browserComments = []
            commentEdits = [:]
        }
        savedSelection = nil
        text = ""
        attachments = []
        editState = nil
        isBashMode = false
        notice = nil
        nextMessageSuggestion = nil
    }

    func restore(_ draft: CodexComposerDraft) {
        savedSelection = nil
        isBashMode = false
        text = draft.text
        attachments = draft.inputs.filter {
            if case .text = $0 { return false }
            return true
        }
        notice = nil
    }

    func hasRoom(forRequest draft: CodexComposerDraft) -> Bool {
        guard editState != nil || !isMessageEmpty else { return true }
        if editState != nil || submission != draft {
            notice = L10n.string("Send or clear the current draft before editing this message.")
        }
        return false
    }

    func restoreUnsent(_ draft: CodexComposerDraft) {
        guard let index = draft.inputs.firstIndex(where: { if case .text = $0 { true } else { false } }),
              case let .text(value, _) = draft.inputs[index],
              let sent = DiffCommentPrompt.parse(value, images: draft.imageURLs) else {
            restore(draft)
            return
        }
        var request = draft
        if sent.request.isEmpty { request.inputs.remove(at: index) } else { request.inputs[index] = .text(sent.request) }
        let captures = Set(sent.browserComments.compactMap { $0.image?.standardizedFileURL })
        request.inputs.removeAll { input in CodexComposerDraft.imageURL(of: input).map(captures.contains) ?? false }
        restore(request)
        keepComments(sent.comments, sent.browserComments)
    }

    func takeBack(_ message: CodexComposerDraft) -> Bool {
        if text.trimmingCharacters(in: .whitespacesAndNewlines) == message.text,
           editState != nil || (!message.isEmpty && submission == message) { return true }
        guard isMessageEmpty, editState == nil, !isBashMode else { return false }
        restoreUnsent(message)
        return true
    }

    func keepDiffComments(sentIn text: String, images: [URL] = []) {
        guard let sent = DiffCommentPrompt.parse(text, images: images) else { return }
        keepComments(sent.comments, sent.browserComments)
    }

    func replaceCapture(of comment: BrowserComment.ID, with copy: URL) {
        guard let index = browserComments.firstIndex(where: { $0.id == comment }) else { return }
        browserComments[index].image = copy
    }

    private func keepComments(_ comments: [DiffComment], _ browser: [BrowserComment]) {
        let missing = comments.filter { comment in !diffComments.contains { $0.hasSameContent(as: comment) } }
        if !missing.isEmpty { diffComments += missing }
        let missingBrowser = browser.filter { comment in !browserComments.contains { $0.hasSameContent(as: comment) } }
        if !missingBrowser.isEmpty { browserComments += missingBrowser }
    }
}

@MainActor
final class TaskComposerDraftStore {
    private var drafts: [UUID: TaskComposerDraft] = [:]
    var onChange: ((UUID) -> Void)?

    var snapshot: [UUID: TaskDraftSnapshot] {
        drafts.mapValues(\.snapshot).filter { !$0.value.isEmpty }
    }

    var heldSwitches: [UUID: HarnessKind] {
        drafts.compactMapValues { $0.plannedSwitchFailed ? $0.plannedSwitch : nil }
    }

    func existingDraft(for sessionID: UUID) -> TaskComposerDraft? {
        drafts[sessionID]
    }

    func draft(for sessionID: UUID) -> TaskComposerDraft {
        if let draft = drafts[sessionID] { return draft }
        let draft = TaskComposerDraft()
        draft.onChange = { [weak self] in self?.onChange?(sessionID) }
        drafts[sessionID] = draft
        return draft
    }

    func retainSessions(_ sessionIDs: Set<UUID>) {
        for id in Array(drafts.keys) where !sessionIDs.contains(id) { remove(for: id) }
    }

    func remove(for sessionID: UUID) {
        drafts.removeValue(forKey: sessionID)?.onChange = nil
        onChange?(sessionID)
    }

    func apply(_ snapshots: [UUID: TaskDraftSnapshot], holding heldSwitches: [UUID: HarnessKind],
               excluding editedIDs: Set<UUID>) {
        for (id, snapshot) in snapshots where !editedIDs.contains(id) {
            let draft = draft(for: id)
            let callback = draft.onChange
            draft.onChange = nil
            draft.apply(snapshot)
            draft.onChange = callback
        }
        for (id, harness) in heldSwitches where !editedIDs.contains(id) {
            let draft = draft(for: id)
            let callback = draft.onChange
            draft.onChange = nil
            draft.plannedSwitch = harness
            draft.plannedSwitchFailed = true
            draft.onChange = callback
        }
    }
}
