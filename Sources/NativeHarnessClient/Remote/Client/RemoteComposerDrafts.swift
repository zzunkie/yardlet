import Foundation
import Observation
import YardletRemote

@MainActor
@Observable
final class RemoteComposerDrafts {
    @ObservationIgnored private var drafts: [String: TaskComposerDraft] = [:]
    @ObservationIgnored private var finds: [String: ConversationFindModel] = [:]
    @ObservationIgnored private var readings: [String: TranscriptReadingPosition] = [:]
    @ObservationIgnored private var renders: [String: ConversationRenderState] = [:]
    @ObservationIgnored private var file: URL?
    @ObservationIgnored private var savedWords: [String: String] = [:]
    @ObservationIgnored private var isUnread = false
    private static let newTaskKey = "new-task"
    private static let startChoicesKey = "new-task-choices"
    @ObservationIgnored let newTask = TaskComposerDraft()
    var edits: [String: RemoteMessageEdit] = [:]
    var queuedEdits: [String: RemoteQueuedEdit] = [:]
    var newTaskProjectID: String?

    func draft(for taskID: String) -> TaskComposerDraft {
        if let draft = drafts[taskID] { return draft }
        let draft = TaskComposerDraft()
        drafts[taskID] = draft
        return draft
    }

    func find(for taskID: String) -> ConversationFindModel {
        if let find = finds[taskID] { return find }
        let find = ConversationFindModel()
        finds[taskID] = find
        return find
    }

    func readingPosition(for taskID: String) -> TranscriptReadingPosition {
        if let reading = readings[taskID] { return reading }
        let reading = TranscriptReadingPosition()
        readings[taskID] = reading
        return reading
    }

    func renderState(for taskID: String) -> ConversationRenderState {
        if let render = renders[taskID] { return render }
        let render = ConversationRenderState()
        renders[taskID] = render
        return render
    }

    func restore(from folder: URL?) {
        guard file == nil, let folder else { return }
        file = folder.appending(path: "drafts.json")
        takeSaved()
    }

    private func takeSaved() {
        guard let file else { return }
        let read = Result { try StateFile.readOrSetAside(file) { try JSONDecoder().decode([String: String].self, from: $0) } }
        guard case let .success(found) = read else {
            isUnread = true
            return
        }
        isUnread = false
        guard let words = found else { return }
        savedWords = words
        for (key, text) in words where key != Self.startChoicesKey {
            let draft = key == Self.newTaskKey ? newTask : draft(for: key)
            if draft.text.isEmpty { draft.text = text }
        }
        if newTask.startChoices == nil, newTask.text == words[Self.newTaskKey] {
            newTask.startChoices = RemoteStartChoices(saved: words[Self.startChoicesKey], with: words[Self.newTaskKey])
        }
    }

    func stopSaving() {
        file = nil
    }

    func save() {
        guard let file else { return }
        if isUnread, !StateFile.isHeld(file) { takeSaved() }
        guard !isUnread else { return }
        var words: [String: String] = [:]
        for (key, draft) in drafts {
            let queued = queuedEdits[key], earlier = edits[key]
            let previous = queued?.previousMentions ?? earlier?.previousMentions ?? []
            let text = RemoteComposerMentionIndex.message(
                queued?.kept(draft.text) ?? earlier?.kept(draft.text) ?? draft.text, mentions: previous + draft.hostMentions)
            if !text.isEmpty { words[key] = text }
        }
        let newText = RemoteComposerMentionIndex.message(newTask.text, mentions: newTask.hostMentions)
        if !newText.isEmpty {
            words[Self.newTaskKey] = newText
            words[Self.startChoicesKey] = newTask.startChoices?.saved(with: newText)
        }
        guard words != savedWords else { return }
        guard let data = try? JSONEncoder().encode(words),
              (try? StateFile.write(data, to: file, isPrivate: true)) != nil else { return }
        savedWords = words
    }
}

struct RemoteQueuedEdit: Equatable {
    let itemID: String
    let text: String
    let previousText: String
    let previousAttachments: [CodexUserInput]
    let previousMentions: [WorkspaceFileMatch]
    var isSending = false

    @MainActor
    static func begin(_ item: RemoteItem, in draft: TaskComposerDraft) -> RemoteQueuedEdit {
        let edit = RemoteQueuedEdit(itemID: item.id, text: item.text ?? "", previousText: draft.text,
                                    previousAttachments: draft.attachments, previousMentions: draft.hostMentions)
        draft.notice = nil
        draft.text = edit.text
        draft.attachments = []
        draft.hostMentions = []
        return edit
    }

    @MainActor
    static func begin(_ item: RemoteItem, unless editing: RemoteMessageEdit?, or queued: RemoteQueuedEdit? = nil,
                      in draft: TaskComposerDraft) -> RemoteQueuedEdit? {
        guard editing == nil, queued == nil else {
            draft.notice = L10n.string("Send or clear the current draft before editing a queued message.")
            return nil
        }
        return begin(item, in: draft)
    }

    @MainActor
    func leaveLostItem(in draft: TaskComposerDraft) {
        let hasWords = isChanged(draft.text)
        keepWords(in: draft)
        guard hasWords else { return }
        draft.notice = L10n.string(
            "The queued message was sent or removed before your edit was saved. Your text is still here.")
    }

    @MainActor
    func hasLostItem(in conversation: RemoteConversationModel?, isConnected: Bool) -> Bool {
        guard !isSending, isConnected, let conversation, conversation.isLoaded else { return false }
        return !conversation.queued.contains { $0.id == itemID }
    }

    @MainActor
    func cancel(in draft: TaskComposerDraft) {
        draft.notice = nil
        draft.text = previousText
        draft.attachments = previousAttachments
        draft.hostMentions = previousMentions
    }

    @MainActor
    func finish(sent text: String, mentions: [WorkspaceFileMatch], in draft: TaskComposerDraft) {
        draft.notice = nil
        if draft.text.trimmingCharacters(in: .whitespacesAndNewlines) == text, draft.hostMentions == mentions {
            cancel(in: draft)
        } else {
            keepWords(in: draft)
        }
    }

    @MainActor
    func keepWords(in draft: TaskComposerDraft) {
        draft.text = kept(draft.text)
        draft.attachments = previousAttachments + draft.attachments.filter { !previousAttachments.contains($0) }
        draft.hostMentions = previousMentions + draft.hostMentions.filter { !previousMentions.contains($0) }
    }

    func kept(_ typed: String) -> String { Self.kept(typed, of: text, behind: previousText) }

    static func kept(_ typed: String, of text: String, behind previousText: String) -> String {
        guard isChanged(typed, from: text) else { return previousText }
        return isBlank(previousText) ? typed : previousText + "\n\n" + typed
    }

    private func isChanged(_ typed: String) -> Bool { Self.isChanged(typed, from: text) }

    private static func isChanged(_ typed: String, from text: String) -> Bool { typed != text && !isBlank(typed) }

    private static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct RemoteMessageEdit: Equatable {
    let turnID: String
    let previousText: String
    let previousAttachments: [CodexUserInput]
    var previousMentions: [WorkspaceFileMatch] = []
    var text = ""

    static var onlyWords: String {
        L10n.string("Only the words of an earlier message can be changed, so files and pictures can't be added.")
    }

    func kept(_ typed: String) -> String { RemoteQueuedEdit.kept(typed, of: text, behind: previousText) }

    @MainActor
    static func begin(turnID: String, text: String, after current: RemoteMessageEdit?,
                      in draft: TaskComposerDraft) -> RemoteMessageEdit {
        let edit = RemoteMessageEdit(turnID: turnID, previousText: current?.previousText ?? draft.text,
                                     previousAttachments: current?.previousAttachments ?? draft.attachments,
                                     previousMentions: current?.previousMentions ?? draft.hostMentions, text: text)
        draft.text = text
        draft.attachments = []
        draft.hostMentions = []
        draft.notice = nil
        return edit
    }

    @MainActor
    func cancel(in draft: TaskComposerDraft) {
        draft.text = previousText
        draft.attachments = previousAttachments
        draft.hostMentions = previousMentions
    }

    @MainActor
    func finish(sent text: String, mentions: [WorkspaceFileMatch], in draft: TaskComposerDraft) {
        draft.notice = nil
        guard draft.text.trimmingCharacters(in: .whitespacesAndNewlines) == text else {
            draft.hostMentions.removeAll { mentions.contains($0) }
            return
        }
        let added = draft.attachments.filter { !previousAttachments.contains($0) }
        let mentioned = draft.hostMentions.filter { !mentions.contains($0) && !previousMentions.contains($0) }
        cancel(in: draft)
        draft.attachments += added
        draft.hostMentions += mentioned
    }
}
