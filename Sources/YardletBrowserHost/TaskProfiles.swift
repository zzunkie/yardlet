import Foundation

struct TaskProfiles {
    let rootCache: String
    let defaultProfile: String

    static let ephemeralPrefix = "ephemeral:"
    static let publicWebPrefix = "ephemeral:public-web/"

    struct Prepared {
        var path: String
        var seed: String?
    }

    func path(forKey key: String?) -> String {
        guard let key, (1...64).contains(key.count),
              key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return "" }
        return rootCache + "/Task-" + key
    }

    func path(for requested: Any?) -> String? {
        guard let requested else { return "" }
        guard let profile = requested as? [String: Any], let key = profile["key"] as? String else { return nil }
        let path: String
        switch profile["kind"] {
        case nil: path = self.path(forKey: key)
        case let kind as String where kind == "named":
            path = UUID(uuidString: key).map { rootCache + "/Profile-" + $0.uuidString } ?? ""
        case let kind as String where kind == "ephemeral":
            let place = profile["publicWebOnly"] as? Bool == true ? Self.publicWebPrefix : Self.ephemeralPrefix
            path = UUID(uuidString: key).map { place + $0.uuidString } ?? ""
        default: path = ""
        }
        return path.isEmpty ? nil : path
    }

    func prepare(_ requested: Any?) -> Prepared? {
        guard let path = path(for: requested) else { return nil }
        var prepared = Prepared(path: path)
        guard let profile = requested as? [String: Any] else { return prepared }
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
