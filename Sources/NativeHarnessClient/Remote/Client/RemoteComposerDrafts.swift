import Foundation
import Observation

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
    @ObservationIgnored let newTask = TaskComposerDraft()
    var edits: [String: RemoteMessageEdit] = [:]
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
        for (key, text) in words {
            let draft = key == Self.newTaskKey ? newTask : draft(for: key)
            if draft.text.isEmpty { draft.text = text }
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
            let text = RemoteComposerMentionIndex.message(draft.text, mentions: draft.hostMentions)
            if !text.isEmpty { words[key] = text }
        }
        let newText = RemoteComposerMentionIndex.message(newTask.text, mentions: newTask.hostMentions)
        if !newText.isEmpty { words[Self.newTaskKey] = newText }
        guard words != savedWords else { return }
        guard let data = try? JSONEncoder().encode(words),
              (try? StateFile.write(data, to: file, isPrivate: true)) != nil else { return }
        savedWords = words
    }
}

struct RemoteMessageEdit: Equatable {
    let turnID: String
    let previousText: String
    let previousAttachments: [CodexUserInput]
}
