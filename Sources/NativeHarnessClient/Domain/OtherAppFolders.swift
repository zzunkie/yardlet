import Foundation

enum OtherAppFolders {
    static func support(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
#if os(Windows)
        home.appending(path: "AppData/Roaming", directoryHint: .isDirectory)
#else
        home.appending(path: "Library/Application Support", directoryHint: .isDirectory)
#endif
    }

    static func claude(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        let folder = support(home: home).appending(path: "Claude", directoryHint: .isDirectory)
#if os(Windows)
        let found = ([folder] + packagedClaude(home: home)).filter(isFolder)
        guard var used = found.first else { return folder }
        for other in found.dropFirst() where lastUse(of: other) > lastUse(of: used) { used = other }
        return used
#else
        return folder
#endif
    }

    static func claudeChats(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        var folders = [support(home: home).appending(path: "Claude", directoryHint: .isDirectory)]
#if os(Windows)
        folders += packagedClaude(home: home)
#endif
        return folders.map { $0.appending(path: "scratch-workspaces", directoryHint: .isDirectory) }
    }

#if os(Windows)
    private static func packagedClaude(home: URL) -> [URL] {
        let packages = home.appending(path: "AppData/Local/Packages", directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: packages.path(percentEncoded: false))) ?? []
        return names.filter { $0.hasPrefix("Claude_") }.sorted()
            .map { packages.appending(path: "\($0)/LocalCache/Roaming/Claude", directoryHint: .isDirectory) }
    }

    private static func lastUse(of folder: URL) -> Date {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder,
                                                                  includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { !$0.lastPathComponent.hasPrefix("claude_desktop_config") }
            .compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
            .max() ?? .distantPast
    }

    private static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
            && isDirectory.boolValue
    }
#endif
}
