import Foundation

struct TaskFolderMissing: LocalizedError, Equatable, Sendable {
    let path: String
    var worktreeBranch: String? = nil

    var canRecreateEmptyFolder = false
    var availableOrigin: URL?
    var movedTo: URL?

    init(path: String, worktreeBranch: String?) {
        self.path = path; self.worktreeBranch = worktreeBranch
    }

    init?(workspaceURL: URL) {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: workspaceURL.nativePath, isDirectory: &isDirectory),
           isDirectory.boolValue { return nil }
        path = ProjectSidebarPresentation.displayPath(for: workspaceURL)
    }

    var errorDescription: String? {
        L10n.format("This task's folder no longer exists: %@", path)
    }
}

enum TaskFolderRecovery: Equatable, Sendable {
    case worktree(String)
    case emptyFolder
    case unavailable
}

enum TaskSendRefusal: Equatable, Sendable {
    case heldElsewhere
    case folderMissing(TaskFolderMissing)
    case switchUnsettled(HarnessSwitchError)

    var message: String {
        switch self {
        case .heldElsewhere: ConversationHeldElsewhere().localizedDescription
        case let .folderMissing(missing): missing.localizedDescription
        case let .switchUnsettled(error): error.localizedDescription
        }
    }
}
