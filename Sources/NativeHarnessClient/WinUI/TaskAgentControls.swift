import Foundation
import Observation

@MainActor
@Observable
final class TaskAgentControls {
    private var states: [String: HarnessActivityControlState] = [:]

    func state(in task: String) -> HarnessActivityControlState {
        states[task] ?? HarnessActivityControlState()
    }

    func stop(_ key: String, in task: String, _ work: @escaping @MainActor () async throws -> Void) {
        guard begin(key, in: task, \.stopping) else { return }
        Task {
            do { try await work() } catch { end(key, in: task, \.stopping, error: error) }
        }
    }

    func moveToBackground(_ key: String, in task: String, _ work: @escaping @MainActor () async throws -> Void) {
        guard begin(key, in: task, \.movingToBackground) else { return }
        Task {
            do {
                try await work()
                end(key, in: task, \.movingToBackground, error: nil)
            } catch {
                end(key, in: task, \.movingToBackground, error: error)
            }
        }
    }

    private typealias Mark = WritableKeyPath<HarnessActivityControlState, Set<String>>

    private func begin(_ key: String, in task: String, _ mark: Mark) -> Bool {
        var state = state(in: task)
        guard !state.stopping.contains(key), !state.movingToBackground.contains(key) else { return false }
        state[keyPath: mark].insert(key)
        state.errors[key] = nil
        states[task] = state
        return true
    }

    private func end(_ key: String, in task: String, _ mark: Mark, error: (any Error)?) {
        var state = state(in: task)
        state[keyPath: mark].remove(key)
        state.errors[key] = error?.localizedDescription
        states[task] = state
    }
}

extension SessionRailAgents.Agent {
    var controlKey: String {
        if case let .harnessSubtask(activity) = kind { activity.id } else { id }
    }
}
