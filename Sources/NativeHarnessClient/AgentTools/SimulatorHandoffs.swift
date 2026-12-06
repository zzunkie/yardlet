import Foundation
import Observation

struct SimulatorHandoff: Equatable, Sendable {
    enum Answer: Equatable, Sendable {
        case done
        case declined
        case personSentMessage
        case turnEnded
    }

    let id: UUID
    let device: SimulatorDeviceIdentity
    var reason: String
    var answer: Answer?

    var notice: String { "yardlet-simulator-handoff-\(id.uuidString)" }
}

@MainActor
@Observable
final class SimulatorHandoffs {
    private(set) var byTask: [UUID: SimulatorHandoff] = [:]
    @ObservationIgnored var onSettled: @MainActor (String) -> Void = { _ in }

    func handoff(for task: UUID) -> SimulatorHandoff? { byTask[task] }

    func waiting(for task: UUID) -> SimulatorHandoff? {
        byTask[task].flatMap { $0.answer == nil ? $0 : nil }
    }

    func handOff(_ device: SimulatorDeviceIdentity, reason: String, for task: UUID) -> (handoff: SimulatorHandoff, isNew: Bool) {
        if var earlier = byTask[task], earlier.device == device, earlier.answer != .turnEnded {
            if earlier.answer == nil, earlier.reason != reason {
                earlier.reason = reason
                byTask[task] = earlier
            }
            return (earlier, false)
        }
        if let earlier = byTask[task] { onSettled(earlier.notice) }
        let new = SimulatorHandoff(id: UUID(), device: device, reason: reason)
        byTask[task] = new
        return (new, true)
    }

    @discardableResult
    func answer(_ answer: SimulatorHandoff.Answer, for task: UUID) -> Bool {
        guard var waiting = byTask[task], waiting.answer == nil else { return false }
        waiting.answer = answer
        byTask[task] = waiting
        onSettled(waiting.notice)
        return true
    }

    func end(for task: UUID) {
        guard let ended = byTask.removeValue(forKey: task) else { return }
        if ended.answer == nil { onSettled(ended.notice) }
    }

    func turnEnded(for task: UUID) {
        if waiting(for: task) != nil { answer(.turnEnded, for: task) } else { end(for: task) }
    }

    func removeAll() {
        for task in Array(byTask.keys) { end(for: task) }
    }
}
