import Foundation
import Observation

@MainActor
@Observable
final class PullRequestDetailCenter {
    struct TaskState: Equatable {
        enum Log: Equatable {
            case loading
            case loaded(String)
            case failed(String)
        }

        var url: URL
        var folder: URL
        var repository: String?
        var detail: PullRequestDetail?
        var problem: PullRequestCLIProblem?
        var isLoading = false
        var lastAsked: Date?
        var mergeMethods: PullRequestMergeMethods?
        var logs: [String: Log] = [:]
        var pendingMerge: PullRequestMergeRequest.Kind?
        var pendingHead: String?
        var runningAction: String?
        var actionError: String?
    }

    @ObservationIgnored let states = TaskStateTable<TaskState>()
    @ObservationIgnored let autoFix: PullRequestAutoFixStore
    @ObservationIgnored private(set) var client: GitHubPullRequestDetailClient?
    @ObservationIgnored var now: @MainActor () -> Date = { Date() }
    @ObservationIgnored var shownInterval: TimeInterval = 180
    @ObservationIgnored var runningChecksInterval: TimeInterval = 30
    @ObservationIgnored var autoFixInterval: TimeInterval = 120
    @ObservationIgnored var tickInterval: Duration = .seconds(15)
    @ObservationIgnored var isTaskIdle: @MainActor (UUID) -> Bool = { _ in false }
    @ObservationIgnored var deliver: (@MainActor (UUID, String) async -> Bool)?
    @ObservationIgnored private(set) var commands: [[String]] = []

    @ObservationIgnored private var shown: Set<UUID> = []
    @ObservationIgnored private var remoteShown: Set<UUID> = []
    @ObservationIgnored private var others: [UUID: Set<UUID>] = [:]
    @ObservationIgnored private var listed: [UUID: Set<UUID>] = [:]
    @ObservationIgnored private var asking: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var delivering: Set<UUID> = []
    @ObservationIgnored private var loop: Task<Void, Never>?

    init(autoFix: PullRequestAutoFixStore = PullRequestAutoFixStore(defaults: nil)) {
        self.autoFix = autoFix
    }

    func state(for taskID: UUID) -> TaskState? { states[taskID] }

    func setState(_ state: TaskState?, for taskID: UUID) { states[taskID] = state }

    func start(_ client: GitHubPullRequestDetailClient, looking: Bool = true) {
        self.client = client
        isLooking = looking
        updateLoop()
        if looking { Task { await tick() } }
    }

    @ObservationIgnored private var isLooking = true

    func stop() {
        loop?.cancel()
        loop = nil
        client = nil
    }

    static func key(taskID: UUID, other url: URL) -> UUID {
        RemoteSidebarMirror.sessionID(for: "\(taskID.uuidString)|\(TaskPullRequest.canonical(url))")
    }

    func isAbout(_ url: URL?, taskID: UUID) -> Bool {
        guard let state = states[taskID], let url else { return true }
        return TaskPullRequest.canonical(state.url) == TaskPullRequest.canonical(url)
    }

    func owner(of key: UUID) -> UUID {
        others.first { $0.value.contains(key) }?.key ?? autoFix.record(for: key)?.taskID ?? key
    }

    func showOthers(_ pullRequests: [TaskPullRequest], of taskID: UUID, folder: URL) {
        listed[taskID] = Set(pullRequests.map { Self.key(taskID: taskID, other: $0.url) })
        autoFix.setListed(listed[taskID] ?? [], of: taskID)
        let followed = Dictionary(pullRequests.filter { $0.state == .open || $0.state == .draft }
            .map { (Self.key(taskID: taskID, other: $0.url), $0) }) { first, _ in first }
        for key in others[taskID] ?? [] where followed[key] == nil { shown.remove(key) }
        others[taskID] = (others[taskID] ?? []).union(followed.keys)
        for (key, pullRequest) in followed { follow(pullRequest, as: key, folder: folder) }
        updateLoop()
    }

    private func handOverAutoFix(to url: URL, of taskID: UUID) {
        if let previous = autoFix.record(for: taskID)?.pullRequestURL {
            guard TaskPullRequest.canonical(previous) != TaskPullRequest.canonical(url) else { return }
            autoFix.move(taskID, to: Self.key(taskID: taskID, other: previous), owner: taskID)
            autoFix.setListed(listed[taskID] ?? [], of: taskID)
        }
        autoFix.move(Self.key(taskID: taskID, other: url), to: taskID, owner: nil)
    }

    func show(taskID: UUID, pullRequest: TaskPullRequest, folder: URL) {
        handOverAutoFix(to: pullRequest.url, of: taskID)
        follow(pullRequest, as: taskID, folder: folder)
    }

    private func follow(_ pullRequest: TaskPullRequest, as taskID: UUID, folder: URL) {
        let previous = states[taskID]
        shown.insert(taskID)
        if previous?.url != pullRequest.url || previous?.folder != folder {
            states[taskID] = TaskState(url: pullRequest.url, folder: folder, repository: pullRequest.repository)
        }
        autoFix.follow(pullRequest.url, folder: folder, for: taskID)
        updateLoop()
        if previous?.url != pullRequest.url || previous?.folder != folder || previous?.lastAsked == nil
            || now().timeIntervalSince(previous?.lastAsked ?? .distantPast) >= 60 {
            Task { await refresh(taskID) }
        }
    }

    func showRemote(taskID: UUID, pullRequest: TaskPullRequest, folder: URL) {
        let localWasShown = shown.contains(taskID)
        remoteShown.insert(taskID)
        show(taskID: taskID, pullRequest: pullRequest, folder: folder)
        if !localWasShown { shown.remove(taskID) }
    }

    func hideRemote(taskID: UUID) {
        remoteShown.remove(taskID)
        updateLoop()
    }

    func hide(taskID: UUID) {
        shown.remove(taskID)
        shown.subtract(others[taskID] ?? [])
        updateLoop()
    }

    func clear(taskID: UUID) {
        shown.remove(taskID)
        if states[taskID] != nil { states[taskID] = nil }
        updateLoop()
    }

    func refresh(_ taskID: UUID) async {
        guard asking[taskID] == nil else { return }
        let read = Task {
            while let asked = await ask(taskID), let current = states[taskID], current.url != asked {}
            asking[taskID] = nil
        }
        asking[taskID] = read
        await read.value
    }

    private func refreshAfterChange(_ taskID: UUID) async {
        await asking[taskID]?.value
        guard let newer = asking[taskID] else { return await refresh(taskID) }
        await newer.value
    }

    private func ask(_ taskID: UUID) async -> URL? {
        guard let client, var state = states[taskID] ?? autoFixState(taskID) else { return nil }
        state.isLoading = true
        state.lastAsked = now()
        states[taskID] = state
        record(["pr", "view", state.url.absoluteString])
        let answer = await client.detail(of: state.url, in: state.folder)
        guard let asked = states[taskID], asked.url == state.url else { return state.url }
        var methods = asked.mergeMethods
        if methods == nil, ((try? answer.get()) ?? asked.detail)?.isOpen == true {
            record(["repo", "view"])
            methods = await client.mergeMethods(repository: asked.repository, in: asked.folder) ?? .all
        }
        guard var current = states[taskID], current.url == state.url else { return state.url }
        current.isLoading = false
        current.lastAsked = state.lastAsked
        switch answer {
        case let .success(detail):
            current.detail = detail
            current.problem = nil
        case let .failure(problem):
            current.problem = problem
        }
        current.mergeMethods = methods
        if states[taskID] != current { states[taskID] = current }
        await evaluateAutoFix(taskID)
        return state.url
    }

    func loadLog(taskID: UUID, check: PullRequestDetail.Check) async {
        guard let client, let runID = check.runID, var state = states[taskID] else { return }
        state.logs[check.id] = .loading
        states[taskID] = state
        record(GitHubPullRequestDetailClient.failedLogArguments(runID: runID, of: state.url))
        let result = await client.failedLog(runID: runID, of: state.url, in: state.folder)
        guard var current = states[taskID], current.url == state.url, current.logs[check.id] == .loading else { return }
        switch result {
        case let .success(text): current.logs[check.id] = .loaded(text)
        case let .failure(problem): current.logs[check.id] = .failed(problem.message)
        }
        states[taskID] = current
    }

    func closeLog(taskID: UUID, check: PullRequestDetail.Check) {
        guard var state = states[taskID], state.logs[check.id] != nil else { return }
        state.logs[check.id] = nil
        states[taskID] = state
    }

    func rerunFailed(taskID: UUID, checks: [PullRequestDetail.Check]) async {
        guard let client, var state = states[taskID], state.runningAction == nil else { return }
        let runs = Array(Set(checks.compactMap(\.runID))).sorted()
        guard !runs.isEmpty else { return }
        state.runningAction = "rerun"
        state.actionError = nil
        states[taskID] = state
        var error: String?
        for run in runs {
            record(GitHubPullRequestDetailClient.rerunArguments(runID: run, of: state.url))
            if case let .failure(problem) = await client.rerunFailedJobs(runID: run, of: state.url, in: state.folder) {
                error = problem.message
            }
        }
        if var current = states[taskID], current.url == state.url {
            current.runningAction = nil
            current.actionError = error
            states[taskID] = current
        }
        await refreshAfterChange(taskID)
    }

    static var changedSinceAsked: String {
        L10n.string("This pull request changed after you were asked, so nothing was merged. Review it and try again.")
    }

    func requestMerge(taskID: UUID, _ kind: PullRequestMergeRequest.Kind, of asked: PullRequestDetail? = nil) {
        guard var state = states[taskID], let detail = state.detail, detail.isOpen else { return }
        state.pendingMerge = kind
        state.pendingHead = (asked ?? detail).headSHA
        state.actionError = nil
        states[taskID] = state
    }

    func cancelMerge(taskID: UUID) {
        guard var state = states[taskID], state.pendingMerge != nil else { return }
        state.pendingMerge = nil
        state.pendingHead = nil
        states[taskID] = state
    }

    func refuseMerge(taskID: UUID) {
        guard var state = states[taskID] else { return }
        state.pendingMerge = nil
        state.pendingHead = nil
        state.actionError = Self.changedSinceAsked
        states[taskID] = state
    }

    func confirmMerge(taskID: UUID) async {
        guard let client, var state = states[taskID], let kind = state.pendingMerge, let detail = state.detail,
              state.runningAction == nil else { return }
        let head = state.pendingHead
        guard kind == .disableAuto || detail.headSHA == head else { return refuseMerge(taskID: taskID) }
        state.pendingMerge = nil
        state.pendingHead = nil
        state.runningAction = "merge"
        state.actionError = nil
        states[taskID] = state
        let request = PullRequestMergeRequest(url: detail.url, kind: kind, headSHA: head)
        record(request.arguments)
        let result = await client.merge(request, in: state.folder)
        if case let .failure(problem) = result { endMerge(of: state.url, taskID: taskID, error: problem.message) }
        await refreshAfterChange(taskID)
        if case .success = result { endMerge(of: state.url, taskID: taskID) }
        if kind != .disableAuto, case .failure = result, let current = states[taskID], current.url == state.url,
           current.pendingMerge == nil, current.detail?.headSHA != head { refuseMerge(taskID: taskID) }
    }

    private func endMerge(of url: URL, taskID: UUID, error: String? = nil) {
        guard var state = states[taskID], state.url == url else { return }
        state.runningAction = nil
        if let error { state.actionError = error }
        states[taskID] = state
    }

    func setAutoFix(_ on: Bool, taskID: UUID) {
        let state = states[taskID]
        let owner = owner(of: taskID)
        autoFix.setChoice(on ? .on : .off, for: taskID, pullRequestURL: state?.url, folder: state?.folder,
                          owner: owner == taskID ? nil : owner)
        autoFix.setListed(listed[owner] ?? [], of: owner)
        updateLoop()
        if on { Task { await evaluateAutoFix(taskID) } }
    }

    func taskBecameIdle(_ taskID: UUID) {
        let keys = autoFix.enabledTaskIDs.filter { owner(of: $0) == taskID }
        guard !keys.isEmpty else { return }
        Task { for key in keys { await evaluateAutoFix(key) } }
    }

    func forget(_ taskID: UUID) {
        for key in (others.removeValue(forKey: taskID) ?? []).union([taskID]) {
            shown.remove(key)
            if states[key] != nil { states[key] = nil }
        }
        listed[taskID] = nil
        autoFix.forget(taskID)
        updateLoop()
    }

    func autoFixDecision(for taskID: UUID) -> PullRequestAutoFixDecision {
        PullRequestAutoFixPolicy.decide(record: autoFix.record(for: taskID), detail: states[taskID]?.detail,
                                        taskIsIdle: isTaskIdle(owner(of: taskID)))
    }

    func evaluateAutoFix(_ taskID: UUID) async {
        let owner = owner(of: taskID)
        guard case let .send(key, message) = autoFixDecision(for: taskID), let deliver,
              delivering.insert(owner).inserted else { return }
        defer { delivering.remove(owner) }
        if await deliver(owner, message) {
            autoFix.recordSent(key, at: now(), for: taskID)
        }
    }

    private func autoFixState(_ taskID: UUID) -> TaskState? {
        guard let record = autoFix.record(for: taskID), record.isActive, let url = record.pullRequestURL,
              let path = record.folderPath else { return nil }
        let state = TaskState(url: url, folder: URL(filePath: path, directoryHint: .isDirectory),
                              repository: TaskPullRequest.repository(in: url))
        states[taskID] = state
        return state
    }

    func isDue(_ taskID: UUID) -> Bool {
        let state = states[taskID]
        if let detail = state?.detail, !detail.isOpen { return false }
        guard let lastAsked = state?.lastAsked else { return true }
        let elapsed = now().timeIntervalSince(lastAsked)
        if shown.contains(taskID) || remoteShown.contains(taskID) {
            let interval = state?.detail?.count(.pending) ?? 0 > 0 ? runningChecksInterval : shownInterval
            if elapsed >= interval { return true }
        }
        return autoFix.record(for: taskID)?.isActive == true && elapsed >= autoFixInterval
    }

    func tick() async {
        let watched = shown.union(remoteShown).union(autoFix.enabledTaskIDs)
        for taskID in watched where isDue(taskID) {
            await refresh(taskID)
        }
    }

    private func updateLoop() {
        let wanted = client != nil && isLooking && !(shown.isEmpty && remoteShown.isEmpty && autoFix.enabledTaskIDs.isEmpty)
        if !wanted {
            loop?.cancel()
            loop = nil
        } else if loop == nil {
            loop = Task { [weak self] in
                while !Task.isCancelled {
                    guard let interval = self?.tickInterval else { return }
                    try? await Task.sleep(for: interval)
                    guard !Task.isCancelled, let self else { return }
                    await self.tick()
                }
            }
        }
    }

    private func record(_ command: [String]) {
        commands.append(command)
        if commands.count > 50 { commands.removeFirst(commands.count - 50) }
    }
}
