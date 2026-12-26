import Foundation

enum RuntimeRelocation {
    static func successor(
        of url: URL,
        for harness: HarnessKind,
        fileManager: FileManager = .default
    ) -> URL? {
        let recorded = url.standardizedFileURL
        guard !ExecutableLookup.current.isProgram(recorded, fileManager: fileManager) else { return nil }
        let candidates: [URL]
        switch harness {
        case .codex:
            candidates = chatGPTCodexCandidates(near: recorded)
        case .claudeCode:
            candidates = claudeDesktopCandidates(near: recorded, fileManager: fileManager)
        default:
            candidates = []
        }
        return candidates.first { ExecutableLookup.current.isProgram($0, fileManager: fileManager) }
    }

    static func chatGPTCodexLayouts(inAppAt appURL: URL) -> [URL] {
        let resources = appURL
            .appending(path: "Contents", directoryHint: .isDirectory)
            .appending(path: "Resources", directoryHint: .isDirectory)
        return [
            resources.appending(path: "codex-cli/bin/codex"),
            resources.appending(path: "codex")
        ]
    }

    private static func chatGPTCodexCandidates(near recorded: URL) -> [URL] {
        guard let appURL = enclosingBundle(named: "ChatGPT.app", of: recorded) else { return [] }
        return chatGPTCodexLayouts(inAppAt: appURL).filter { $0 != recorded }
    }

    static func claudeDesktopLayouts(inVersionsRoot versionsRoot: URL,
        fileManager: FileManager = .default) -> [URL] {
        guard let versions = try? fileManager.contentsOfDirectory(at: versionsRoot,
            includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return [] }
        return versions.sorted {
            $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending
        }.flatMap { version -> [URL] in
            let legacy = claudeDesktopProgram(in: version)
            let packages = (try? fileManager.contentsOfDirectory(at: version,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? []
            let ready = packages.filter { package in
                guard let values = try? package.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      values.isDirectory == true, values.isSymbolicLink != true,
                      let marker = try? package.appending(path: ".verified").resourceValues(forKeys: [.isRegularFileKey]),
                      marker.isRegularFile == true else { return false }
                return true
            }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            return [legacy] + ready.map(claudeDesktopProgram)
        }.filter { ExecutableLookup.current.isProgram($0, fileManager: fileManager) }
    }

    private static func claudeDesktopProgram(in folder: URL) -> URL {
        folder.appending(path: ExecutableLookup.current.isWindows ? "claude.exe" : "claude.app/Contents/MacOS/claude")
            .standardizedFileURL
    }

    private static func claudeDesktopCandidates(near recorded: URL, fileManager: FileManager) -> [URL] {
        let components = recorded.pathComponents
        guard let index = components.lastIndex(of: "claude-code"), index > 0,
              components[index - 1] == "Claude" else { return [] }
        let versionsRoot = components[(index + 1)...].reduce(recorded) { folder, _ in folder.deletingLastPathComponent() }
        return claudeDesktopLayouts(inVersionsRoot: versionsRoot, fileManager: fileManager)
    }

    private static func enclosingBundle(named name: String, of url: URL) -> URL? {
        let components = url.pathComponents
        guard let index = components.lastIndex(of: name) else { return nil }
        return URL(filePath: NSString.path(withComponents: Array(components[...index])), directoryHint: .isDirectory)
    }
}
