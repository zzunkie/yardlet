import Foundation

enum NoteFolder {
    static let key = "YardletNotesFolder"
    static let names = ["Notes", "Yardlet Notes"]

    static func chosen(in defaults: UserDefaults) -> URL? {
        guard let path = defaults.string(forKey: key), !path.isEmpty else { return nil }
        return PathRules.current.standardized(URL(filePath: path, directoryHint: .isDirectory))
    }

    static func resolve(in defaults: UserDefaults, projectRoots: [URL],
                        root: @autoclosure () -> URL = ChatWorkspaces.yardletRoot()) -> URL {
        chosen(in: defaults).map { movedPlace(of: $0) ?? $0 } ?? candidate(in: root(), avoiding: projectRoots)
    }

    static func movedPlace(of folder: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                           moved: PersonalFolder.Places = PersonalFolder.movedPlaces) -> URL? {
        guard PathRules.current.isWindows, DiskLook.isQuick(folder), itemType(at: folder) == nil,
              let place = PersonalFolder.movedPlace(of: folder, home: home, moved: moved),
              DiskLook.isQuick(place), itemType(at: place) == .typeDirectory else { return nil }
        return place
    }

    static func problem(choosing folder: URL, projectRoots: [URL]) -> NoteFolderProblem? {
        switch itemType(at: folder) {
        case .typeDirectory?: isClaimed(folder, by: projectRoots.map { components(of: $0) }) ? .holdsProject : nil
        case nil: .missing
        default: .notAFolder
        }
    }

    static func remember(_ folder: URL, in defaults: UserDefaults) {
        let folder = PathRules.current.standardized(folder)
        guard chosen(in: defaults) != folder else { return }
        defaults.set(PathRules.current.isWindows ? folder.nativePath : folder.path(percentEncoded: false), forKey: key)
    }

    static func candidate(in root: URL, avoiding projectRoots: [URL], fileManager: FileManager = .default) -> URL {
        let claimed = projectRoots.map { components(of: $0) }
        var number = 1
        while true {
            let name = number <= names.count ? names[number - 1] : "\(names[0]) \(number - names.count + 1)"
            let folder = root.appending(path: name, directoryHint: .isDirectory).standardizedFileURL
            if !isClaimed(folder, by: claimed), isUsable(folder, fileManager: fileManager) { return folder }
            number += 1
        }
    }

    private static func isClaimed(_ folder: URL, by projects: [[String]]) -> Bool {
        let place = components(of: folder)
        return projects.contains { $0.count >= place.count && Array($0.prefix(place.count)) == place }
    }

    private static func isUsable(_ folder: URL, fileManager: FileManager) -> Bool {
        guard let type = itemType(at: folder, fileManager: fileManager) else { return true }
        return type == .typeDirectory
    }

    static func itemType(at url: URL, fileManager: FileManager = .default) -> FileAttributeType? {
#if os(Windows)
        return WindowsNoteFiles.type(of: url)
#else
        var path = url.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return (try? fileManager.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
#endif
    }

    static func components(of url: URL) -> [String] {
        url.standardizedFileURL.pathComponents.map { $0.precomposedStringWithCanonicalMapping.lowercased() }
    }
}

enum NoteFolderProblem: LocalizedError, Equatable {
    case missing, notAFolder, holdsProject

    var errorDescription: String? {
        switch self {
        case .missing: L10n.string("This folder doesn't exist anymore.")
        case .notAFolder: L10n.string("Choose the folder itself, not a file or a link to it.")
        case .holdsProject: L10n.string("This folder belongs to a project. Choose or make another one for your notes.")
        }
    }
}

struct NoteFolderMark: Equatable, Sendable {
    var date: Date?
#if os(Windows)
    var files: [WindowsNoteFiles.Entry] = []
#endif
}
