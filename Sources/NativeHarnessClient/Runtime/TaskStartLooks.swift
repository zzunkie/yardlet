import Foundation

struct TurnStartStopped: LocalizedError, Equatable {
    var errorDescription: String? { L10n.string("Stopped") }
}

struct TaskStartLook: Equatable {
    let status: SessionStatus
    let completionState: SessionCompletionState
    let submittedAt: Date?
}

struct TaskStartLooks {
    private var looks: [UUID: TaskStartLook] = [:]
    private var stopped: Set<UUID> = []
    private var starting: Set<UUID> = []

    func contains(_ id: UUID) -> Bool { looks[id] != nil }

    func isStopped(_ id: UUID) -> Bool { stopped.contains(id) }

    func isProgramStarting(_ id: UUID) -> Bool { starting.contains(id) }

    mutating func stop(_ id: UUID) {
        if contains(id) { stopped.insert(id) }
    }

    mutating func begin(_ id: UUID, from look: TaskStartLook) -> Bool {
        guard looks[id] == nil, look.status != .running, look.status != .waitingForApproval else { return false }
        looks[id] = look
        starting.insert(id)
        return true
    }

    mutating func programStarted(_ id: UUID) {
        starting.remove(id)
    }

    mutating func end(_ id: UUID) -> TaskStartLook? {
        stopped.remove(id)
        starting.remove(id)
        return looks.removeValue(forKey: id)
    }
}

extension AppModel {
    func beginStartLook(of id: UUID) async -> Bool {
        guard let session = store.sessions.first(where: { $0.id == id }),
              continuations.startLooks.begin(id, from: TaskStartLook(
                  status: session.status, completionState: session.completionState, submittedAt: submissionStartedAt[id]))
        else { return false }
        await showStartLook(of: id)
        return true
    }

    func keepStartLook(of id: UUID) async {
        continuations.startLooks.programStarted(id)
        await showStartLook(of: id)
    }

    private func showStartLook(of id: UUID) async {
        guard continuations.startLooks.contains(id) else { return }
        submissionStartedAt[id] = Date()
        try? await store.updateSession(id: id, status: .running, completionState: SessionCompletionState.none,
                                       updatesRecency: false)
    }

    func endStartLook(of id: UUID, hasStarted: Bool) async {
        guard let look = continuations.startLooks.end(id), !hasStarted else { return }
        submissionStartedAt[id] = look.submittedAt
        if let session = store.sessions.first(where: { $0.id == id }), codexPresentationBySessionID[id]?.activeTurnID == nil {
            try? await store.updateSession(id: id, status: session.status == .running ? look.status : nil,
                                           completionState: look.completionState, updatesRecency: false)
        }
        continuations.switchAccountAfterTurn(id)
    }
}
