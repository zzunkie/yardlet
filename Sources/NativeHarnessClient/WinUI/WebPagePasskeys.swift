import Foundation

struct WebPagePasskeys: Equatable {
    static let detach = "WebAuthn.disable"

    private(set) var isAttached = false
    private(set) var owesDetach = false

    mutating func answered(_ method: String, succeeded: Bool) -> String? {
        switch method {
        case "WebAuthn.enable":
            guard succeeded else { return nil }
            isAttached = true
            owesDetach = false
            return nil
        case "WebAuthn.addVirtualAuthenticator":
            return succeeded ? "passkey authenticator attached" : "passkey authenticator not made"
        case "WebAuthn.addCredential":
            return succeeded ? "passkey authenticator holds a passkey" : "passkey authenticator took no passkey"
        case Self.detach:
            guard isAttached else { return nil }
            isAttached = !succeeded
            owesDetach = !succeeded
            return succeeded ? "passkey authenticator detached" : "passkey authenticator not detached"
        default:
            return nil
        }
    }

    static func words(ofEvent name: String) -> String? {
        switch name {
        case "WebAuthn.credentialAdded": "passkey made with the authenticator"
        case "WebAuthn.credentialAsserted": "passkey used with the authenticator"
        default: nil
        }
    }
}

enum BrowserPanelPasskeyRule {
    static func keeps(isVaultOn: Bool, hasItem: Bool, isCrashed: Bool, isSameSite: Bool) -> Bool {
        isVaultOn && hasItem && !isCrashed && isSameSite
    }

    static func isSameSite(_ address: String?, as start: String, suffixes: PublicSuffixList) -> Bool {
        guard let address, let site = VaultSite.suggestion(for: start, suffixes: suffixes) else { return false }
        return VaultSite.matches(site, origin: address)
    }
}
