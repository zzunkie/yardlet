import Foundation
import Security

extension HarnessAccountBroker {
    static func antigravityCredentialState(keychainStatus: OSStatus? = nil) -> AccountAuthState {
        let status = keychainStatus ?? SecItemCopyMatching([
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "gemini",
            kSecAttrAccount: "antigravity",
            kSecMatchLimit: kSecMatchLimitOne,
            kSecReturnData: false
        ] as CFDictionary, nil)
        switch status {
        case errSecSuccess: return .signedIn
        case errSecItemNotFound: return .signedOut
        default: return .unknown
        }
    }
}
