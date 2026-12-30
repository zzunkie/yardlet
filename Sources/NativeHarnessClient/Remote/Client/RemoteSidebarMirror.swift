import Foundation
import YardletRemote

struct RemoteSidebarMirror: Equatable {
    var groups: [WorkspaceGroup] = []
    var chats: [SessionRecord] = []
    var details: [UUID: TaskAttentionDetail] = [:]
    var answerLines: [UUID: String] = [:]
    var latestTurns: [UUID: TaskLatestTurn] = [:]
    var pullRequests: [UUID: TaskPullRequest] = [:]
    var projects: [Project] = []
    var projectIDs: [URL: String] = [:]

    var sessions: [SessionRecord] { groups.flatMap(\.sessions) + chats }

    func place(of session: SessionRecord) -> String {
        groups.first { $0.workspaceURL == session.workspaceURL }?.displayName ?? L10n.string("Chats")
    }

    private static let rootName = "yardlet-remote"
    private static var root: URL { URL(filePath: "/" + rootName, directoryHint: .isDirectory) }

    static func isStandIn(_ folder: URL) -> Bool { folder.pathComponents.prefix(3).contains(rootName) }

    static func needsAttention(_ task: RemoteTask) -> Bool {
        let id = sessionID(for: task.id)
        let folder = root
        return TaskAttentionProjection.needsAttention(
            session(task, id: id, folder: folder, project: nil),
            detail: detail(task)
        )
    }

    static func sessionID(for key: String) -> UUID {
        if let uuid = UUID(uuidString: key) { return uuid }
        var bytes = [UInt8](repeating: 0, count: 16)
        var h1: UInt64 = 0xcbf2_9ce4_8422_2325
        var h2: UInt64 = 0x8422_2325_cbf2_9ce4
        for byte in key.utf8 {
            h1 = (h1 ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
            h2 = (h2 &* 0x0000_0100_0000_01b3) ^ UInt64(byte)
        }
        withUnsafeBytes(of: h1.bigEndian) { bytes.replaceSubrange(0..<8, with: $0) }
        withUnsafeBytes(of: h2.bigEndian) { bytes.replaceSubrange(8..<16, with: $0) }
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    init() {}

    init(hostID: String, projects remoteProjects: [RemoteProject], tasks: [RemoteTask]) {
        let root = Self.root.appending(path: hostID, directoryHint: .isDirectory)
        var folders: [String: URL] = [:]
        var projectsByID: [String: Project] = [:]
        for (index, remote) in remoteProjects.enumerated() where remote.kind != .chats {
            let folder = root.appending(path: "\(index)", directoryHint: .isDirectory)
                .appending(path: remote.name.isEmpty ? remote.id : remote.name, directoryHint: .isDirectory)
            folders[remote.id] = folder
            projectIDs[folder.standardizedFileURL] = remote.id
            if remote.kind == .project, let id = UUID(uuidString: remote.id) {
                let project = Project(id: id, name: remote.name, primaryRoot: folder, isPinned: remote.pinned == true)
                projectsByID[remote.id] = project
                projects.append(project)
            }
        }
        let chatsFolder = root.appending(path: "chats", directoryHint: .isDirectory)
        var sessionsByProject: [String: [SessionRecord]] = [:]
        for task in tasks {
            let id = Self.sessionID(for: task.id)
            let projectID = task.projectId.flatMap { folders[$0] == nil ? nil : $0 } ?? RemoteTaskProjection.chatsProjectID
            let session = Self.session(task, id: id, folder: folders[projectID] ?? chatsFolder, project: projectsByID[projectID])
            sessionsByProject[projectID, default: []].append(session)
            answerLines[id] = task.answerLine
            latestTurns[id] = task.latestTurnStartedAt.map { TaskLatestTurn(startedAt: Date(timeIntervalSince1970: TimeInterval($0) / 1000)) }
            if let detail = Self.detail(task) { details[id] = detail }
            if let pullRequest = Self.pullRequest(task.pullRequest) { pullRequests[id] = pullRequest }
        }
        for remote in remoteProjects where remote.kind != .chats {
            guard let folder = folders[remote.id] else { continue }
            groups.append(WorkspaceGroup(workspaceURL: folder, sessions: sessionsByProject[remote.id] ?? [],
                                         project: projectsByID[remote.id]))
        }
        chats = sessionsByProject[RemoteTaskProjection.chatsProjectID] ?? []
    }

    static func pullRequest(_ remote: RemoteTaskPullRequest?) -> TaskPullRequest? {
        guard let remote, remote.number > 0, let url = URL(string: remote.url),
              url.scheme == "https" || url.scheme == "http", url.host() != nil else { return nil }
        return TaskPullRequest(number: remote.number, url: url, repository: remote.repository,
            state: remote.state.flatMap(TaskPullRequest.State.init(rawValue:)),
            checks: remote.checks.flatMap(TaskPullRequest.Checks.init(rawValue:)),
            review: remote.review.flatMap(TaskPullRequest.Review.init(rawValue:)))
    }

    static func session(_ task: RemoteTask, id: UUID, folder: URL, project: Project?) -> SessionRecord {
        let status: SessionStatus = switch task.indicator {
        case .needsInput? where isHandoff(task): task.running ? .running : .ready
        case .awaitingApproval?, .needsInput?: .waitingForApproval
        case .failed?: .failed
        case .running?: .running
        case .usageLimit?, .unread?, nil:
            if task.attention == .waiting, !isHandoff(task) {
                .waitingForApproval
            } else {
                task.running ? .running : (task.completed == true ? .completed : .ready)
            }
        }
        let updatedAt = Date(timeIntervalSince1970: TimeInterval(task.lastActivityAt) / 1000)
        return SessionRecord(id: id, harness: HarnessKind(rawValue: task.harness), workspaceURL: folder,
                             runtimeExecutableURL: folder, title: task.title, previousTitles: task.previousTitles ?? [],
                             status: status, createdAt: updatedAt,
                             updatedAt: updatedAt, hasUnreadUpdate: task.unread || task.attention == .unread,
                             isParentRead: task.unread && task.attention == .idle,
                             completionState: completion(task), isPinned: task.pinned,
                             projectID: project?.id, parentTaskID: task.parentTaskId.flatMap(UUID.init(uuidString:)))
    }

    private static func completion(_ task: RemoteTask) -> SessionCompletionState {
        if task.indicator == .failed { return .failed }
        return (task.completed == true || task.unread || task.attention == .unread) && !task.running ? .completed : .none
    }

    static func detail(_ task: RemoteTask) -> TaskAttentionDetail? {
        var detail = TaskAttentionDetail()
        if isHandoff(task) { detail.browserWait = BrowserPersonWait(kind: .handoff, id: task.id) }
        switch task.indicator {
        case .awaitingApproval?: detail.pendingRequest = .approval
        case .needsInput? where !isHandoff(task): detail.pendingRequest = .input
        case .usageLimit?: detail.usageLimit = HarnessRateLimit(status: .rejected)
        default:
            if task.attention == .waiting, !isHandoff(task) {
                if task.pendingRequest == .input {
                    detail.pendingRequest = .input
                } else if task.pendingRequest == .approval {
                    detail.pendingRequest = .approval
                }
            }
        }
        return detail == .none ? nil : detail
    }

    private static func isHandoff(_ task: RemoteTask) -> Bool {
        task.attention == .waiting && task.pendingKind == "browserHandoff"
    }
}
