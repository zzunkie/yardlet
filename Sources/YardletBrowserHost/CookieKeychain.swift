import Foundation
import Security

enum CookieKeychain {
    static let developerIDRequirement = "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists "
        + "and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"

    static func usesLoginKeychain(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        guard environment["YARDLET_BROWSER_KEYCHAIN"] != "mock" else { return false }
        var code: SecCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(developerIDRequirement as CFString, [], &requirement) == errSecSuccess,
              let requirement
        else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    static func switches(_ switches: String, usesLoginKeychain: Bool) -> String {
        usesLoginKeychain ? switches : (["use-mock-keychain", switches].filter { !$0.isEmpty }.joined(separator: " "))
    }
}
