import Foundation

struct PermittedOutsideLocation: Equatable, Sendable {
    let root: URL
    let relativePath: String
}

enum WorkspaceFileEditPolicy {
    static func allowsOutsideEditing(
        of url: URL,
        defaults: UserDefaults = .yardlet,
        projectRoots: [URL] = [],
        extraWritableRoots: [URL] = [],
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        permittedOutsideLocation(
            of: url,
            defaults: defaults,
            projectRoots: projectRoots,
            extraWritableRoots: extraWritableRoots,
            home: home,
            environment: environment
        ) != nil
    }

    static func permittedOutsideLocation(
        of url: URL,
        defaults: UserDefaults = .yardlet,
        projectRoots: [URL] = [],
        extraWritableRoots: [URL] = [],
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> PermittedOutsideLocation? {
        let roots = writableOutsideRoots(defaults: defaults, projectRoots: projectRoots, home: home) + extraWritableRoots
        for root in roots {
            if let match = match(url, under: root) {
                return match
            }
        }
        return matchHermesMemoryFile(url, environment: environment)
    }

    static func writableOutsideRoots(
        defaults: UserDefaults = .yardlet,
        projectRoots: [URL] = [],
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        let storage = home.appending(path: YardletProduct.storageDirectoryName, directoryHint: .isDirectory)
        return [
            NoteFolder.resolve(in: defaults, projectRoots: projectRoots),
            ChatWorkspaces.yardletRoot(home: home),
            storage.appending(path: BotDefinitionStore.folderName, directoryHint: .isDirectory),
            storage.appending(path: "bot-work", directoryHint: .isDirectory)
        ]
    }

    private static func matchHermesMemoryFile(
        _ url: URL,
        environment: [String: String]
    ) -> PermittedOutsideLocation? {
        let folders = HermesProfileFolders.live(environment: environment)
        guard let matched = match(url, under: folders.root) else { return nil }
        let parts = matched.relativePath.split(separator: "/").map(String.init)
        guard isAllowedHermesMemoryPath(parts) else { return nil }
        let resolvedURL = resolveDeepestExisting(url)
        guard let resolvedRelative = PathRules.current.relativePath(of: resolvedURL, in: matched.root) else { return nil }
        let resolvedParts = resolvedRelative.split(separator: "/").map(String.init)
        guard isAllowedHermesMemoryPath(resolvedParts), resolvedParts == parts else { return nil }
        return matched
    }

    private static func isAllowedHermesMemoryPath(_ parts: [String]) -> Bool {
        guard parts.count >= 3, parts[0] == "profiles", HermesProfileFolders.isProfileName(parts[1]) else {
            return false
        }
        if parts.count == 3 {
            return parts[2] == PersonalAgentMemoryFile.Kind.soul.rawValue
        }
        if parts.count == 4 {
            return parts[2] == "memories"
                && (parts[3] == PersonalAgentMemoryFile.Kind.user.rawValue
                    || parts[3] == PersonalAgentMemoryFile.Kind.memory.rawValue)
        }
        return false
    }

    private static func match(_ url: URL, under root: URL) -> PermittedOutsideLocation? {
        let resolvedRoot = resolveDeepestExisting(root)
        let resolvedURL = resolveDeepestExisting(url)
        guard let verifiedRelative = PathRules.current.relativePath(of: resolvedURL, in: resolvedRoot),
              !verifiedRelative.isEmpty else { return nil }
        guard let lexicalRelative = lexicalRelativePath(of: url, underResolvedRoot: resolvedRoot),
              !lexicalRelative.isEmpty else { return nil }
        let parts = lexicalRelative.split(separator: "/").map(String.init)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\\") }) else {
            return nil
        }
        return PermittedOutsideLocation(root: resolvedRoot, relativePath: parts.joined(separator: "/"))
    }

    private static func lexicalRelativePath(of url: URL, underResolvedRoot resolvedRoot: URL) -> String? {
        let rules = PathRules.current
        let rootKey = rules.key(rules.path(of: resolvedRoot))
        let standardized = rules.standardized(url)
        if let direct = rules.relativePath(of: standardized, in: resolvedRoot), !direct.isEmpty {
            return direct
        }
        var current = standardized
        var tail: [String] = []
        while true {
            let parent = current.deletingLastPathComponent()
            let currentPath = rules.path(of: current)
            let parentPath = rules.path(of: parent)
            if rules.key(currentPath) == rules.key(parentPath) { break }
            tail.insert(current.lastPathComponent, at: 0)
            let resolvedParent = resolveDeepestExisting(parent)
            if rules.key(rules.path(of: resolvedParent)) == rootKey {
                return tail.joined(separator: "/")
            }
            current = parent
        }
        return nil
    }

    static func resolveDeepestExisting(_ url: URL, fileManager: FileManager = .default) -> URL {
        let rules = PathRules.current
        let standardized = rules.standardized(url)
        var current = standardized
        var missing: [String] = []
        while !itemExistsIncludingSymlink(at: current, fileManager: fileManager) {
            let parent = current.deletingLastPathComponent()
            if rules.key(rules.path(of: parent)) == rules.key(rules.path(of: current)) {
                return rules.standardized(rules.resolvingLinks(standardized))
            }
            missing.insert(current.lastPathComponent, at: 0)
            current = parent
        }
        var resolved = rules.standardized(rules.resolvingLinks(current))
        for component in missing {
            resolved = resolved.appending(path: component)
        }
        return rules.standardized(resolved)
    }

    private static func itemExistsIncludingSymlink(at url: URL, fileManager: FileManager) -> Bool {
        let path = PathRules.current.nativePath(of: url)
        return (try? fileManager.attributesOfItem(atPath: path)) != nil
    }
}
