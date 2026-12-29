import Foundation

struct AccountSwitchesUnderway {
    private var targets: [UUID: ProviderConnection?] = [:]

    func contains(_ id: UUID) -> Bool { targets.keys.contains(id) }

    func target(of id: UUID) -> ProviderConnection? { targets[id].flatMap(\.self) }

    mutating func begin(_ id: UUID, to target: ProviderConnection?) -> Bool {
        guard !contains(id) else { return false }
        targets.updateValue(target, forKey: id)
        return true
    }

    mutating func end(_ id: UUID) { targets.removeValue(forKey: id) }
}
