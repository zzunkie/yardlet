import Foundation

/// Where a conversation imported from another app goes in Yardlet. The one decision every import
/// path asks, kept here so the sidebar's Chats can take it over in one place.
enum ConversationImportPlacement: Equatable, Sendable {
    /// A chat's folder (`ChatWorkspaces`) or a hidden project's folder: the task belongs to no
    /// shown project and lands in Chats.
    case chat
    /// The project of this root: an existing shown project's root, the nearest of `projectRoots`
    /// that holds the folder inside it, or the folder itself (a worktree's original repository,
    /// else its own folder) to register as a project on import. The task's cwd stays the
    /// conversation's folder either way.
    case project(root: URL)

    /// - Parameters:
    ///   - projectRoots: roots of shown projects the person already registered. An exact match here
    ///     always wins, even for a chat folder the person explicitly added as a project.
    ///   - enclosingRoots: additional real non-hidden folders being imported in the same batch, so a
    ///     conversation in a subfolder joins its enclosing folder instead of creating a second project.
    ///   - hiddenProjectRoots: roots of projects the person hid; a conversation in one (when no
    ///     shown project owns its folder) stays in Chats so the project stays hidden.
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
        // A hidden project stays hidden: a conversation in its folder, or whose own worktree root
        // is hidden while its repository is not a shown project, stays in Chats.
        for candidate in [folder, conversation.workspaceURL] {
            if hiddenProjectRoots.contains(where: { Project.isSamePath($0, candidate) }) {
                return .chat
            }
        }
        // A chat's folder that is no shown project of its own stays a chat, wherever it is.
        if ChatWorkspaces.isChat(conversation.workspaceURL, home: home)
            || ChatWorkspaces.isChat(folder, home: home) {
            return .chat
        }
        return .project(root: nearestEnclosing(folder, in: projectRoots + enclosingRoots, home: home) ?? folder)
    }

    /// The folder a conversation stands for: its worktree's repository, else its own.
    static func folder(of conversation: ImportableConversation) -> URL {
        conversation.workspaceOrigin?.originWorkspaceURL ?? conversation.workspaceURL
    }

    /// The nearest of `roots` that holds `folder` strictly inside it. The home folder and the
    /// folders above it never count, so a project there does not take in everything.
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

/// The group an import list shows a conversation under: Chats, or a project by its name.
struct ConversationImportDestination: Hashable, Sendable {
    /// The project's ID, the folder that will become a project, or `chats`.
    let id: String
    let name: String

    static var chats: ConversationImportDestination {
        ConversationImportDestination(id: "chats", name: L10n.string("Chats"))
    }

    var isChats: Bool { id == "chats" }
}

/// The conversations open in the Claude and Codex apps and Antigravity CLI, and why a source
/// could not be read.
struct OtherAppConversations: Equatable, Sendable {
    var claude: [ImportableConversation] = []
    var codex: [ImportableConversation] = []
    var codexError: String?
    var antigravity: [ImportableConversation] = []
    var antigravityError: String?

    var all: [ImportableConversation] { claude + codex + antigravity }

    /// The list with each conversation that names no origin given its folder's, when the folder is
    /// a linked Git worktree. Only Git's files are read; nothing starts.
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

/// A Claude conversation another app's process still holds. Yardlet follows it read-only and
/// does not continue it as well; it continues here once that app lets it go.
struct ConversationHeldElsewhere: LocalizedError, Equatable {
    var errorDescription: String? {
        L10n.string("This conversation is still open in the Claude app. It continues here once you close it there.")
    }
}

/// What following a detached task compares to notice another app's writes: the provider file's
/// size and modification time.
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
