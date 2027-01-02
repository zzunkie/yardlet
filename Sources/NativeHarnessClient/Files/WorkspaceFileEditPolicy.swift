import Foundation

enum WorkspaceFileEditPolicy {
    static func allowsOutsideEditing(
        of url: URL,
        defaults: UserDefaults = .yardlet,
        projectRoots: [URL] = [],
        extraWritableRoots: [URL] = []
    ) -> Bool {
        let resolved = PathRules.current.standardized(PathRules.current.resolvingLinks(url))
        let roots = writableOutsideRoots(defaults: defaults, projectRoots: projectRoots) + extraWritableRoots
        return roots.contains { root in
            let normalizedRoot = PathRules.current.standardized(PathRules.current.resolvingLinks(root))
            return PathRules.current.isInside(resolved, folder: normalizedRoot)
        }
    }

    static func writableOutsideRoots(defaults: UserDefaults = .yardlet, projectRoots: [URL] = []) -> [URL] {
        var roots: [URL] = [
            NoteFolder.resolve(in: defaults, projectRoots: projectRoots),
            ChatWorkspaces.yardletRoot(),
            HermesProfileFolders.live().root
        ]
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            roots.append(appSupport.appending(path: "Yardlet/Bots", directoryHint: .isDirectory))
        }
        return roots
    }
}
