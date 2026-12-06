import Foundation

protocol CodexTurnRecovering: Actor {
    func retryFailedTurn(_ turnID: String, in session: HarnessSessionHandle) async throws
}

enum CodexTurnRecoveryProjection {
    static func canRetry(_ turnID: String, in state: CodexTaskState) -> Bool {
        guard let latest = idleFailedTurn(turnID, in: state) else { return false }
        if retryTrigger(latest.error) != nil { return true }
        guard case let .error(error)? = CodexConversationProjection.outcome(latest),
              CodexTurnErrorPresentation(latest.error)?.category != .contextWindow,
              !ProviderSignIn.asksToSignIn(error.message) else { return false }
        let info = latest.error?["codexErrorInfo"]
        return (info?.stringValue ?? info?.objectValue?.keys.first) != "unauthorized"
    }

    static func canRetryNatively(_ turnID: String, in state: CodexTaskState) -> Bool {
        idleFailedTurn(turnID, in: state).flatMap { retryTrigger($0.error) } != nil
    }

    static func retryTrigger(_ error: JSONValue?) -> String? {
        if error?["codexErrorInfo"]?.stringValue == "serverOverloaded" { return "capacity_retry_manual" }
        return CodexTurnErrorPresentation.isConnectionCut(error) ? RestartContinuation.codexResumeTrigger : nil
    }

    private static func idleFailedTurn(_ turnID: String, in state: CodexTaskState) -> CodexTurnState? {
        guard let thread = state.thread, thread.status.isSettled, state.activeTurnID == nil,
              let latest = thread.turns.last, latest.id == turnID, latest.status == .failed,
              !state.approvalsByID.values.contains(where: { $0.resolution == .pending }),
              !state.serverRequestsByID.values.contains(where: { $0.resolution == .pending }) else { return nil }
        return latest
    }
}
