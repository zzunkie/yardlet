import Foundation

enum GitLeftLock {
    static func words(in message: String) -> String? {
        guard let path = message.firstMatch(of: /Unable to create '(.+?\.lock)': File exists/)?.1 else { return nil }
        return L10n.format("Another Git command is working in this repository, or one that stopped left “%@” behind. If no Git command is running, delete that file, then try again.",
                           PathRules.current.nativePath(String(path)))
    }
}
