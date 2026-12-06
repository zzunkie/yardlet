import Foundation

struct TaskProfiles {
    let rootCache: String
    let defaultProfile: String

    struct Prepared {
        var path: String
        var seed: String?
    }

    func path(forKey key: String?) -> String {
        guard let key, (1...64).contains(key.count),
              key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return "" }
        return rootCache + "/Task-" + key
    }

    func prepare(_ profile: [String: Any]?) -> Prepared? {
        guard let key = profile?["key"] as? String else { return nil }
        let path = path(forKey: key)
        guard !path.isEmpty else { return nil }
        var prepared = Prepared(path: path)
        if !FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            copyPasskeyMetadataKey(to: path)
            let named = self.path(forKey: profile?["seedFrom"] as? String)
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
