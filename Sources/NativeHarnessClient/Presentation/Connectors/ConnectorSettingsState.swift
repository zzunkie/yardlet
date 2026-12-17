import Foundation

enum ConnectorSettingsState: Equatable {
    case connected(tools: Int)
    case connecting
    case waitingForBrowser
    case needsSignIn
    case error(String)
    case notConnected

    static func make(_ record: ConnectorRecord, activity: ConnectorCenter.Activity?, failure: String?) -> Self {
        switch activity {
        case .connecting?: return .connecting
        case .waitingForBrowser?: return .waitingForBrowser
        case nil: break
        }
        if let failure, !failure.isEmpty, record.status != .connected { return .error(failure) }
        switch record.status {
        case .connected: return .connected(tools: record.offeredTools.count)
        case .signInRequired: return .needsSignIn
        case .notConnected: return record.authorization == .none ? .notConnected : .needsSignIn
        }
    }

    @MainActor
    static func make(_ record: ConnectorRecord, in center: ConnectorCenter) -> Self {
        make(record, activity: center.activity[record.id], failure: center.failures[record.id])
    }

    @MainActor
    static func note(_ record: ConnectorRecord, in center: ConnectorCenter) -> String? {
        guard case .connected = make(record, in: center), let failure = center.failures[record.id],
              !failure.isEmpty else { return nil }
        return failure
    }

    var rank: Int {
        switch self {
        case .connected: 0
        case .connecting, .waitingForBrowser: 1
        case .needsSignIn: 2
        case .error: 3
        case .notConnected: 4
        }
    }

    @MainActor
    static func ordered(_ center: ConnectorCenter) -> [ConnectorRecord] {
        func rank(_ record: ConnectorRecord) -> Int {
            let activity = record.status == .connected ? nil : center.activity[record.id]
            return make(record, activity: activity, failure: center.failures[record.id]).rank
        }
        return center.agentConnectors.enumerated()
            .sorted { lhs, rhs in
                let left = rank(lhs.element), right = rank(rhs.element)
                return left == right ? lhs.offset < rhs.offset : left < right
            }
            .map(\.element)
    }

    var word: String {
        switch self {
        case .connected: L10n.string("Connected")
        case .connecting: L10n.string("Connecting…")
        case .waitingForBrowser: L10n.string("Sign in in your browser")
        case .needsSignIn: L10n.string("Needs sign-in")
        case .error: L10n.string("Error")
        case .notConnected: L10n.string("Not connected")
        }
    }
}
