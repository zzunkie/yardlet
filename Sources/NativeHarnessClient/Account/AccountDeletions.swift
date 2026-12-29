import Foundation

struct AccountDeletions {
    private var ids = Set<String>()

    func contains(_ connection: ProviderConnection) -> Bool { ids.contains(connection.id) }

    mutating func begin(_ connection: ProviderConnection) -> Bool { ids.insert(connection.id).inserted }

    mutating func end(_ connection: ProviderConnection) { ids.remove(connection.id) }
}
