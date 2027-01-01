import Foundation
import YardletRemote

enum RequestLocation {
    static func abbreviated(_ path: String, home: String = FileManager.default.homeDirectoryForCurrentUser.path,
                            rules: PathRules = .current) -> String {
        guard !rules.isWindows else { return path.hasPrefix("/") ? PathRules.written(path) : rules.nativePath(path) }
        guard path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }
}
