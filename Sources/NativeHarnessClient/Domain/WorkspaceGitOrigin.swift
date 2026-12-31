import Foundation

struct WorkspaceGitOrigin: Equatable, Sendable {
    var originWorkspacePath: String?
    var worktreeName: String?
    var branch: String?

    static let none = WorkspaceGitOrigin()

    var isWorktree: Bool { originWorkspacePath != nil }
    var isEmpty: Bool { originWorkspacePath == nil && worktreeName == nil && branch == nil }

    var originWorkspaceURL: URL? {
        originWorkspacePath.map { URL(filePath: $0, directoryHint: .isDirectory) }
    }
}

struct GitMetadataReader: Sendable {
    enum EntryKind: Equatable, Sendable {
        case file
        case directory
    }

    var kind: @Sendable (String) -> EntryKind?
    var text: @Sendable (String) -> String?

    static let live = GitMetadataReader(
        kind: { path in
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
                return nil
            }
            return isDirectory.boolValue ? .directory : .file
        },
        text: { path in
            guard let data = FileManager.default.contents(atPath: path) else { return nil }
            return String(data: data, encoding: .utf8)
        }
    )
}

enum GitWorktreeOriginResolver {
    static func resolve(
        workspaceURL: URL,
        reader: GitMetadataReader = .live
    ) -> WorkspaceGitOrigin {
        guard let marker = repositoryMarker(from: workspaceURL, reader: reader) else {
            return .none
        }
        if marker.kind == .directory {
            return WorkspaceGitOrigin(branch: branch(inGitDirectory: marker.gitPath, reader: reader))
        }
        guard let gitDirectory = linkedGitDirectory(
            fromFile: marker.gitPath,
            toplevel: marker.toplevel,
            reader: reader
        ) else { return .none }
        let branch = branch(inGitDirectory: gitDirectory, reader: reader)
        guard let commonDirectory = commonGitDirectory(for: gitDirectory, reader: reader),
              commonDirectory != gitDirectory,
              URL(filePath: commonDirectory).lastPathComponent == ".git"
        else { return WorkspaceGitOrigin(branch: branch) }
        let origin = normalized(URL(filePath: commonDirectory).deletingLastPathComponent())
        guard origin != marker.toplevel else { return WorkspaceGitOrigin(branch: branch) }
        return WorkspaceGitOrigin(
            originWorkspacePath: origin,
            worktreeName: URL(filePath: marker.toplevel).lastPathComponent,
            branch: branch
        )
    }

    static func isInRepository(_ workspaceURL: URL, reader: GitMetadataReader = .live) -> Bool {
        repositoryMarker(from: workspaceURL, reader: reader) != nil
    }

    private static func sharedGitDirectory(_ workspaceURL: URL, reader: GitMetadataReader) -> String? {
        guard let marker = repositoryMarker(from: workspaceURL, reader: reader) else { return nil }
        if marker.kind == .directory { return marker.gitPath }
        guard let linked = linkedGitDirectory(fromFile: marker.gitPath, toplevel: marker.toplevel,
                                              reader: reader) else { return nil }
        return commonGitDirectory(for: linked, reader: reader) ?? linked
    }

    static func defaultBranches(_ workspaceURL: URL, reader: GitMetadataReader = .live) -> Set<String> {
        guard let gitDirectory = sharedGitDirectory(workspaceURL, reader: reader) else { return [] }
        var names = Set<String>()
        for remote in ["origin", "upstream"] {
            guard let text = reader.text(gitDirectory + "/refs/remotes/\(remote)/HEAD") else { continue }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let prefix = "ref: refs/remotes/\(remote)/"
            if trimmed.hasPrefix(prefix), trimmed.count > prefix.count { names.insert(String(trimmed.dropFirst(prefix.count))) }
        }
        return names.isEmpty ? ["main", "master"] : names
    }

    static func remoteURLs(_ workspaceURL: URL, reader: GitMetadataReader = .live) -> [String] {
        guard let gitDirectory = sharedGitDirectory(workspaceURL, reader: reader),
              let config = reader.text(gitDirectory + "/config") else { return [] }
        var urls: [String] = []
        var inRemote = false
        for line in config.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") {
                inRemote = trimmed.lowercased().hasPrefix("[remote ")
                continue
            }
            guard inRemote, let equals = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            let value = trimmed[trimmed.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if (key == "url" || key == "pushurl"), !value.isEmpty { urls.append(value) }
        }
        return urls
    }

    static func hasGitHubRemote(_ workspaceURL: URL, reader: GitMetadataReader = .live) -> Bool {
        remoteURLs(workspaceURL, reader: reader).contains { url in
            let lowered = url.lowercased()
            let host: Substring
            if let scheme = lowered.range(of: "://") {
                let rest = lowered[scheme.upperBound...]
                let authority = rest.prefix { $0 != "/" }
                host = authority.split(separator: "@").last?.split(separator: ":").first ?? authority
            } else {
                let authority = lowered.prefix { $0 != ":" }
                host = authority.split(separator: "@").last ?? authority
            }
            return host == "github.com" || host.hasSuffix(".github.com") || host.contains("github")
        }
    }

    static func currentBranch(_ workspaceURL: URL, reader: GitMetadataReader = .live) -> String? {
        resolve(workspaceURL: workspaceURL, reader: reader).branch
    }

    private struct Marker {
        let toplevel: String
        let gitPath: String
        let kind: GitMetadataReader.EntryKind
    }

    private static func repositoryMarker(
        from workspaceURL: URL,
        reader: GitMetadataReader
    ) -> Marker? {
        var current = normalized(workspaceURL)
        for _ in 0..<64 {
            let gitPath = current.hasSuffix("/") ? current + ".git" : current + "/.git"
            if let kind = reader.kind(gitPath) {
                return Marker(toplevel: current, gitPath: gitPath, kind: kind)
            }
            guard let parent = parentFolder(of: current) else { return nil }
            current = parent
        }
        return nil
    }

    private static func parentFolder(of path: String) -> String? {
        guard path != "/", let slash = path.lastIndex(of: "/") else { return nil }
        let parent = slash == path.startIndex ? "/" : String(path[..<slash])
        return PathRules.current.isAbsolute(parent) ? parent : nil
    }

    private static func linkedGitDirectory(
        fromFile path: String,
        toplevel: String,
        reader: GitMetadataReader
    ) -> String? {
        guard let contents = reader.text(path) else { return nil }
        for line in contents.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("gitdir:") else { continue }
            let value = trimmed.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { return nil }
            return resolved(value, relativeTo: toplevel)
        }
        return nil
    }

    private static func commonGitDirectory(
        for gitDirectory: String,
        reader: GitMetadataReader
    ) -> String? {
        if let contents = reader.text(gitDirectory + "/commondir") {
            let value = contents.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return resolved(value, relativeTo: gitDirectory) }
        }
        let url = URL(filePath: gitDirectory, directoryHint: .isDirectory)
        guard url.deletingLastPathComponent().lastPathComponent == "worktrees" else { return nil }
        return normalized(url.deletingLastPathComponent().deletingLastPathComponent())
    }

    private static func branch(inGitDirectory path: String, reader: GitMetadataReader) -> String? {
        guard let contents = reader.text(path + "/HEAD") else { return nil }
        let trimmed = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("ref:") else { return nil }
        let reference = trimmed.dropFirst("ref:".count).trimmingCharacters(in: .whitespaces)
        guard reference.hasPrefix("refs/heads/") else { return nil }
        let name = String(reference.dropFirst("refs/heads/".count))
        return name.isEmpty || name == ".invalid" ? nil : name
    }

    private static func resolved(_ path: String, relativeTo base: String) -> String {
        normalized(PathRules.current.url(for: path, in: URL(filePath: base, directoryHint: .isDirectory)))
    }

    private static func normalized(_ url: URL) -> String {
        ProjectSidebarPresentation.normalizedPath(for: url)
    }
}

enum SidebarWorktreeProjection {
    static func detail(for session: SessionRecord) -> String? {
        guard session.originWorkspacePath != nil else { return nil }
        if let name = trimmed(session.worktreeName) { return name }
        return trimmed(session.branch)
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }
}
