import Foundation

@MainActor
struct TaskFileRewindActions {
    let taskID: UUID
    let center: FileRewindCenter
    let isIdle: Bool
    let review: @MainActor () async throws -> FileRewindReview
    let reviewReapply: @MainActor (UUID) async throws -> FileRewindReview
    let apply: @MainActor (FileRewindReview, Set<String>) async throws -> FileRewindOutcome

    var state: FileRewindTaskState { center.state(of: taskID) }
    var offersRewind: Bool { isIdle && state.canRewind }
    func refresh() async { await center.refresh(taskID) }
}
