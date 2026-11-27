import Foundation
import Security

enum MacCodeSigning {
    static let hasTeam: Bool? = {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        let status = SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
        if status == errSecCSUnsigned { return false }
        guard status == errSecSuccess, let signing = information as? [String: Any] else { return nil }
        return (signing[kSecCodeInfoTeamIdentifier as String] as? String)?.isEmpty == false
    }()
}
