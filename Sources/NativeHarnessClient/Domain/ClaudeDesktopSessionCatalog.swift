import Foundation
import YardletRemote

enum ClaudeDesktopSessionCatalog {
    static let maximumFileBytes = 4 * 1_048_576
    static let maximumFiles = 2_000

    struct Session: Equatable, Sendable {
        var cliSessionID: String
        let title: String?
        let workspaceURL: URL
        let originWorkspaceURL: URL?
        let worktreeName: String?
        let branch: String?
        let model: String?
        let effort: String?
        let permissionMode: String?
        let isArchived: Bool
        var lastActivityAt: Date?
        var desktopSessionID: String? = nil
        var startedFromDesktopSessionID: String? = nil
        var additionalDirectories: [URL] = []
        var earlierConversations: [EarlierConversation] = []
        var pullRequests: [TaskPullRequestLink] = []
    }

    struct EarlierConversation: Equatable, Sendable {
        let cliSessionID: String
        let leftAt: Date?
    }

    static func defaultRoot(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        OtherAppFolders.claude(home: home).appending(path: "claude-code-sessions", directoryHint: .isDirectory)
    }

    static func session(from data: Data) -> Session? {
        guard data.count <= maximumFileBytes,
              let value = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = text(value["cliSessionId"]), UUID(uuidString: id) != nil,
              let cwd = text(value["cwd"]), PathRules.current.isAbsolute(cwd) else { return nil }
        let workspace = URL(filePath: cwd, directoryHint: .isDirectory).standardizedFileURL
        let origin = text(value["originCwd"]).flatMap { path -> URL? in
            guard PathRules.current.isAbsolute(path) else { return nil }
            let origin = URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
            let base = ProjectSidebarPresentation.normalizedPath(for: origin)
            let folder = ProjectSidebarPresentation.normalizedPath(for: workspace)
            return PathRules.current.isStrictlyInside(folder, folder: base) ? origin : nil
        }
        let leftAt = value["priorCliSessionLeftAt"] as? [String: Any] ?? [:]
        let earlier = ((value["priorCliSessionIds"] as? [Any]) ?? []).prefix(64).compactMap { item -> EarlierConversation? in
            guard let prior = text(item), UUID(uuidString: prior) != nil, prior.lowercased() != id.lowercased()
            else { return nil }
            return EarlierConversation(cliSessionID: prior.lowercased(), leftAt: time(leftAt[prior]))
        }
        return Session(
            cliSessionID: id.lowercased(), title: SessionTitleProjection.normalizedProviderTitle(text(value["title"])),
            workspaceURL: workspace, originWorkspaceURL: origin,
            worktreeName: origin == nil ? nil : (text(value["worktreeName"]) ?? workspace.lastPathComponent),
            branch: origin == nil ? nil : text(value["branch"]),
            model: text(value["model"]), effort: text(value["effort"]), permissionMode: text(value["permissionMode"]),
            isArchived: (value["isArchived"] as? Bool) == true, lastActivityAt: time(value["lastActivityAt"]),
            desktopSessionID: text(value["sessionId"]),
            startedFromDesktopSessionID: (value["lineageDetached"] as? Bool) == true ? nil
                : text((value["spawnedFrom"] as? [String: Any])?["sessionId"]) ?? text(value["forkedFromSessionId"]),
            additionalDirectories: additionalDirectories(value["additionalDirectories"], besides: workspace),
            earlierConversations: earlier, pullRequests: pullRequests(value["prs"]))
    }

    private static func pullRequests(_ value: Any?) -> [TaskPullRequestLink] {
        TaskPullRequestLink.distinct(((value as? [Any]) ?? []).suffix(64).reversed().compactMap { item in
            (item as? [String: Any]).flatMap {
                TaskPullRequestLink(number: $0["prNumber"], url: $0["url"], repository: $0["repo"])
            }
        })
    }

    private static func time(_ value: Any?) -> Date? {
        guard let number = value as? NSNumber, !number.isJSONBoolean, number.doubleValue > 0 else { return nil }
        return Date(timeIntervalSince1970: number.doubleValue / 1_000)
    }

    private static func additionalDirectories(_ value: Any?, besides workspace: URL) -> [URL] {
        var seen: Set<String> = [ProjectSidebarPresentation.folderKey(for: workspace)]
        return ((value as? [Any]) ?? []).prefix(64).compactMap { item -> URL? in
            guard let path = text(item), PathRules.current.isAbsolute(path) else { return nil }
            let folder = URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
            return seen.insert(ProjectSidebarPresentation.folderKey(for: folder)).inserted ? folder : nil
        }
    }

    static func parentSessionIDs(of sessions: [Session]) -> [String: String] {
        let cliByDesktop = Dictionary(
            sessions.compactMap { session in session.desktopSessionID.map { ($0, session.cliSessionID) } },
            uniquingKeysWith: { first, _ in first })
        var parents: [String: String] = [:]
        for session in sessions {
            guard let parent = session.startedFromDesktopSessionID.flatMap({ cliByDesktop[$0] }),
                  parent != session.cliSessionID else { continue }
            parents[session.cliSessionID] = parent
        }
        return parents
    }

    static func sessions(in root: URL) -> [Session] {
        sessionFiles(in: root).compactMap { file in (try? Data(contentsOf: file)).flatMap(session(from:)) }
    }

    static func sessionFiles(in root: URL) -> [URL] {
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        func entries(_ folder: URL) -> [URL] {
            (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                              options: [.skipsHiddenFiles])) ?? []
        }
        func isFolder(_ url: URL) -> Bool {
            guard let values = try? url.resourceValues(forKeys: keys) else { return false }
            return values.isDirectory == true && values.isSymbolicLink != true
        }
        var files: [URL] = []
        for organization in entries(root) where isFolder(organization) {
            for account in entries(organization) where isFolder(account) {
                for file in entries(account) where file.lastPathComponent.hasPrefix("local_")
                    && file.pathExtension == "json" {
                    guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                          values.isSymbolicLink != true, (values.fileSize ?? 0) <= maximumFileBytes else { continue }
                    files.append(file)
                    if files.count >= maximumFiles { return files }
                }
            }
        }
        return files
    }

    static func session(desktopSessionID: String, in root: URL) -> Session? {
        guard desktopSessionID.wholeMatch(of: /local_[A-Za-z0-9-]{1,64}/) != nil else { return nil }
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        func folders(_ url: URL) -> [URL] {
            ((try? manager.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys),
                                               options: [.skipsHiddenFiles])) ?? []).filter { folder in
                guard let values = try? folder.resourceValues(forKeys: keys) else { return false }
                return values.isDirectory == true && values.isSymbolicLink != true
            }
        }
        for organization in folders(root) {
            for account in folders(organization) {
                let file = account.appending(path: desktopSessionID + ".json")
                guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                      values.isSymbolicLink != true, (values.fileSize ?? 0) <= maximumFileBytes,
                      let session = (try? Data(contentsOf: file)).flatMap(session(from:)) else { continue }
                return session
            }
        }
        return nil
    }

    static func conversations(root: URL, configDirectory: URL) -> [ImportableConversation] {
        let running = ClaudeConversationCatalog.runningSessionIDs(configDirectory: configDirectory)
        var seen = Set<String>()
        let all = sessions(in: root)
        let parents = parentSessionIDs(of: all)
        return all
            .filter { !$0.isArchived }
            .sorted { ($0.lastActivityAt ?? .distantPast) > ($1.lastActivityAt ?? .distantPast) }
            .compactMap { session -> ImportableConversation? in
                guard seen.insert(session.cliSessionID).inserted else { return nil }
                return conversation(for: session, parents: parents, running: running, configDirectory: configDirectory)
            }
    }

    static func followedConversations(root: URL, configDirectory: URL) -> [SessionListFollow.Entry] {
        let running = ClaudeConversationCatalog.runningSessionIDs(configDirectory: configDirectory)
        var seen = Set<String>()
        let all = sessions(in: root)
        let parents = parentSessionIDs(of: all)
        let current = Set(all.map(\.cliSessionID))
        var earlier: [Session] = []
        let followed = all
            .sorted { lhs, rhs in
                if lhs.isArchived != rhs.isArchived { return !lhs.isArchived }
                return (lhs.lastActivityAt ?? .distantPast) > (rhs.lastActivityAt ?? .distantPast)
            }
            .compactMap { session -> SessionListFollow.Entry? in
                guard seen.insert(session.cliSessionID).inserted,
                      let conversation = conversation(for: session, parents: parents, running: running,
                                                      configDirectory: configDirectory) else { return nil }
                earlier += session.earlierConversations.filter { !current.contains($0.cliSessionID) }.map {
                    var left = session
                    left.cliSessionID = $0.cliSessionID
                    left.lastActivityAt = $0.leftAt ?? session.lastActivityAt
                    return left
                }
                return SessionListFollow.Entry(conversation: conversation, isArchived: session.isArchived,
                                               sourceTitle: session.title)
            }
        return followed + earlier.compactMap { session in
            guard seen.insert(session.cliSessionID).inserted,
                  let conversation = conversation(for: session, parents: parents, running: running,
                                                  configDirectory: configDirectory) else { return nil }
            return SessionListFollow.Entry(conversation: conversation, isArchived: true, sourceTitle: nil)
        }
    }

    private static func conversation(
        for session: Session, parents: [String: String], running: Set<String>, configDirectory: URL
    ) -> ImportableConversation? {
        guard let transcript = ClaudeConversationCatalog.transcriptURL(
                  sessionID: session.cliSessionID, workspace: session.workspaceURL, configDirectory: configDirectory),
              let title = session.title ?? ClaudeConversationCatalog.title(of: transcript) else { return nil }
        let modified = (try? transcript.fileValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
        var conversation = ImportableConversation(
            harness: .claudeCode, providerSessionID: session.cliSessionID, title: title,
            workspaceURL: session.workspaceURL,
            updatedAt: session.lastActivityAt ?? modified ?? .distantPast,
            isOpenElsewhere: running.contains(session.cliSessionID))
        conversation.providerOptions = providerOptions(for: session)
        conversation.parentProviderSessionID = parents[session.cliSessionID]
        conversation.additionalDirectories = session.additionalDirectories
        if let origin = session.originWorkspaceURL {
            conversation.workspaceOrigin = WorkspaceGitOrigin(
                originWorkspacePath: ProjectSidebarPresentation.normalizedPath(for: origin),
                worktreeName: session.worktreeName, branch: session.branch)
        }
        return conversation
    }

    static func providerOptions(for session: Session) -> [String: String] {
        var options: [String: String] = [:]
        if let model = session.model { options[ClaudeLaunchOption.model] = model }
        if let effort = session.effort { options[ClaudeLaunchOption.effort] = effort }
        if let mode = session.permissionMode {
            options[ClaudeLaunchOption.permissionMode] = mode == "default" ? ClaudePermissionMode.manual : mode
        }
        return options
    }

    private static func text(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              text.count <= 4_096 else { return nil }
        return text
    }
}
