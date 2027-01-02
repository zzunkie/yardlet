import Foundation

public enum RemotePresenceState: String, Codable, Sendable {
    case active
    case uncertain
    case away
}

public struct RemoteDeskPresence: Equatable, Sendable {
    public static let activeWindow: TimeInterval = 120

    public var isAway: Bool
    public var lastInput: Date?

    public init(isAway: Bool, lastInput: Date?) {
        self.isAway = isAway
        self.lastInput = lastInput
    }

    public init(state: RemotePresenceState, idleSeconds: Double?, at time: Date) {
        isAway = state == .away
        lastInput = idleSeconds.map { time.addingTimeInterval(-max(0, $0)) } ?? (state == .active ? time : nil)
    }

    public init(idleSeconds: Double, isAway: Bool, at time: Date) {
        self.isAway = isAway
        lastInput = idleSeconds.isFinite ? time.addingTimeInterval(-max(0, idleSeconds)) : nil
    }

    public func state(at now: Date) -> RemotePresenceState {
        if isAway { return .away }
        guard let lastInput, now.timeIntervalSince(lastInput) < Self.activeWindow else { return .uncertain }
        return .active
    }

    public func idleSeconds(at now: Date) -> Double? {
        lastInput.map { max(0, now.timeIntervalSince($0)) }
    }

    public func activeUntil(after now: Date) -> Date? {
        guard state(at: now) == .active, let lastInput else { return nil }
        return lastInput.addingTimeInterval(Self.activeWindow)
    }
}

public enum RemoteAlertDesk: Hashable, Sendable {
    case host
    case connection(UUID)
}

public struct RemoteAlertPlan: Equatable, Sendable {
    public var desks: Set<RemoteAlertDesk>
    public var phones: Bool

    public init(desks: Set<RemoteAlertDesk> = [], phones: Bool = false) {
        self.desks = desks
        self.phones = phones
    }

    public var alertsNobody: Bool { desks.isEmpty && !phones }

    public static func choose(desks: [RemoteAlertDesk: RemoteDeskPresence], phoneInUse: Bool, hasPhone: Bool,
                              at now: Date) -> RemoteAlertPlan {
        let all = desks.map { (desk: $0.key, presence: $0.value) }
        let active = all.filter { $0.presence.state(at: now) == .active }
        if let desk = latest(active) { return RemoteAlertPlan(desks: [desk]) }
        if phoneInUse { return RemoteAlertPlan(phones: true) }
        let awake = all.filter { $0.presence.state(at: now) == .uncertain }
        guard hasPhone else {
            return RemoteAlertPlan(desks: latest(awake.isEmpty ? all : awake).map { [$0] } ?? [])
        }
        return RemoteAlertPlan(desks: latest(awake).map { [$0] } ?? [], phones: true)
    }

    private static func latest(_ desks: [(desk: RemoteAlertDesk, presence: RemoteDeskPresence)]) -> RemoteAlertDesk? {
        desks.max { left, right in
            let (leftInput, rightInput) = (left.presence.lastInput ?? .distantPast, right.presence.lastInput ?? .distantPast)
            if leftInput != rightInput { return leftInput < rightInput }
            return order(left.desk) > order(right.desk)
        }?.desk
    }

    private static func order(_ desk: RemoteAlertDesk) -> String {
        switch desk {
        case .host: ""
        case let .connection(id): id.uuidString
        }
    }
}
