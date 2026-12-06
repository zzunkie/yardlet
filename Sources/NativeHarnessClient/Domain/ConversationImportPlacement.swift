import Foundation

enum ConversationImportPlacement: Equatable, Sendable {
    case chat
    case project(root: URL)

    static func of(
        _ conversation: ImportableConversation,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        projectRoots: [URL] = [],
        enclosingRoots: [URL] = [],
        hiddenProjectRoots: [URL] = []
    ) -> ConversationImportPlacement {
        let folder = folder(of: conversation)
        for candidate in [folder, conversation.workspaceURL] {
            if let root = projectRoots.first(where: { Project.isSamePath($0, candidate) }) {
                return .project(root: root)
            }
        }
        for candidate in [folder, conversation.workspaceURL] {
            if hiddenProjectRoots.contains(where: { Project.isSamePath($0, candidate) }) {
                return .chat
            }
        }
        if ChatWorkspaces.isChat(conversation.workspaceURL, home: home)
            || ChatWorkspaces.isChat(folder, home: home) {
            return .chat
        }
        return .project(root: nearestEnclosing(folder, in: projectRoots + enclosingRoots, home: home) ?? folder)
    }

    static func folder(of conversation: ImportableConversation) -> URL {
        conversation.workspaceOrigin?.originWorkspaceURL ?? conversation.workspaceURL
    }

    static func nearestEnclosing(_ folder: URL, in roots: [URL], home: URL) -> URL? {
        func path(_ url: URL) -> String { PathRules.current.path(of: url.standardizedFileURL) }
        let target = path(folder)
        let homePath = path(home)
        return roots
            .filter { root in
                let base = path(root)
                return PathRules.current.isStrictlyInside(target, folder: base) && !PathRules.current.isInside(homePath, folder: base)
            }
            .max { path($0).count < path($1).count }
    }
}

struct ConversationImportDestination: Hashable, Sendable {
    let id: String
    let name: String

    static var chats: ConversationImportDestination {
        ConversationImportDestination(id: "chats", name: L10n.string("Chats"))
    }

    var isChats: Bool { id == "chats" }
}

struct OtherAppConversations: Equatable, Sendable {
    var claude: [ImportableConversation] = []
    var codex: [ImportableConversation] = []
    var codexError: String?
    var antigravity: [ImportableConversation] = []
    var antigravityError: String?

    var all: [ImportableConversation] { claude + codex + antigravity }

    func resolvingWorktreeOrigins(reader: GitMetadataReader = .live) -> OtherAppConversations {
        func resolved(_ conversation: ImportableConversation) -> ImportableConversation {
            guard conversation.workspaceOrigin == nil else { return conversation }
            let origin = GitWorktreeOriginResolver.resolve(workspaceURL: conversation.workspaceURL, reader: reader)
            guard origin.isWorktree else { return conversation }
            var copy = conversation
            copy.workspaceOrigin = origin
            return copy
        }
        var copy = self
        copy.claude = claude.map(resolved)
        copy.codex = codex.map(resolved)
        copy.antigravity = antigravity.map(resolved)
        return copy
    }
}

struct ConversationHeldElsewhere: LocalizedError, Equatable {
    var errorDescription: String? {
        L10n.string("This conversation is still open in the Claude app. It continues here once you close it there.")
    }
}

struct DetachedConversationStamp: Equatable, Sendable {
    let size: Int
    let modified: Date

    init?(file: URL) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false)),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.intValue,
              let modified = attributes[.modificationDate] as? Date else { return nil }
        self.size = size
        self.modified = modified
    }
}
