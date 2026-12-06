import Foundation

enum TaskErrorNotice {
    static func message(
        _ error: String?,
        harness: HarnessKind,
        entries: [TranscriptEntry],
        codexTaskState: CodexTaskState?
    ) -> String? {
        guard let error, !error.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if entries.isEmpty { return error }
        guard HarnessPresentationPolicy(harness: harness).usesCodexTimeline,
              let turns = codexTaskState?.thread?.turns, !turns.isEmpty else { return nil }
        if turns.contains(where: { CodexTurnErrorPresentation($0.error)?.text == error }) { return nil }
        return error
    }
}
