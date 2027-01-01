import Foundation

struct ChatFolderRefused: LocalizedError, Equatable {
    var errorDescription: String? {
        L10n.string("Windows didn't let Yardlet make a folder in Documents. If Controlled folder access is on, allow Yardlet and your agents' programs in Windows Security.")
    }
}

enum ChatWorkspaces {
    static let appFolders = ["Yardlet", "Codex"]

    static func yardletRoot(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                            moved: PersonalFolder.Places = PersonalFolder.movedPlaces) -> URL {
        PersonalFolder.documents.places(home: home, moved: moved)[0].appending(path: "Yardlet", directoryHint: .isDirectory)
    }

    static func roots(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                      moved: PersonalFolder.Places = PersonalFolder.movedPlaces) -> [URL] {
        PersonalFolder.documents.places(home: home, moved: moved).flatMap { documents in
            appFolders.map { documents.appending(path: $0, directoryHint: .isDirectory) }
        } + OtherAppFolders.claudeChats(home: home)
    }

    static func isChat(_ workspace: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let key = home.path(percentEncoded: false) + "\u{0}" + workspace.path(percentEncoded: false)
        if let known = answers.value(for: key) { return known }
        let folder = workspace.standardizedFileURL
#if os(Windows)
        if isNamedAsChat(folder) {
            answers.set(true, for: key)
            return true
        }
#endif
        guard DiskLook.isQuick(folder) else { return roots(home: home).contains { contains($0.standardizedFileURL, folder) } }
        let resolved = folder.resolvingSymlinksInPath()
        let isChat = roots(home: home).contains { root in
            let root = root.standardizedFileURL
            return contains(root, folder) || (DiskLook.isQuick(root) && contains(root.resolvingSymlinksInPath(), resolved))
        }
        answers.set(isChat, for: key)
        return isChat
    }

    static func isNamedAsChat(_ folder: URL) -> Bool {
        let names = PathRules.current.names(PathRules.current.path(of: folder))
        return names.indices.dropLast(2).contains { index in
            appFolders.contains { $0.caseInsensitiveCompare(names[index]) == .orderedSame }
                && names[index + 1].wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil
                && names[index + 2].wholeMatch(of: /new-chat(-[0-9]+)?/) != nil
        }
    }

    private static func contains(_ root: URL, _ folder: URL) -> Bool {
        PathRules.current.isStrictlyInside(folder, folder: root)
    }

    static let newChatName = "new-chat"

    static func makeFolder(in root: URL, on date: Date = Date(), fileManager: FileManager = .default) throws -> URL {
        let day = root.appending(path: dayName(for: date), directoryHint: .isDirectory)
        do { try fileManager.createDirectory(at: day, withIntermediateDirectories: true) } catch {
            throw refusal(error, in: root, fileManager: fileManager)
        }
        var number = 1
        while true {
            let name = number == 1 ? newChatName : "\(newChatName)-\(number)"
            let folder = day.appending(path: name, directoryHint: .isDirectory)
            do {
                try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)
                return Project.canonical(folder)
            } catch where fileManager.fileExists(atPath: folder.path(percentEncoded: false)) {
                number += 1
            } catch {
                throw refusal(error, in: root, fileManager: fileManager)
            }
        }
    }

    private static func refusal(_ error: any Error, in root: URL, fileManager: FileManager) -> any Error {
        let refused: [CocoaError.Code] = [.fileNoSuchFile, .fileReadNoSuchFile, .fileWriteNoPermission, .fileReadNoPermission]
        let documents = root.deletingLastPathComponent()
        guard PathRules.current.isWindows, let code = (error as? CocoaError)?.code, refused.contains(code),
              fileManager.fileExists(atPath: documents.nativePath) else { return error }
        return ChatFolderRefused()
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
