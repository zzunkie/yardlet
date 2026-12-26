import Foundation
import Observation

@MainActor
@Observable
final class ClaudeShellCommandRun: Identifiable {
    enum State: Equatable {
        case running
        case finished
        case stopped
        case failed(String)
    }

    let id: UUID
    let sessionID: UUID
    let command: String
    var output = ""
    var state: State = .running
    var exitCode: Int32?

    init(id: UUID, sessionID: UUID, command: String) {
        self.id = id
        self.sessionID = sessionID
        self.command = command
    }
}

struct ClaudeShellDelivery: Codable, Equatable, Sendable {
    let entryID: UUID
    let text: String
    var finishedAt: Date? = nil

    func isDue(afterRestartAt now: Date) -> Bool {
        finishedAt.map { now < $0.addingTimeInterval(RestartResumePolicy.maxAge) } ?? false
    }
}
