import Foundation
import Security
import YardletRemote

/// The Mac's remote keys (docs/REMOTE_PROTOCOL.md §11.2) as one generic password in the login keychain:
/// service `<bundle identifier>.remote`, account `identity`. An item the app adds trusts the app's
/// designated requirement, so another program cannot read it without asking.
struct KeychainRemoteIdentityStore: RemoteIdentityStoring {
    let service: String

    static func live(bundleIdentifier: String = Bundle.main.bundleIdentifier ?? YardletProduct.bundleIdentifier) -> Self {
        KeychainRemoteIdentityStore(service: "\(bundleIdentifier).remote")
    }

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "identity"]
    }

    func load() throws -> RemoteIdentity? {
        var search = query
        search[kSecReturnData] = true
        search[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { return nil }
            return try RemoteIdentity(stored: data)
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError(status: status)
        }
    }

    func save(_ identity: RemoteIdentity) throws {
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: identity.stored] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData] = identity.stored
            item[kSecAttrLabel] = "Yardlet remote"
            item[kSecAttrDescription] = "Yardlet phone remote keys"
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw KeychainError(status: added) }
        } else if status != errSecSuccess {
            throw KeychainError(status: status)
        }
    }

    struct KeychainError: Error {
        var status: OSStatus
    }
}

/// The account token in the login keychain under the remote's own service (`<bundle identifier>.remote`).
struct KeychainRemoteSecret: RemoteSecretStoring {
    let service: String
    let account: String

    static func accountToken(bundleIdentifier: String = Bundle.main.bundleIdentifier ?? YardletProduct.bundleIdentifier) -> Self {
        KeychainRemoteSecret(service: "\(bundleIdentifier).remote", account: "account-token")
    }

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    func load() -> String? {
        var search = query
        search[kSecReturnData] = true
        search[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func save(_ value: String) {
        let data = Data(value.utf8)
        if SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary) == errSecItemNotFound {
            var item = query
            item[kSecValueData] = data
            item[kSecAttrLabel] = "Yardlet remote account"
            _ = SecItemAdd(item as CFDictionary, nil)
        }
    }

    func delete() {
        _ = SecItemDelete(query as CFDictionary)
    }
}
