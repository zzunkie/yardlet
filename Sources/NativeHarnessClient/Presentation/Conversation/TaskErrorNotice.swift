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
        if offersAWayOn(error, harness: harness) {
            return isTold(error, harness: harness, entries: entries, codexTaskState: codexTaskState) ? nil : error
        }
        guard HarnessPresentationPolicy(harness: harness).usesCodexTimeline,
              let turns = codexTaskState?.thread?.turns, !turns.isEmpty else { return nil }
        if turns.contains(where: { CodexTurnErrorPresentation($0.error)?.text == error }) { return nil }
        return error
    }

    static func offersAWayOn(_ error: String, harness: HarnessKind) -> Bool {
        ProviderSignIn.asksToSignIn(error) || ProviderSignIn.needsSubscriptionPayment(error, harness: harness)
            || CodexThreadArchived.explains(error)
    }

    private static func isTold(_ error: String, harness: HarnessKind, entries: [TranscriptEntry],
                               codexTaskState: CodexTaskState?) -> Bool {
        if HarnessPresentationPolicy(harness: harness).usesCodexTimeline, let last = codexTaskState?.thread?.turns.last {
            return CodexTurnErrorPresentation(last.error)?.text == error
        }
        let request = entries.lastIndex { if case .user = $0.content { true } else { false } }
        return entries[(request ?? entries.startIndex)...].contains {
            if case let .error(message, _, _) = $0.content { message == error } else { false }
        }
    }
}
