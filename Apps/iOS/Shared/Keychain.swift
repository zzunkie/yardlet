import Foundation
import Security

enum Keychain {
    static func read(service: String, account: String) -> Data? {
        var query = base(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func readOrCreate(service: String, account: String, make: () -> Data) -> Data? {
        var query = base(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &result) {
        case errSecSuccess:
            return result as? Data
        case errSecItemNotFound:
            let data = make()
            return write(data, service: service, account: account) ? data : nil
        default:
            return nil
        }
    }

    @discardableResult
    static func write(_ data: Data, service: String, account: String, label: String? = nil) -> Bool {
        SecItemDelete(base(service: service, account: account) as CFDictionary)
        var item = base(service: service, account: account)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        if let label { item[kSecAttrLabel as String] = label }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func delete(service: String, account: String) {
        SecItemDelete(base(service: service, account: account) as CFDictionary)
    }

    static func delete(service: String, label: String) {
        var query = base(service: service, account: nil)
        query[kSecAttrLabel as String] = label
        SecItemDelete(query as CFDictionary)
    }

    private static func base(service: String, account: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseDataProtectionKeychain as String: true
        ]
        if let account { query[kSecAttrAccount as String] = account }
        return query
    }
}
