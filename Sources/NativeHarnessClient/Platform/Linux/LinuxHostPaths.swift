import Foundation
import Glibc

enum LinuxHostPaths {
    static func dataRoot(environment: [String: String] = ProcessInfo.processInfo.environment) throws -> URL {
        let root = dataRootLocation(environment: environment)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        _ = chmod(root.path(percentEncoded: false), 0o700)
        return root
    }

    static func dataRootLocation(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let base = environment["XDG_DATA_HOME"], base.hasPrefix("/") {
            return URL(filePath: base, directoryHint: .isDirectory).appending(path: "yardlet", directoryHint: .isDirectory)
        }
        return home(environment: environment).appending(path: ".local/share/yardlet", directoryHint: .isDirectory)
    }

    static func home(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let home = environment["HOME"], home.hasPrefix("/") { return URL(filePath: home, directoryHint: .isDirectory) }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    static func remoteFolder(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        dataRootLocation(environment: environment).appending(path: "remote", directoryHint: .isDirectory)
    }

    static func controlSocket(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        dataRootLocation(environment: environment).appending(path: "host.sock").path(percentEncoded: false)
    }

    static func lockFile(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        dataRootLocation(environment: environment).appending(path: "host.lock").path(percentEncoded: false)
    }
}
