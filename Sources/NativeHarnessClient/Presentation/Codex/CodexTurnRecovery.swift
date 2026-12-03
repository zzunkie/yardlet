import Foundation

/// Native capacity recovery continues the retained conversation with an empty input. It does
/// not regenerate a completed turn or resend a historical user message and its attachments.
protocol CodexTurnRecovering: Actor {
    func retryFailedTurn(_ turnID: String, in session: HarnessSessionHandle) async throws
}

enum CodexTurnRecoveryProjection {
    /// A latest turn whose error card offers Retry, with nothing waiting on the person: every failure
    /// but a plan limit (its own limit card), a missing sign-in (`unauthorized`, or a message that asks
    /// to sign in) and a full context window, which the same request would only hit again.
    static func canRetry(_ turnID: String, in state: CodexTaskState) -> Bool {
        guard let latest = idleFailedTurn(turnID, in: state) else { return false }
        if retryTrigger(latest.error) != nil { return true }
        guard case let .error(error)? = CodexConversationProjection.outcome(latest),
              CodexTurnErrorPresentation(latest.error)?.category != .contextWindow,
              !ProviderSignIn.asksToSignIn(error.message) else { return false }
        let info = latest.error?["codexErrorInfo"]
        return (info?.stringValue ?? info?.objectValue?.keys.first) != "unauthorized"
    }

    /// A retry the Codex app continues natively, with an empty turn and its `turnTrigger`
    /// (`retryTrigger`); any other retryable failure is retried with a message (`AppModel.retryTurn`).
    static func canRetryNatively(_ turnID: String, in state: CodexTaskState) -> Bool {
        idleFailedTurn(turnID, in: state).flatMap { retryTrigger($0.error) } != nil
    }

    /// The `turnTrigger` the Codex app sends for a retry of a turn that failed this way: its capacity
    /// retry for a busy server (`capacity_retry_manual`), its Resume for a lost connection
    /// (`resume_interrupted_task`); nil for any other failure.
    static func retryTrigger(_ error: JSONValue?) -> String? {
        if error?["codexErrorInfo"]?.stringValue == "serverOverloaded" { return "capacity_retry_manual" }
        return CodexTurnErrorPresentation.isConnectionCut(error) ? RestartContinuation.codexResumeTrigger : nil
    }

    /// The thread's latest turn, when it is `turnID`, failed, and the thread is settled with no
    /// approval or request pending.
    private static func idleFailedTurn(_ turnID: String, in state: CodexTaskState) -> CodexTurnState? {
        guard let thread = state.thread, thread.status.isSettled, state.activeTurnID == nil,
              let latest = thread.turns.last, latest.id == turnID, latest.status == .failed,
              !state.approvalsByID.values.contains(where: { $0.resolution == .pending }),
              !state.serverRequestsByID.values.contains(where: { $0.resolution == .pending }) else { return nil }
        return latest
    }
}
