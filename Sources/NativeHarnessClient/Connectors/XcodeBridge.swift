import Foundation

enum XcodeBridge {
    static let defaultExecutable = URL(filePath: "/Applications/Xcode.app/Contents/Developer/usr/bin/mcpbridge")

    static func locate(environment: [String: String] = ProcessInfo.processInfo.environment,
                       selectLink: String = "/var/db/xcode_select_link",
                       applications: URL = URL(filePath: "/Applications", directoryHint: .isDirectory),
                       fileManager: FileManager = .default) -> URL? {
        var developerDirectories: [URL] = []
        if let chosen = environment["DEVELOPER_DIR"], !chosen.isEmpty {
            let url = URL(filePath: chosen, directoryHint: .isDirectory)
            developerDirectories.append(url.pathExtension == "app" ? url.appending(path: "Contents/Developer") : url)
        }
        if let selected = try? fileManager.destinationOfSymbolicLink(atPath: selectLink) {
            developerDirectories.append(URL(filePath: selected, directoryHint: .isDirectory))
        }
        for name in ["Xcode.app", "Xcode-beta.app"] {
            developerDirectories.append(applications.appending(path: "\(name)/Contents/Developer", directoryHint: .isDirectory))
        }
        return developerDirectories.lazy
            .map { $0.appending(path: "usr/bin/mcpbridge") }
            .first { fileManager.isExecutableFile(atPath: $0.path(percentEncoded: false)) }
    }

    static func app(of bridge: URL) -> URL? {
        let app = bridge.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return app.pathExtension == "app" ? app : nil
    }

    static func version(of bridge: URL) -> String? {
        guard let app = app(of: bridge),
              let info = NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist")) as? [String: Any]
        else { return nil }
        return info["CFBundleShortVersionString"] as? String
    }
}
