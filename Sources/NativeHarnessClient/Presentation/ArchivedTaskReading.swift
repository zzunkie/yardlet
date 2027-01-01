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
    @ObservationIgnored private(set) var entries: [TranscriptEntry] = []
    @ObservationIgnored private var others: [TranscriptEntry] = []
    private(set) var outcome: Outcome
    var claudeWindow: ClaudeTranscriptWindow?
    var isReadingEarlier = false

    var session: SessionRecord { record.session }

    init(record: ArchivedSessionRecord) {
        self.record = record
        let isSaved = record.session.sessionChain?.spansHarnesses == true
        outcome = isSaved || AppModel.readsSavedConversation(of: record.session.harness) ? .reading : .unsupported
    }

    var hasEarlierHistory: Bool {
        if let thread = codexState?.thread { return thread.turnsNextCursor != nil }
        return claudeWindow?.hasEarlierRecords ?? false
    }

    func keep(_ saved: [TranscriptEntry], archived: [TranscriptEntry] = [], own: [TranscriptEntry] = []) {
        let said = ChainedConversation.merged(own, ChainedConversation.merged(archived, saved))
        guard !said.isEmpty, session.sessionChain?.spansHarnesses == true else { return }
        let ranges = ChainedConversation.ranges(of: session.harness, session: session.providerSessionID,
                                                in: session.sessionChain) ?? []
        let others = ChainedConversation.otherHarnessEntries(saved, codexRanges: ranges, codexIDs: [])
        self.others = ChainedConversation.merged(archived, others)
        transcript = TranscriptTurns(said)
    }

    func show(_ entries: [TranscriptEntry]) {
        self.entries = entries
        guard others.isEmpty || !entries.contains(where: { $0.createdAt == TranscriptEntry.unrecordedTime }) else { return }
        let oldest = hasEarlierHistory ? entries.first?.createdAt : nil
        let times = ChainedConversation.placedTimes(others)
        let placed = zip(others, times).filter { $1 >= oldest ?? .distantPast }.map(\.0)
        let shown = ChainedConversation.merged(placed, entries)
        transcript = transcript.entries.isEmpty ? TranscriptTurns(shown) : transcript.updated(to: shown, change: .unknown)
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
