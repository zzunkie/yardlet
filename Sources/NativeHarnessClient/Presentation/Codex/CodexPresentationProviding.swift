import Foundation

protocol CodexPresentationProviding: Actor {
    func presentationState(for session: HarnessSessionHandle) throws -> CodexTaskState
    func refreshPresentationState(for session: HarnessSessionHandle) async throws -> CodexTaskState
    func loadTurns(
        for session: HarnessSessionHandle,
        cursor: String?,
        limit: Int64?
    ) async throws -> CodexTurnPage
    func loadItems(
        for session: HarnessSessionHandle,
        turnID: String?,
        cursor: String?,
        limit: Int64?
    ) async throws -> CodexItemPage
    func presentationStates(
        for session: HarnessSessionHandle
    ) async throws -> AsyncStream<CodexTaskState>
    func respond(
        to serverRequestID: String,
        response: CodexServerRequestResponse,
        in session: HarnessSessionHandle
    ) async throws
}

protocol CodexThreadReading: Actor {
    func readThreadPresentation(threadID: String, newestTurns: Int64?) async throws -> CodexTaskState
    func readThreadTurns(threadID: String, cursor: String?, limit: Int64) async throws -> CodexTurnPage
}

protocol CodexProgramEnding: Actor {
    var programHasEnded: Bool { get async }
}

enum CodexThreadPaging {
    static let newestTurns: Int64 = 5
    static let earlierTurns: Int64 = 10
    static let pagesBeforeLeaving = 50
}
