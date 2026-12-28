import Foundation

enum NewTaskHomeAction: Equatable, Sendable {
    case openTask(UUID)
    case reply(UUID)
    case draft(String)
    case useNewWorktree
    case chooseProject(UUID)
    case chooseChat
    case openSchedule(UUID)
    case openEvent(CalendarEvent)
}

struct NewTaskFolderGitState: Equatable, Sendable {
    var isRepository = false
    var branch: String?
    var isDefaultBranch = false
    var uncommittedFiles: Int?

    static let none = NewTaskFolderGitState()

    static func read(_ folder: URL, git: GitDiffService = GitDiffService(processTimeout: .seconds(5))) async
        -> NewTaskFolderGitState {
        let files = await Task.detached(priority: .utility) { () -> NewTaskFolderGitState in
            guard GitWorktreeOriginResolver.isInRepository(folder) else { return .none }
            let branch = GitWorktreeOriginResolver.currentBranch(folder)
            let isDefault = branch.map { GitWorktreeOriginResolver.defaultBranches(folder).contains($0) } ?? false
            return NewTaskFolderGitState(isRepository: true, branch: branch, isDefaultBranch: isDefault)
        }.value
        guard files.branch != nil, !files.isDefaultBranch else { return files }
        var state = files
        state.uncommittedFiles = try? await git.uncommittedFileCount(workspaceURL: folder)
        return state
    }
}

extension GitLeftWork {
    static let readingLifetime: Duration = .seconds(10 * 60)

    static func read(_ folder: URL) async -> GitLeftWork? {
        await GitLeftWorkReadings.shared.reading(of: folder)
    }
}

private actor GitLeftWorkReadings {
    static let shared = GitLeftWorkReadings()
    private var readings: [String: (work: GitLeftWork?, at: ContinuousClock.Instant)] = [:]
    private let git = GitDiffService(processTimeout: .seconds(10))

    func reading(of folder: URL) async -> GitLeftWork? {
        let key = ProjectSidebarPresentation.folderKey(for: folder)
        if let kept = readings[key], ContinuousClock.now - kept.at < GitLeftWork.readingLifetime { return kept.work }
        let work = try? await Task.detached(priority: .utility) { [git] in try await git.leftWork(workspaceURL: folder) }.value
        readings[key] = (work, .now)
        return work
    }
}

struct NewTaskIdleProject: Equatable, Identifiable, Sendable {
    let project: Project
    let latestTask: SessionRecord
    let lastActive: Date
    var git = GitLeftWork()
    var pullRequests: [NewTaskPullRequestRow] = []
    var stoppedSchedules = 0
    var suggestions = 0

    var id: UUID { project.id }

    var hasWorkLeft: Bool { !git.isEmpty || !pullRequests.isEmpty || stoppedSchedules > 0 || suggestions > 0 }

    var workLeft: [String] {
        var words: [String] = []
        func count(_ value: Int, _ one: @autoclosure () -> String, _ many: (Int) -> String) {
            guard value > 0 else { return }
            words.append(value == 1 ? one() : many(value))
        }
        count(pullRequests.count, L10n.string("1 open pull request")) { L10n.format("%lld open pull requests", $0) }
        count(git.uncommittedFiles, L10n.string("1 uncommitted file")) { L10n.format("%lld uncommitted files", $0) }
        count(git.unpushedCommits, L10n.string("1 unpushed commit")) { L10n.format("%lld unpushed commits", $0) }
        count(git.openWorktrees, L10n.string("1 worktree with work left")) {
            L10n.format("%lld worktrees with work left", $0)
        }
        count(stoppedSchedules, L10n.string("1 stopped schedule")) { L10n.format("%lld stopped schedules", $0) }
        count(suggestions, L10n.string("1 suggestion not started")) { L10n.format("%lld suggestions not started", $0) }
        return words
    }
}

enum NewTaskFolderRow: Equatable, Identifiable, Sendable {
    case waiting(SessionRecord, TaskPendingRequest)
    case runningHere(SessionRecord)
    case failingChecks(SessionRecord, branch: String)
    case continueBranch(branch: String, uncommittedFiles: Int)
    case resume(SessionRecord)

    var id: String {
        switch self {
        case let .waiting(task, _): "waiting:\(task.id)"
        case let .runningHere(task): "running:\(task.id)"
        case let .failingChecks(task, _): "checks:\(task.id)"
        case let .continueBranch(branch, _): "branch:\(branch)"
        case let .resume(task): "resume:\(task.id)"
        }
    }

    var action: NewTaskHomeAction {
        switch self {
        case let .waiting(task, _), let .resume(task): .openTask(task.id)
        case .runningHere: .useNewWorktree
        case let .failingChecks(_, branch):
            .draft(L10n.format("Fix the failing CI checks on %@: find out why they fail and fix them.", branch))
        case let .continueBranch(branch, _):
            .draft(L10n.format("Continue the work in progress on %@: look at the uncommitted changes, tell me what state they’re in, and finish what’s started.", branch))
        }
    }

    var title: String {
        switch self {
        case let .waiting(task, _): L10n.format("%@ is waiting on you", task.title)
        case .runningHere: L10n.string("Another session is running here")
        case let .failingChecks(_, branch): L10n.format("Fix the failing checks on %@", branch)
        case let .continueBranch(branch, _): L10n.format("Continue on %@", branch)
        case let .resume(task): L10n.format("Resume “%@”", task.title)
        }
    }

    var detail: String? {
        switch self {
        case .waiting(_, .input): L10n.string("asked a question")
        case .waiting(_, .approval): L10n.string("needs a permission")
        case .runningHere: L10n.string("turn on New worktree to keep their changes apart")
        case .failingChecks: L10n.string("CI failed")
        case let .continueBranch(_, count):
            count == 1 ? L10n.string("1 uncommitted file") : L10n.format("%lld uncommitted files", count)
        case .resume: nil
        }
    }

    var isOfferedOnHome: Bool {
        switch self {
        case .waiting, .resume: false
        case .runningHere, .failingChecks, .continueBranch: true
        }
    }

    var task: SessionRecord? {
        switch self {
        case let .waiting(task, _), let .runningHere(task), let .failingChecks(task, _), let .resume(task): task
        case .continueBranch: nil
        }
    }

    var systemImage: String {
        switch self {
        case .waiting: "hand.raised"
        case .runningHere: "arrow.triangle.branch"
        case .failingChecks: "xmark.octagon"
        case .continueBranch: "pencil.line"
        case .resume: "arrow.uturn.forward"
        }
    }
}

struct NewTaskAttentionRow: Equatable, Identifiable, Sendable {
    let session: SessionRecord
    let status: SidebarTaskStatus
    var answerLine: String? = nil
    var id: UUID { session.id }

    var waitsOnPerson: Bool { status != .unread }
    var canMarkRead: Bool {
        guard session.hasUnreadUpdate else { return false }
        switch status {
        case .awaitingApproval, .needsInput, .waitingInBrowser: return false
        default: return true
        }
    }
}

struct NewTaskPullRequestRow: Equatable, Identifiable, Sendable {
    let session: SessionRecord
    let pullRequest: TaskPullRequest
    var id: String { pullRequest.url.absoluteString }

    var pill: (title: String, tone: TaskPullRequestBadge.Tone) {
        if pullRequest.review == .changesRequested { return (TaskPullRequestBadge.label(.changesRequested), .failure) }
        switch pullRequest.checks {
        case .failing: return (TaskPullRequestBadge.label(.failing), .failure)
        case .pending: return (TaskPullRequestBadge.label(.pending), .pending)
        case .passing, nil: break
        }
        if pullRequest.review == .awaitingReview { return (TaskPullRequestBadge.label(.awaitingReview), .neutral) }
        if pullRequest.review == .approved { return (TaskPullRequestBadge.label(.approved), .success) }
        if pullRequest.checks == .passing { return (TaskPullRequestBadge.label(.passing), .success) }
        return (TaskPullRequestBadge.label(.open), .success)
    }
}

enum NewTaskHomeListsProjection {
    static let pullRequestCandidateLimit = 12
    static let folderPullRequestCandidateLimit = 3

    static func rowLimit(windowHeight: CGFloat) -> Int {
        3 + [800, 900, 1000, 1100].filter { windowHeight > CGFloat($0) }.count
    }

    static func folderRows(
        folder: URL?, startsChat: Bool, isInRepository: Bool, startsInNewWorktree: Bool,
        git: NewTaskFolderGitState, sessions: [SessionRecord],
        details: [UUID: TaskAttentionDetail] = [:], shellBusy: Set<UUID> = [],
        pullRequest: (UUID) -> TaskPullRequest? = { _ in nil }
    ) -> [NewTaskFolderRow] {
        guard let folder, !startsChat else { return [] }
        let key = ProjectSidebarPresentation.folderKey(for: folder)
        let here = sessions
            .filter { ProjectSidebarPresentation.folderKey(for: $0.workspaceURL) == key }
            .sorted { $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id.uuidString < $1.id.uuidString }
        var rows: [NewTaskFolderRow] = []

        let waiting = TaskAttentionProjection.attentionList(in: here, details: details, shellBusy: shellBusy)
            .lazy.compactMap { task in
                TaskAttentionProjection.waitingRequest(of: task, detail: details[task.id]).map { (task, $0) }
            }.first
        if let (task, request) = waiting { rows.append(.waiting(task, request)) }

        if let running = NewTaskFolderConflict.runningTask(
            in: folder, isInRepository: isInRepository, startsInNewWorktree: startsInNewWorktree,
            startsChat: startsChat, sessions: here) {
            rows.append(.runningHere(running))
        }

        if let branch = git.branch {
            let failing = here.first { task in
                guard let pr = pullRequest(task.id), pr.state == .open || pr.state == .draft,
                      pr.checks == .failing else { return false }
                switch pr.source {
                case let .branch(name): return name == branch
                case .transcriptLink: return !git.isDefaultBranch
                }
            }
            if let failing { rows.append(.failingChecks(failing, branch: branch)) }
        }

        if let branch = git.branch, !git.isDefaultBranch, let count = git.uncommittedFiles, count > 0 {
            rows.append(.continueBranch(branch: branch, uncommittedFiles: count))
        }

        let opened = Set(rows.compactMap { row -> UUID? in
            if case let .openTask(id) = row.action { return id }
            return nil
        })
        if let recent = here.first(where: { !opened.contains($0.id) }) { rows.append(.resume(recent)) }
        return rows
    }

    static func attentionRows(
        sessions: [SessionRecord], details: [UUID: TaskAttentionDetail] = [:], shellBusy: Set<UUID> = [],
        answerLine: (UUID) -> String? = { _ in nil }
    ) -> [NewTaskAttentionRow] {
        TaskAttentionProjection.attentionList(in: sessions, details: details, shellBusy: shellBusy).compactMap { session in
            SidebarTaskIndicatorProjection.status(of: session, detail: details[session.id],
                                                  isShellBusy: shellBusy.contains(session.id))
                .map { status in
                    NewTaskAttentionRow(session: session, status: status,
                                        answerLine: status == .unread ? answerLine(session.id) : nil)
                }
        }
    }

    static func runningRows(
        sessions: [SessionRecord], details: [UUID: TaskAttentionDetail] = [:], shellBusy: Set<UUID> = [],
        agents: (UUID) -> Int = { _ in 0 }, latestTurn: (UUID) -> TaskLatestTurn? = { _ in nil }
    ) -> [NewTaskRunningRow] {
        let running = TaskAttentionProjection.activityList(in: sessions, details: details, shellBusy: shellBusy)
            .filter { TaskAttentionProjection.place(of: $0, details: details, shellBusy: shellBusy).state == .active }
        let runningIDs = Set(running.map(\.id))
        let parents = Dictionary(sessions.map { ($0.id, $0.parentTaskID) }, uniquingKeysWith: { first, _ in first })
        func listedAncestor(of id: UUID) -> UUID? {
            var listed: UUID?
            var seen: Set<UUID> = [id]
            var next = parents[id] ?? nil
            while let parent = next, seen.insert(parent).inserted {
                if runningIDs.contains(parent) { listed = parent }
                next = parents[parent] ?? nil
            }
            return listed
        }
        var nested: [UUID: Int] = [:]
        for task in running { if let ancestor = listedAncestor(of: task.id) { nested[ancestor, default: 0] += 1 } }
        return running.filter { listedAncestor(of: $0.id) == nil }.map { task in
            NewTaskRunningRow(session: task, subtasks: nested[task.id, default: 0] + agents(task.id),
                              since: latestTurn(task.id)?.startedAt ?? task.updatedAt)
        }
    }

    static let recentWindow: TimeInterval = 7 * 24 * 60 * 60

    static let idleAfter: TimeInterval = 3 * 24 * 60 * 60

    static func idleCandidates(
        groups: [WorkspaceGroup], details: [UUID: TaskAttentionDetail] = [:], shellBusy: Set<UUID> = [],
        now: Date = Date()
    ) -> [(project: Project, latest: SessionRecord)] {
        groups.compactMap { group -> (project: Project, latest: SessionRecord)? in
            guard let project = group.project,
                  let latest = group.sessions.max(by: { $0.updatedAt < $1.updatedAt }),
                  now.timeIntervalSince(latest.updatedAt) >= idleAfter,
                  project.setAsideThrough.map({ latest.updatedAt > $0 }) ?? true,
                  group.sessions.allSatisfy({
                      TaskAttentionProjection.place(of: $0, details: details, shellBusy: shellBusy).state == .idle
                  }) else { return nil }
            return (project, latest)
        }
        .sorted { $0.latest.updatedAt > $1.latest.updatedAt }
    }

    static func idleProjects(
        groups: [WorkspaceGroup], details: [UUID: TaskAttentionDetail] = [:], shellBusy: Set<UUID> = [],
        work: (UUID) -> GitLeftWork? = { _ in nil }, pullRequest: (UUID) -> TaskPullRequest? = { _ in nil },
        stoppedSchedules: [ScheduledTask] = [],
        isSuggestionOpen: (TaskAttentionSuggestion, UUID) -> Bool = { _, _ in true },
        latestTurn: (UUID) -> TaskLatestTurn? = { _ in nil },
        now: Date = Date()
    ) -> [NewTaskIdleProject] {
        let tasks = Dictionary(groups.compactMap { group in group.project.map { ($0.id, group.sessions) } },
                               uniquingKeysWith: { first, _ in first })
        return idleCandidates(groups: groups, details: details, shellBusy: shellBusy, now: now).compactMap { candidate in
            let sessions = tasks[candidate.project.id] ?? []
            var idle = NewTaskIdleProject(project: candidate.project, latestTask: candidate.latest,
                                          lastActive: candidate.latest.updatedAt)
            idle.git = work(candidate.project.id) ?? GitLeftWork()
            idle.pullRequests = pullRequestRows(sessions: sessions, pullRequest: pullRequest)
            idle.stoppedSchedules = stoppedSchedules.filter { belongs($0, to: candidate.project) }.count
            idle.suggestions = sessions.reduce(0) { count, task in
                count + (latestTurn(task.id)?.suggestions ?? []).filter { isSuggestionOpen($0, task.id) }.count
            }
            return idle.hasWorkLeft ? idle : nil
        }
    }

    static func belongs(_ schedule: ScheduledTask, to project: Project) -> Bool {
        if schedule.destination.projectID == project.id { return true }
        guard let folder = schedule.destination.workspaceURL else { return false }
        return project.contains(root: folder)
    }

    static func projectSummaries(
        groups: [WorkspaceGroup], chats: [SessionRecord] = [], details: [UUID: TaskAttentionDetail] = [:],
        shellBusy: Set<UUID> = [], pullRequest: (UUID) -> TaskPullRequest? = { _ in nil },
        schedules: [(schedule: ScheduledTask, nextRun: Date)] = [],
        isSuggestionOpen: (TaskAttentionSuggestion, UUID) -> Bool = { _, _ in true },
        agents: (UUID) -> Int = { _ in 0 }, answerLine: (UUID) -> String? = { _ in nil },
        latestTurn: (UUID) -> TaskLatestTurn? = { _ in nil },
        leaving: Set<UUID> = [], now: Date = Date(), calendar: Calendar = .current
    ) -> [NewTaskProjectSummary] {
        let everyTask = groups.flatMap(\.sessions) + chats
        let attention = Dictionary(attentionRows(sessions: everyTask, details: details, shellBusy: shellBusy,
                                                 answerLine: answerLine)
            .map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let running = Dictionary(runningRows(sessions: everyTask, details: details, shellBusy: shellBusy, agents: agents,
                                             latestTurn: latestTurn)
            .map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let taskIDs = Set(everyTask.map(\.id))

        func summary(_ place: NewTaskProjectSummary.Place, name: String, tasks: [SessionRecord],
                     runs: [(schedule: ScheduledTask, nextRun: Date)]) -> NewTaskProjectSummary? {
            let places = Dictionary(tasks.map {
                ($0.id, TaskAttentionProjection.place(of: $0, details: details, shellBusy: shellBusy))
            }, uniquingKeysWith: { first, _ in first })
            let ordered = tasks.sorted { lhs, rhs in
                let left = places[lhs.id]!, right = places[rhs.id]!
                if left.state != right.state { return left.state < right.state }
                if left.recency != right.recency { return left.recency > right.recency }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            var result = NewTaskProjectSummary(place: place, name: name,
                                               state: ordered.first.flatMap { places[$0.id]?.state } ?? .idle)
            for task in ordered {
                if let row = attention[task.id] {
                    result.tasks.append(.attention(row))
                    if row.waitsOnPerson { result.waiting += 1 } else { result.unread += 1 }
                } else if let row = running[task.id] {
                    result.tasks.append(.running(row))
                    result.running += 1
                } else if places[task.id]?.state == .active {
                    result.running += 1
                } else if task.parentTaskID.map(taskIDs.contains) != true {
                    result.tasks.append(.recent(task, answerLine: answerLine(task.id)))
                }
                if TaskAttentionProjection.endedWithResult(task, detail: details[task.id]),
                   calendar.isDate(task.updatedAt, inSameDayAs: now) {
                    result.finishedToday += 1
                }
            }
            result.pullRequests = pullRequestRows(sessions: tasks, pullRequest: pullRequest)
            result.upcoming = upcomingRows(schedules: runs, sessions: tasks, latestTurn: latestTurn,
                                           isOpen: isSuggestionOpen, now: now)
            result.latest = tasks.map(\.updatedAt).max() ?? .distantPast
            guard result.state != .idle || !result.pullRequests.isEmpty || !result.upcoming.isEmpty
                    || now.timeIntervalSince(result.latest) <= recentWindow else { return nil }
            return result
        }

        var summaries = groups.compactMap { group -> NewTaskProjectSummary? in
            guard let project = group.project, !leaving.contains(project.id) else { return nil }
            let runs = schedules.filter { belongs($0.schedule, to: project) }
            return summary(.project(project), name: project.name, tasks: group.sessions, runs: runs)
        }
        if let chatSummary = summary(.chats, name: L10n.string("Chats"), tasks: chats,
                                     runs: schedules.filter {
                                         $0.schedule.destination.workspaceURL == nil && $0.schedule.destination.projectID == nil
                                     }) {
            summaries.append(chatSummary)
        }
        return summaries.enumerated().sorted { lhs, rhs in
            if lhs.element.state != rhs.element.state { return lhs.element.state < rhs.element.state }
            if lhs.element.latest != rhs.element.latest { return lhs.element.latest > rhs.element.latest }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    static func places(_ kept: [String], listing ids: [String]) -> [String] {
        let listed = Set(ids)
        let placed = kept.filter(listed.contains)
        let known = Set(placed)
        return placed + ids.filter { !known.contains($0) }
    }

    static func keepingPlaces(_ places: [String], of summaries: [NewTaskProjectSummary]) -> [NewTaskProjectSummary] {
        keepingPlaces(places, of: summaries, id: \.id)
    }

    static func keepingPlaces<Item>(_ places: [String], of items: [Item], id: (Item) -> String) -> [Item] {
        let index = Dictionary(places.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return items.enumerated().sorted { lhs, rhs in
            switch (index[id(lhs.element)], index[id(rhs.element)]) {
            case let (left?, right?): left < right
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    static let upcomingWindow: TimeInterval = 24 * 60 * 60

    static func upcomingRows(
        schedules: [(schedule: ScheduledTask, nextRun: Date)], sessions: [SessionRecord],
        latestTurn: (UUID) -> TaskLatestTurn? = { _ in nil },
        isOpen: (TaskAttentionSuggestion, UUID) -> Bool = { _, _ in true }, now: Date = Date()
    ) -> [NewTaskUpcomingRow] {
        let runs = schedules
            .filter { $0.schedule.isEnabled && $0.nextRun.timeIntervalSince(now) <= upcomingWindow }
            .sorted { $0.nextRun != $1.nextRun ? $0.nextRun < $1.nextRun : $0.schedule.name < $1.schedule.name }
            .map { NewTaskUpcomingRow.schedule($0.schedule, nextRun: $0.nextRun) }
        let suggested = sessions
            .sorted { $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id.uuidString < $1.id.uuidString }
            .flatMap { task in
                (latestTurn(task.id)?.suggestions ?? []).reversed().filter { isOpen($0, task.id) }
                    .map { NewTaskUpcomingRow.suggestion($0, in: task) }
            }
        return runs + suggested
    }

    static func usageNotices(choices: [AccountChoice]) -> [NewTaskHomeNotice] {
        MenuBarMenuProjection.nearlySpentWindows(choices: choices).map {
            .usage(account: $0.account, window: $0.window, remaining: $0.remaining)
        }
    }

    static func pullRequestRows(
        sessions: [SessionRecord], pullRequest: (UUID) -> TaskPullRequest?
    ) -> [NewTaskPullRequestRow] {
        var seen: Set<String> = []
        return sessions
            .sorted { $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id.uuidString < $1.id.uuidString }
            .compactMap { session in
                guard let pr = pullRequest(session.id), pr.state == .open,
                      seen.insert(pr.url.absoluteString.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))).inserted
                else { return nil }
                return NewTaskPullRequestRow(session: session, pullRequest: pr)
            }
    }

    static let idlePullRequestCandidateLimit = 6

    static func pullRequestCandidates(folder: URL?, sessions: [SessionRecord], idle: [SessionRecord] = []) -> [SessionRecord] {
        let recent = sessions.sorted { $0.updatedAt > $1.updatedAt }
        var picked = Array(recent.prefix(pullRequestCandidateLimit))
        var more: [SessionRecord] = []
        if let folder {
            let key = ProjectSidebarPresentation.folderKey(for: folder)
            more += recent.lazy.filter { ProjectSidebarPresentation.folderKey(for: $0.workspaceURL) == key }
                .prefix(folderPullRequestCandidateLimit)
        }
        more += idle.prefix(idlePullRequestCandidateLimit)
        for task in more where !picked.contains(where: { $0.id == task.id }) { picked.append(task) }
        return picked
    }
}

struct NewTaskHomeProjectFacts: Equatable, Sendable {
    var projects = 0
    var pullRequests = 0
    var leftForAWhile = 0

    init(projects: Int = 0, pullRequests: Int = 0, leftForAWhile: Int = 0) {
        self.projects = projects
        self.pullRequests = pullRequests
        self.leftForAWhile = leftForAWhile
    }

    init(summaries: [NewTaskProjectSummary], idle: [NewTaskIdleProject]) {
        self.init(projects: summaries.filter { $0.project != nil }.count + idle.count,
                  pullRequests: summaries.reduce(0) { $0 + $1.pullRequests.count } + idle.reduce(0) { $0 + $1.pullRequests.count },
                  leftForAWhile: idle.count)
    }

    var summary: String? {
        var parts: [String] = []
        if projects > 0 { parts.append(projects == 1 ? L10n.string("1 project") : L10n.format("%lld projects", projects)) }
        if pullRequests > 0 {
            parts.append(pullRequests == 1 ? L10n.string("1 open pull request") : L10n.format("%lld open pull requests", pullRequests))
        }
        if leftForAWhile > 0 { parts.append(L10n.format("%lld left for a while", leftForAWhile)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct NewTaskRunningRow: Equatable, Identifiable, Sendable {
    let session: SessionRecord
    var subtasks: Int = 0
    let since: Date
    var id: UUID { session.id }
}

struct NewTaskProjectSummary: Equatable, Identifiable, Sendable {
    enum Place: Equatable, Sendable {
        case project(Project)
        case chats
    }

    let place: Place
    let name: String
    var state: TaskAttentionState
    var tasks: [NewTaskProjectTask] = []
    var waiting = 0
    var unread = 0
    var running = 0
    var finishedToday = 0
    var pullRequests: [NewTaskPullRequestRow] = []
    var upcoming: [NewTaskUpcomingRow] = []
    var latest: Date = .distantPast

    init(place: Place, name: String, state: TaskAttentionState) {
        self.place = place
        self.name = name
        self.state = state
    }

    var id: String {
        switch place {
        case let .project(project): project.id.uuidString
        case .chats: "chats"
        }
    }

    var project: Project? {
        if case let .project(project) = place { return project }
        return nil
    }
}

enum NewTaskProjectTask: Equatable, Identifiable, Sendable {
    case attention(NewTaskAttentionRow)
    case running(NewTaskRunningRow)
    case recent(SessionRecord, answerLine: String?)

    var session: SessionRecord {
        switch self {
        case let .attention(row): row.session
        case let .running(row): row.session
        case let .recent(task, _): task
        }
    }

    var id: UUID { session.id }
}

enum NewTaskUpcomingRow: Equatable, Identifiable, Sendable {
    case schedule(ScheduledTask, nextRun: Date)
    case suggestion(TaskAttentionSuggestion, in: SessionRecord)

    var id: String {
        switch self {
        case let .schedule(schedule, _): "schedule:\(schedule.id)"
        case let .suggestion(suggestion, task): "suggestion:\(task.id):\(suggestion.id)"
        }
    }
}

enum NewTaskHomeNotice: Equatable, Hashable, Identifiable, Sendable {
    case usage(account: String, window: String, remaining: String)
    case lowDisk(availableBytes: Int64)
    case memoryPressure
    case thermal

    static let lowDiskBytes: Int64 = 10_000_000_000

    var id: Self { self }

    var text: String {
        switch self {
        case let .usage(account, window, remaining): L10n.format("%@ %@ %@ left", account, window, remaining)
        case let .lowDisk(bytes):
            L10n.format("%@ free on disk", ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        case .memoryPressure: L10n.string("Memory is low")
        case .thermal: L10n.string("The Mac is slowing down to cool")
        }
    }
}

enum NewTaskHomeSection: Hashable, Sendable {
    case project(String)
    case idle
    case moreProjects
    case folder
    case desk(DeskZone)
}

enum DeskZone: Hashable, Sendable {
    case waiting
    case running
    case finished
    case today
}

struct NewTaskHomeListKeyboard: Equatable {
    static let headerID = "header"

    enum Entry: Hashable {
        case row(NewTaskHomeSection, String)
        case toggle(NewTaskHomeSection)
    }

    enum Key: Equatable {
        case up, down, `return`, tab, escape
    }

    enum Outcome: Equatable {
        case handled
        case ignored
        case perform(Entry)
        case returnToComposer
    }

    private(set) var entries: [Entry] = []
    private(set) var highlighted: Int?

    var highlightedEntry: Entry? { highlighted.map { entries[$0] } }

    mutating func list(_ entries: [Entry]) {
        let previous = highlightedEntry
        self.entries = entries
        guard let highlighted else { return }
        if entries.isEmpty {
            self.highlighted = nil
        } else if let previous, let index = entries.firstIndex(of: previous) {
            self.highlighted = index
        } else {
            self.highlighted = min(highlighted, entries.count - 1)
        }
    }

    mutating func enter(at entry: Entry? = nil) -> Bool {
        guard !entries.isEmpty else { return false }
        highlighted = entry.flatMap { entries.firstIndex(of: $0) } ?? 0
        return true
    }

    mutating func leave() { highlighted = nil }

    mutating func press(_ key: Key) -> Outcome {
        guard let current = highlighted, !entries.isEmpty else { return key == .tab ? .returnToComposer : .ignored }
        switch key {
        case .up:
            highlighted = max(0, current - 1)
            return .handled
        case .down:
            highlighted = min(entries.count - 1, current + 1)
            return .handled
        case .return:
            return .perform(entries[current])
        case .tab:
            return .returnToComposer
        case .escape:
            return .ignored
        }
    }
}
