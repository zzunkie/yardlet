import Foundation
import Observation

@MainActor
@Observable
final class ArchivedTaskReading {
    enum Outcome: Equatable {
        case reading
        case shown
        case unsupported
        case unavailable
    }

    let record: ArchivedSessionRecord
    private(set) var transcript = TranscriptTurns.empty
    private(set) var codexState: CodexTaskState?
    private(set) var outcome: Outcome
    var claudeWindow: ClaudeTranscriptWindow?
    var isReadingEarlier = false

    var session: SessionRecord { record.session }

    init(record: ArchivedSessionRecord) {
        self.record = record
        outcome = AppModel.readsSavedConversation(of: record.session.harness)
            || record.session.sessionChain?.spansHarnesses == true ? .reading : .unsupported
    }

    var hasEarlierHistory: Bool {
        if let thread = codexState?.thread { return thread.turnsNextCursor != nil }
        return claudeWindow?.hasEarlierRecords ?? false
    }

    func show(_ entries: [TranscriptEntry]) {
        transcript = transcript.entries.isEmpty ? TranscriptTurns(entries) : transcript.updated(to: entries, change: .unknown)
    }

    func show(_ state: CodexTaskState) {
        codexState = state
    }

    func finishReading() {
        guard outcome == .reading else { return }
        let hasTurns = codexState?.thread?.turns.isEmpty == false || !transcript.entries.isEmpty
        outcome = hasTurns ? .shown : .unavailable
    }
}
