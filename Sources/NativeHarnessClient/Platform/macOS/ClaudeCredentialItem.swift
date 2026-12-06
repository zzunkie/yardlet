import CryptoKit
import Foundation
import Security

extension HarnessAccountBroker {
    static func claudeCredentialService(configDirectory: String?) -> String {
        guard let configDirectory else { return "Claude Code-credentials" }
        let digest = SHA256.hash(data: Data(configDirectory.precomposedStringWithCanonicalMapping.utf8))
        return "Claude Code-credentials-" + digest.map { String(format: "%02x", $0) }.joined().prefix(8)
    }

    static func claudeCredentialItem(configDirectory: String?, keychainStatus: OSStatus? = nil) -> String {
        let status = keychainStatus ?? SecItemCopyMatching([
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: claudeCredentialService(configDirectory: configDirectory),
            kSecMatchLimit: kSecMatchLimitOne,
            kSecReturnData: false
        ] as CFDictionary, nil)
        switch status {
        case errSecSuccess: return "found"
        case errSecItemNotFound: return "missing"
        default: return "unreadable"
        }
    }
}
