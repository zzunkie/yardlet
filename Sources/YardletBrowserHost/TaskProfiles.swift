import Foundation

struct TaskProfiles {
    let rootCache: String
    let defaultProfile: String

    static let ephemeralPrefix = "ephemeral:"

    struct Prepared {
        var path: String
        var seed: String?
    }

    func path(forKey key: String?) -> String {
        guard let key, (1...64).contains(key.count),
              key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return "" }
        return rootCache + "/Task-" + key
    }

    func path(for profile: [String: Any]?) -> String {
        guard let profile, let key = profile["key"] as? String else { return "" }
        switch profile["kind"] as? String {
        case nil: return path(forKey: key)
        case "named": return UUID(uuidString: key).map { rootCache + "/Profile-" + $0.uuidString } ?? ""
        case "ephemeral": return UUID(uuidString: key).map { Self.ephemeralPrefix + $0.uuidString } ?? ""
        default: return ""
        }
    }

    func prepare(_ profile: [String: Any]?) -> Prepared? {
        let path = path(for: profile)
        guard let profile, !path.isEmpty else { return nil }
        var prepared = Prepared(path: path)
        guard !path.hasPrefix(Self.ephemeralPrefix), !FileManager.default.fileExists(atPath: path) else { return prepared }
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        if profile["passkeys"] as? Bool != false { copyPasskeyMetadataKey(to: path) }
        if profile["kind"] == nil {
            let named = self.path(forKey: profile["seedFrom"] as? String)
            prepared.seed = !named.isEmpty && FileManager.default.fileExists(atPath: named) ? named : ""
        }
        return prepared
    }

    private func copyPasskeyMetadataKey(to folder: String) {
        guard let data = FileManager.default.contents(atPath: defaultProfile + "/Preferences"),
              let preferences = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let webauthn = preferences["webauthn"] as? [String: Any],
              let touchID = webauthn["touchid"] as? [String: Any],
              let secret = touchID["metadata_secret"] as? String else { return }
        let seeded: [String: Any] = ["webauthn": ["touchid": ["metadata_secret": secret]]]
        guard let output = try? JSONSerialization.data(withJSONObject: seeded) else { return }
        FileManager.default.createFile(atPath: folder + "/Preferences", contents: output,
                                       attributes: [.posixPermissions: 0o600])
    }
}
