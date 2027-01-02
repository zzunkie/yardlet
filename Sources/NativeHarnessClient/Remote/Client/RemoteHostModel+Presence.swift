import Foundation
import YardletRemote

struct RemoteToldDesk: Equatable {
    var state: RemotePresenceState
    var lastInput: Date?
    var shownTaskID: String?
}

extension RemoteHostModel {
    func setDeskPresence(_ presence: RemoteDeskPresence?) {
        deskPresence = presence
        tellPresence()
    }

    var shownTaskIDForPresence: String? {
        if isWindowInFront, case let .task(taskID) = selection { return taskID }
        return frontViewers.sorted { $0.uuidString < $1.uuidString }
            .first { !coveredViewers.contains($0) && viewers[$0] != nil }
            .flatMap { viewers[$0] }
    }

    func tellPresence(at now: Date = Date()) {
        guard hostTakesPresence, isConnected else { return }
        let told = RemotePresenceTelling(takesStates: hostTakesPresenceStates, isPresent: isPresent, desk: deskPresence,
                                         shownTaskID: shownTaskIDForPresence)
        guard let request = told.request(after: toldPresence, toldDesk, at: now) else { return }
        toldPresence = isPresent
        toldDesk = told.desk(at: now)
        self.request(request)
    }
}

struct RemotePresenceTelling {
    static let drift: TimeInterval = 15

    var takesStates: Bool
    var isPresent: Bool
    var desk: RemoteDeskPresence?
    var shownTaskID: String?

    func desk(at now: Date) -> RemoteToldDesk? {
        guard takesStates, let desk else { return nil }
        let state = desk.state(at: now)
        return RemoteToldDesk(state: state, lastInput: desk.lastInput, shownTaskID: state == .active ? shownTaskID : nil)
    }

    func request(after toldPresence: Bool?, _ toldDesk: RemoteToldDesk?, at now: Date) -> RemoteRequest? {
        guard let told = desk(at: now), let desk else {
            return toldPresence == isPresent ? nil : .presence(active: isPresent)
        }
        guard toldPresence != isPresent || Self.differs(told, from: toldDesk) else { return nil }
        return .presence(active: isPresent, state: told.state, idleSeconds: desk.idleSeconds(at: now).map { Int($0.rounded()) },
                         shownTaskID: told.shownTaskID)
    }

    static func differs(_ new: RemoteToldDesk, from old: RemoteToldDesk?) -> Bool {
        guard let old else { return true }
        guard new.state == old.state, new.shownTaskID == old.shownTaskID else { return true }
        switch (new.lastInput, old.lastInput) {
        case let (new?, old?): return abs(new.timeIntervalSince(old)) >= drift
        case (nil, nil): return false
        default: return true
        }
    }
}

@MainActor
final class RemoteDeskReporter {
    static let interval: Duration = .seconds(15)

    private let presence: DeskPresence
    private let models: @MainActor () -> [RemoteHostModel]
    private var loop: Task<Void, Never>?
    private var observer: UUID?

    init(presence: DeskPresence = .shared, models: @escaping @MainActor () -> [RemoteHostModel]) {
        self.presence = presence
        self.models = models
    }

    func start() {
        guard loop == nil else { return }
        observer = presence.observe { [weak self] in Task { @MainActor in self?.report() } }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.report()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        if let observer { presence.stopObserving(observer) }
        observer = nil
    }

    func report() {
        let connected = models().filter(\.isConnected)
        guard !connected.isEmpty else { return }
        let reading = presence.read()
        for model in connected { model.setDeskPresence(reading) }
    }
}
