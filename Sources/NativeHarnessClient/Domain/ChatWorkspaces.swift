import Foundation

enum ChatWorkspaces {
    static func yardletRoot(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appending(path: "Documents/Yardlet", directoryHint: .isDirectory)
    }

    static func roots(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        [yardletRoot(home: home),
         home.appending(path: "Documents/Codex", directoryHint: .isDirectory)] + OtherAppFolders.claudeChats(home: home)
    }

    static func isChat(_ workspace: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let key = home.path(percentEncoded: false) + "\u{0}" + workspace.path(percentEncoded: false)
        if let known = answers.value(for: key) { return known }
        let folder = workspace.standardizedFileURL
        guard DiskLook.isQuick(folder) else { return roots(home: home).contains { contains($0.standardizedFileURL, folder) } }
        let resolved = folder.resolvingSymlinksInPath()
        let isChat = roots(home: home).contains { root in
            let root = root.standardizedFileURL
            return contains(root, folder) || contains(root.resolvingSymlinksInPath(), resolved)
        }
        answers.set(isChat, for: key)
        return isChat
    }

    private static func contains(_ root: URL, _ folder: URL) -> Bool {
        PathRules.current.isStrictlyInside(folder, folder: root)
    }

    static let newChatName = "new-chat"

    static func makeFolder(in root: URL, on date: Date = Date(), fileManager: FileManager = .default) throws -> URL {
        let day = root.appending(path: dayName(for: date), directoryHint: .isDirectory)
        try fileManager.createDirectory(at: day, withIntermediateDirectories: true)
        var number = 1
        while true {
            let name = number == 1 ? newChatName : "\(newChatName)-\(number)"
            let folder = day.appending(path: name, directoryHint: .isDirectory)
            do {
                try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)
                return Project.canonical(folder)
            } catch where fileManager.fileExists(atPath: folder.path(percentEncoded: false)) {
                number += 1
            }
        }
    }

    static func dayName(for date: Date) -> String {
        let day = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    private static let answers = Answers()

    private final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: Bool] = [:]

        func value(for key: String) -> Bool? {
            lock.lock()
            defer { lock.unlock() }
            return values[key]
        }

        func set(_ value: Bool, for key: String) {
            lock.lock()
            defer { lock.unlock() }
            values[key] = value
        }
    }
}
