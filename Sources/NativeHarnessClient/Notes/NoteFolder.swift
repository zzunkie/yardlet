import Foundation

enum NoteFolder {
    static let key = "YardletNotesFolder"
    static let names = ["Notes", "Yardlet Notes"]

    static func chosen(in defaults: UserDefaults) -> URL? {
        guard let path = defaults.string(forKey: key), !path.isEmpty else { return nil }
        return URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
    }

    static func resolve(in defaults: UserDefaults, projectRoots: [URL],
                        root: @autoclosure () -> URL = ChatWorkspaces.yardletRoot()) -> URL {
        chosen(in: defaults) ?? candidate(in: root(), avoiding: projectRoots)
    }

    static func remember(_ folder: URL, in defaults: UserDefaults) {
        guard chosen(in: defaults) != folder.standardizedFileURL else { return }
        defaults.set(folder.standardizedFileURL.path(percentEncoded: false), forKey: key)
    }

    static func candidate(in root: URL, avoiding projectRoots: [URL], fileManager: FileManager = .default) -> URL {
        let claimed = projectRoots.map { components(of: $0) }
        var number = 1
        while true {
            let name = number <= names.count ? names[number - 1] : "\(names[0]) \(number - names.count + 1)"
            let folder = root.appending(path: name, directoryHint: .isDirectory).standardizedFileURL
            let place = components(of: folder)
            let isClaimed = claimed.contains { project in
                project.count >= place.count && Array(project.prefix(place.count)) == place
            }
            if !isClaimed, isUsable(folder, fileManager: fileManager) { return folder }
            number += 1
        }
    }

    private static func isUsable(_ folder: URL, fileManager: FileManager) -> Bool {
        guard let type = itemType(at: folder, fileManager: fileManager) else { return true }
        return type == .typeDirectory
    }

    static func itemType(at url: URL, fileManager: FileManager = .default) -> FileAttributeType? {
        var path = url.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return (try? fileManager.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
    }

    static func components(of url: URL) -> [String] {
        url.standardizedFileURL.pathComponents.map { $0.precomposedStringWithCanonicalMapping.lowercased() }
    }
}
