import Foundation

enum ComputerUseGrant: String, Equatable, Sendable {
    case viewOnly
    case control

    var allowsControl: Bool { self == .control }
}

@MainActor
final class ComputerUseApprovals {
    private var perTask: [UUID: [String: ComputerUseGrant]] = [:]

    func grant(for app: String, in task: UUID) -> ComputerUseGrant? {
        perTask[task]?[app]
    }

    func approve(_ app: String, as grant: ComputerUseGrant, in task: UUID) {
        perTask[task, default: [:]][app] = grant
    }

    func removeAll() {
        perTask = [:]
    }

    func taskRemoved(_ task: UUID) {
        perTask[task] = nil
    }
}
