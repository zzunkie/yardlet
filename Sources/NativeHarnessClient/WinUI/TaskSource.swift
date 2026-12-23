import Foundation
import YardletRemote

@MainActor
enum TaskSource {
    case local(AppModel)
    case remote(RemoteHostModel)

    struct Lists {
        var groups: [WorkspaceGroup]
        var chats: [SessionRecord]
        var details: [UUID: TaskAttentionDetail]
        var shellBusy: Set<UUID>
        var archivedParents: [UUID: UUID]
        var projectNames: [URL: String]
        var splits: [SplitGroup] = []
        var isRestoring: Bool
    }

    func lists() -> Lists {
        switch self {
        case let .local(model):
            let listed = model.store.listedSessions
            let groups = model.projects.visibleGroups(sessions: listed)
            return Lists(groups: groups, chats: model.projects.chats(sessions: listed),
                         details: model.taskAttentionDetails, shellBusy: model.shellBusySessionIDs,
                         archivedParents: model.store.archivedParentIDs,
                         projectNames: model.projects.projectNames(for: groups), splits: model.splits.splits,
                         isRestoring: model.isRestoringIndex)
        case let .remote(model):
            let mirror = model.sidebar
            return Lists(groups: mirror.groups, chats: mirror.chats, details: mirror.details, shellBusy: [],
                         archivedParents: [:],
                         projectNames: Dictionary(mirror.groups.map { ($0.workspaceURL, $0.displayName) },
                                                  uniquingKeysWith: { first, _ in first }),
                         isRestoring: !model.hasSnapshot)
        }
    }

    func session(_ id: UUID) -> SessionRecord? {
        switch self {
        case let .local(model): model.store.sessions.first { $0.id == id }
        case let .remote(model): model.sidebar.sessions.first { $0.id == id }
        }
    }

    var capabilities: DesktopHostCapabilities {
        switch self {
        case .local: .local
        case let .remote(model): .remote(model)
        }
    }

    var usageResetContext: UsageResetContext? {
        if case let .local(model) = self { model.usageResetContext } else { nil }
    }

    var managesProjects: Bool { capabilities.canManageLocalProjects }

    var managesTasks: Bool { capabilities.canManageTasks }

    var startsTasks: Bool { capabilities.canStartTasks }

    func isAttached(_ session: SessionRecord) -> Bool {
        guard session.harness == .codex else { return false }
        switch self {
        case let .local(model): return model.isAttached(session.id)
        case let .remote(model): return model.tasks.first { $0.id == session.id.uuidString }?.attached == true
        }
    }

    func projectMoves(of session: SessionRecord) -> TaskProjectMove.Options {
        switch self {
        case let .local(model):
            model.projectMoveOptions(
                for: session,
                visibleProjects: model.projects.visibleGroups(sessions: model.store.sessions).compactMap(\.project))
        case let .remote(model): model.projectMoveOptions(session)
        }
    }

    func resumeTitle(of session: SessionRecord) -> String? {
        guard managesTasks, session.status != .running, session.status != .waitingForApproval else { return nil }
        let (isAttached, hasConversation) = switch self {
        case let .local(model): (model.isAttached(session.id), session.providerSessionID != nil)
        case let .remote(model):
            model.tasks.first { $0.id == session.id.uuidString }
                .map { ($0.attached == true, $0.hasProviderSession == true) } ?? (true, false)
        }
        return isAttached ? nil : L10n.string(hasConversation ? "Resume" : "Retry")
    }

    func originalConversation(of session: SessionRecord) -> (isKept: Bool, canOpen: Bool) {
        switch self {
        case let .local(model):
            (model.offersOriginalConversation(of: session), model.canOpenOriginalConversation(in: session))
        case let .remote(model):
            model.tasks.first { $0.id == session.id.uuidString }
                .map { ($0.originalConversation == true, $0.canOpenOriginalConversation == true) } ?? (false, false)
        }
    }

    func pullRequest(of session: SessionRecord) -> TaskPullRequest? {
        switch self {
        case let .local(model): model.pullRequests.pullRequest(for: session.id)
        case let .remote(model):
            RemoteSidebarMirror.pullRequest(model.tasks.first { $0.id == session.id.uuidString }?.pullRequest)
        }
    }

    func accountName(of session: SessionRecord) -> String? {
        switch self {
        case .local: session.connection?.name
        case let .remote(model): model.tasks.first { $0.id == session.id.uuidString }?.accountName
        }
    }
}
