import Foundation

struct ExternalEditor: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let name: String
    let appURL: URL
}

struct ExternalEditorSpec: Equatable, Sendable {
    let bundleID: String
    let name: String
}

enum ExternalEditorCatalog {
    static let recentKey = "YardletExternalEditorMRU"

    static let known: [ExternalEditorSpec] = [
        .init(bundleID: "com.microsoft.VSCode", name: "Visual Studio Code"),
        .init(bundleID: "com.todesktop.230313mzl4w4u92", name: "Cursor"),
        .init(bundleID: "dev.zed.Zed", name: "Zed"),
        .init(bundleID: "com.apple.dt.Xcode", name: "Xcode"),
        .init(bundleID: "com.exafunction.windsurf", name: "Windsurf"),
        .init(bundleID: "com.sublimetext.4", name: "Sublime Text"),
        .init(bundleID: "com.sublimetext.3", name: "Sublime Text"),
        .init(bundleID: "com.microsoft.VSCodeInsiders", name: "Visual Studio Code - Insiders"),
        .init(bundleID: "com.panic.Nova", name: "Nova"),
        .init(bundleID: "com.barebones.bbedit", name: "BBEdit"),
        .init(bundleID: "com.macromates.TextMate", name: "TextMate"),
        .init(bundleID: "com.jetbrains.intellij", name: "IntelliJ IDEA"),
        .init(bundleID: "com.jetbrains.WebStorm", name: "WebStorm"),
        .init(bundleID: "com.jetbrains.pycharm", name: "PyCharm")
    ]

    static func ordered(_ installed: [ExternalEditor], recentIDs: [String]) -> [ExternalEditor] {
        var seen = Set<String>()
        let unique = installed.filter { seen.insert($0.id).inserted }
        let byID = Dictionary(unique.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [ExternalEditor] = []
        var placed = Set<String>()
        for id in recentIDs {
            if let editor = byID[id], placed.insert(id).inserted {
                result.append(editor)
            }
        }
        for editor in unique where !placed.contains(editor.id) {
            result.append(editor)
        }
        return result
    }

    static func recording(_ editorID: String, recentIDs: [String], limit: Int = 12) -> [String] {
        let filtered = recentIDs.filter { $0 != editorID }
        return Array(([editorID] + filtered).prefix(limit))
    }

    static func isSafeLaunchTarget(_ url: URL, fileManager: FileManager = .default) -> Bool {
        guard url.isFileURL else { return false }
        if let host = url.host, !host.isEmpty, host != "localhost" { return false }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        let path = resolved.path(percentEncoded: false)
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        guard !trimmed.isEmpty, !trimmed.lowercased().hasSuffix(".app") else { return false }
        guard let attrs = try? fileManager.attributesOfItem(atPath: trimmed),
              attrs[.type] as? FileAttributeType == .typeRegular else { return false }
        if let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]) {
            guard values.isRegularFile == true, values.isDirectory != true,
                  values.isPackage != true, values.isSymbolicLink != true else { return false }
        }
        return true
    }

    static func recentIDs(in defaults: UserDefaults = .yardlet) -> [String] {
        defaults.stringArray(forKey: recentKey) ?? []
    }

    static func remember(_ editorID: String, in defaults: UserDefaults = .yardlet) {
        defaults.set(recording(editorID, recentIDs: recentIDs(in: defaults)), forKey: recentKey)
    }
}
