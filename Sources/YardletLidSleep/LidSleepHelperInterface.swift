import Foundation
import Security

@objc public protocol LidSleepHelperProtocol {
    func setKeepsAwake(_ keepsAwake: Bool, reply: @escaping @Sendable (Bool) -> Void)
}

public enum LidSleepHelperIdentity {
    public static func label(appIdentifier: String) -> String { "\(appIdentifier).lid-helper" }

    public static func plistName(appIdentifier: String) -> String { "\(label(appIdentifier: appIdentifier)).plist" }

    public static func peerRequirement(identifier: String) -> String? {
        ownTeamIdentifier().map {
            "identifier \"\(identifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\($0)\""
        }
    }

    static func ownTeamIdentifier() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation),
                                            &information) == errSecSuccess,
              let information = information as? [String: Any] else { return nil }
        return information[kSecCodeInfoTeamIdentifier as String] as? String
    }
}
