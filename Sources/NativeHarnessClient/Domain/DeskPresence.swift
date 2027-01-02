import Foundation
import YardletRemote

final class DeskPresence: @unchecked Sendable {
    static let shared = DeskPresence()

    let agentInput: AgentInputLedger
    private let lock = NSLock()
    private var idle: (@Sendable () -> Double)?
    private var away: (@Sendable () -> Bool)?
    private var isAway = false
    private var observers: [UUID: @Sendable () -> Void] = [:]

    init(agentInput: AgentInputLedger = AgentInputLedger()) {
        self.agentInput = agentInput
    }

    func install(idle: @escaping @Sendable () -> Double, away: (@Sendable () -> Bool)? = nil) {
        lock.withLock {
            self.idle = idle
            self.away = away
        }
        changed()
    }

    func setAway(_ away: Bool) {
        let changes = lock.withLock {
            defer { isAway = away }
            return isAway != away
        }
        if changes { changed() }
    }

    func read(at now: Date = Date()) -> RemoteDeskPresence? {
        let (idle, away, isAway) = lock.withLock { (self.idle, self.away, self.isAway) }
        guard let idle else { return nil }
        let seconds = agentInput.personIdle(systemIdle: idle(), at: now)
        return RemoteDeskPresence(idleSeconds: seconds, isAway: away?() ?? isAway, at: now)
    }

    @discardableResult
    func observe(_ changed: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        lock.withLock { observers[id] = changed }
        return id
    }

    func stopObserving(_ id: UUID) {
        _ = lock.withLock { observers.removeValue(forKey: id) }
    }

    func changed() {
        for observer in lock.withLock({ Array(observers.values) }) { observer() }
    }
}
