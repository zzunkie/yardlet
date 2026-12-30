import Foundation

enum SavedCodexTurnEnding {
    static func keep(in state: inout CodexTaskState, shown: CodexThreadState?, saved: [TranscriptEntry]) {
        guard let thread = state.thread else { return }
        let shown = shown?.id == thread.id ? shown : nil
        for (index, turn) in thread.turns.enumerated()
        where turn.status == .interrupted && CodexTurnErrorPresentation(turn.error) == nil {
            let error = if let known = shown.flatMap({ Self.turn(turn.id, at: index, in: $0) }) {
                known.status == .failed && CodexTurnErrorPresentation(known.error) != nil ? known.error : nil
            } else {
                savedError(of: turn.id, in: saved, threadID: thread.id)
            }
            guard let error else { continue }
            state.thread?.turns[index].status = .failed
            state.thread?.turns[index].error = error
        }
    }

    private static func turn(_ id: String, at index: Int, in thread: CodexThreadState) -> CodexTurnState? {
        if thread.turns.indices.contains(index), thread.turns[index].id == id { return thread.turns[index] }
        return thread.turns.last { $0.id == id }
    }

    private static func savedError(of turnID: String, in saved: [TranscriptEntry], threadID: String) -> JSONValue? {
        let id = CodexTranscriptSnapshotProjection.errorEntryID(threadID: threadID, turnID: turnID)
        guard let entry = saved.last(where: { $0.id == id }), case let .error(message, _, _) = entry.content,
              !message.isEmpty else { return nil }
        return .object(["message": .string(message)])
    }
}
