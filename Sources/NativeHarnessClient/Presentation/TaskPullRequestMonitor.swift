import Foundation
import Observation

@MainActor
@Observable
final class TaskPullRequestMonitor {
    @ObservationIgnored let pullRequests = TaskStateTable<TaskPullRequest>()
    @ObservationIgnored let others = TaskStateTable<[TaskPullRequest]>()

    @ObservationIgnored private(set) var sources: TaskPullRequestSources?
    @ObservationIgnored var policy = TaskPullRequestRefreshPolicy()
    @ObservationIgnored var lookInterval: Duration = .seconds(30)
    @ObservationIgnored var now: @MainActor () -> Date = { Date() }

    @ObservationIgnored private var focused: [UUID: TaskPullRequestTarget] = [:]
    @ObservationIgnored private var rows: [UUID: TaskPullRequestTarget] = [:]
    @ObservationIgnored private var homes: [UUID: [UUID: TaskPullRequestTarget]] = [:]
    @ObservationIgnored private var remotes: [UUID: TaskPullRequestTarget] = [:]
    @ObservationIgnored private var records: [UUID: Record] = [:]
    @ObservationIgnored private var asking: Set<Subject> = []
    @ObservationIgnored private var lastAnswers: [Subject: (askedAt: Date, answer: GitHubPullRequestClient.Answer)] = [:]
    @ObservationIgnored private var runningQueries = 0
    @ObservationIgnored private var queryWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private(set) var isApplicationActive = true
    @ObservationIgnored private(set) var questionCount = 0

    private struct Record {
        var scan: ClaudePullRequestLinkScan?
        var link: TaskPullRequestLink?
        var otherLinks: [TaskPullRequestLink] = []
        var subject: Subject?
        var lastAsked: Date?
    }

    private enum Subject: Hashable {
        case link(String)
        case branch(folder: String, branch: String)
    }

    func pullRequest(for taskID: UUID) -> TaskPullRequest? {
        pullRequests[taskID]
    }

    func setPullRequest(_ pullRequest: TaskPullRequest?, for taskID: UUID) {
        pullRequests[taskID] = pullRequest
    }

    func otherPullRequests(for taskID: UUID) -> [TaskPullRequest] {
        others[taskID] ?? []
    }

    func setOtherPullRequests(_ pullRequests: [TaskPullRequest], for taskID: UUID) {
        let shown = pullRequests.isEmpty ? nil : pullRequests
        if others[taskID] != shown { others[taskID] = shown }
    }

    @discardableResult
    func start(_ sources: TaskPullRequestSources) -> Task<Void, Never> {
        self.sources = sources
        updateLoop()
        return look(at: shownTargets.map { ($0, .shown) })
    }

    @discardableResult
    func show(_ shown: [TaskPullRequestTarget]) -> Task<Void, Never> {
        let looks = changes(from: { focused[$0] }, to: shown)
        focused = Dictionary(shown.map { ($0.taskID, $0) }) { first, _ in first }
        updateLoop()
        return look(at: looks)
    }

    @discardableResult
    func showRow(_ target: TaskPullRequestTarget) -> Task<Void, Never> {
        let looks = changes(from: shownTarget, to: [target])
        rows[target.taskID] = target
        updateLoop()
        return look(at: looks)
    }

    func hideRow(_ taskID: UUID) {
        rows[taskID] = nil
        updateLoop()
    }

    @discardableResult
    func showHome(_ shown: [TaskPullRequestTarget], screen: UUID) -> Task<Void, Never> {
        let looks = changes(from: shownTarget, to: shown)
        homes[screen] = shown.isEmpty ? nil : Dictionary(shown.map { ($0.taskID, $0) }) { first, _ in first }
        updateLoop()
        return look(at: looks)
    }

    @discardableResult
    func showRemote(_ target: TaskPullRequestTarget) -> Task<Void, Never> {
        let looks = changes(from: { remotes[$0] }, to: [target])
        remotes[target.taskID] = target
        updateLoop()
        return look(at: looks)
    }

    func hideRemote(_ taskID: UUID) {
        guard remotes.removeValue(forKey: taskID) != nil else { return }
        updateLoop()
    }

    func forget(_ taskID: UUID) {
        focused[taskID] = nil
        rows[taskID] = nil
        remotes[taskID] = nil
        homes = homes.compactMapValues { targets in
            let kept = targets.filter { $0.key != taskID }
            return kept.isEmpty ? nil : kept
        }
        records[taskID] = nil
        pullRequests.removeValue(forKey: taskID)
        others.removeValue(forKey: taskID)
        updateLoop()
    }

    private var homeTargets: [UUID: TaskPullRequestTarget] {
        homes.values.reduce(into: [:]) { merged, targets in merged.merge(targets) { first, _ in first } }
    }

    private func shownTarget(_ taskID: UUID) -> TaskPullRequestTarget? {
        focused[taskID] ?? rows[taskID] ?? homes.values.lazy.compactMap { $0[taskID] }.first
    }

    private var shownTargets: [TaskPullRequestTarget] {
        let homeTargets = homeTargets.values.filter { focused[$0.taskID] == nil && rows[$0.taskID] == nil }
        let local = Array(focused.values) + rows.values.filter { focused[$0.taskID] == nil } + homeTargets
        return local.filter { remotes[$0.taskID] == nil } + remotes.values
    }

    private func mayLook(at taskID: UUID, _ occasion: TaskPullRequestRefreshPolicy.Occasion) -> Bool {
        isApplicationActive || occasion == .shown || remotes[taskID] != nil
    }

    private func changes(
        from before: (UUID) -> TaskPullRequestTarget?, to shown: [TaskPullRequestTarget]
    ) -> [(TaskPullRequestTarget, TaskPullRequestRefreshPolicy.Occasion)] {
        shown.compactMap { target in
            guard let previous = before(target.taskID) else { return (target, .shown) }
            if previous.isWorking && !target.isWorking || previous.workspaceURL != target.workspaceURL
                || previous.claudeConversation != target.claudeConversation {
                return (target, .stillShown)
            }
            return nil
        }
    }

    func setApplicationActive(_ active: Bool) {
        guard active != isApplicationActive else { return }
        isApplicationActive = active
        updateLoop()
        if active { Task { await lookAtShownTasks() } }
    }

    func lookAtShownTasks() async {
        await look(at: shownTargets.map { ($0, .stillShown) }).value
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    private func updateLoop() {
        let isShown = isApplicationActive && !(focused.isEmpty && rows.isEmpty && homes.isEmpty)
        let wanted = sources != nil && (isShown || !remotes.isEmpty)
        if !wanted {
            stop()
        } else if loop == nil {
            loop = Task { [weak self] in
                while !Task.isCancelled {
                    guard let interval = self?.lookInterval else { return }
                    try? await Task.sleep(for: interval)
                    guard !Task.isCancelled, let self else { return }
                    await self.lookAtShownTasks()
                }
            }
        }
    }

    private func look(at looks: [(TaskPullRequestTarget, TaskPullRequestRefreshPolicy.Occasion)]) -> Task<Void, Never> {
        Task { [weak self] in
            guard let self, !looks.isEmpty else { return }
            let branches = FolderBranches()
            await withTaskGroup(of: Void.self) { group in
                for (target, occasion) in looks {
                    group.addTask { await self.look(at: target, occasion: occasion, branches: branches) }
                }
            }
        }
    }

    private func isShown(_ target: TaskPullRequestTarget) -> Bool {
        [shownTarget(target.taskID), remotes[target.taskID]].contains { current in
            current.map {
                $0.workspaceURL == target.workspaceURL && $0.claudeConversation == target.claudeConversation
            } == true
        }
    }

    private actor FolderBranches {
        private var reads: [String: Task<String?, Never>] = [:]

        func branch(in folder: URL, read: @escaping @Sendable (URL) -> String?) async -> String? {
            let key = ProjectSidebarPresentation.normalizedPath(for: folder)
            if let known = reads[key] { return await known.value }
            let reading = Task.detached(priority: .utility) { read(folder) }
            reads[key] = reading
            return await reading.value
        }
    }

    private func look(at target: TaskPullRequestTarget, occasion: TaskPullRequestRefreshPolicy.Occasion,
                      branches: FolderBranches) async {
        let id = target.taskID
        guard let sources, mayLook(at: id, occasion) else { return }
        let previousScan = records[id]?.scan
        let read = await Task.detached(priority: .utility) {
            let scan = target.claudeConversation.flatMap { sources.scanLink($0, previousScan) }
            let links = TaskPullRequestLink.distinct(
                (scan?.links ?? []) + (target.claudeConversation.map(sources.appLinks) ?? []))
            let branch = links.isEmpty ? await branches.branch(in: target.workspaceURL, read: sources.gitHubBranch) : nil
            return (scan: scan, links: links, branch: branch)
        }.value
        guard isShown(target) else { return }
        var record = records[id] ?? Record()
        record.scan = read.scan
        record.link = read.links.first
        record.otherLinks = Array(read.links.dropFirst())
        let folder = ProjectSidebarPresentation.normalizedPath(for: target.workspaceURL)
        let subject: Subject? = record.link.map { .link($0.url.absoluteString) }
            ?? read.branch.map { .branch(folder: folder, branch: $0) }

        if let link = record.link {
            let named = TaskPullRequest(link: link)
            if let shown = pullRequests[id], shown.isSamePullRequest(as: named), shown.source == .transcriptLink {
            } else {
                pullRequests[id] = named
            }
        } else if subject == nil {
            if pullRequests[id] != nil { pullRequests[id] = nil }
        } else if case let .branch(_, branch) = subject, let shown = pullRequests[id], shown.source != .branch(branch) {
            pullRequests[id] = nil
        }

        var subjectChanged = record.subject != subject
        record.subject = subject
        if subjectChanged { record.lastAsked = nil }
        if subjectChanged, let subject, let last = lastAnswers[subject] {
            record.lastAsked = last.askedAt
            subjectChanged = false
            apply(last.answer, about: subject, link: record.link, to: id)
        }
        records[id] = record
        async let othersAsked: Void = lookAtOthers(of: target, occasion: occasion)
        await askAboutCurrent(subject, subjectChanged: subjectChanged, of: target, occasion: occasion)
        await othersAsked
    }

    private func lookAtOthers(of target: TaskPullRequestTarget,
                              occasion: TaskPullRequestRefreshPolicy.Occasion) async {
        let id = target.taskID
        showOthers(for: id)
        for link in records[id]?.otherLinks ?? [] {
            guard focused[id] != nil else { return }
            let subject = Subject.link(link.url.absoluteString)
            let last = lastAnswers[subject]
            var settled = false
            if case let .found(pullRequest)? = last?.answer { settled = pullRequest.isSettled }
            guard policy.shouldAsk(lastAsked: last?.askedAt, now: now(), occasion: occasion, subjectChanged: false,
                                   settled: settled) else { continue }
            await ask(subject, askedAt: now(), of: target, occasion: occasion)
        }
    }

    private func showOthers(for id: UUID) {
        let known = otherPullRequests(for: id)
        setOtherPullRequests((records[id]?.otherLinks ?? []).map { link in
            let named = TaskPullRequest(link: link)
            if case let .found(answer)? = lastAnswers[.link(link.url.absoluteString)]?.answer,
               answer.number == link.number { return answer.named(by: link) }
            return known.first { $0.isSamePullRequest(as: named) } ?? named
        }, for: id)
    }

    private func askAboutCurrent(_ subject: Subject?, subjectChanged: Bool, of target: TaskPullRequestTarget,
                                 occasion: TaskPullRequestRefreshPolicy.Occasion) async {
        let id = target.taskID
        guard let subject else { return }
        let settled = pullRequests[id]?.isSettled == true
        guard policy.shouldAsk(lastAsked: records[id]?.lastAsked, now: now(), occasion: occasion,
                               isFocused: focused[id] != nil || remotes[id] != nil, subjectChanged: subjectChanged,
                               settled: settled) else { return }
        let askedAt = now()
        records[id]?.lastAsked = askedAt
        await ask(subject, askedAt: askedAt, of: target, occasion: occasion)
    }

    private func ask(_ subject: Subject, askedAt: Date, of target: TaskPullRequestTarget,
                     occasion: TaskPullRequestRefreshPolicy.Occasion) async {
        guard let sources else { return }
        guard asking.insert(subject).inserted else { return }
        defer { asking.remove(subject) }

        await acquireQuerySlot()
        defer { releaseQuerySlot() }
        guard mayLook(at: target.taskID, occasion) else { return }
        questionCount += 1
        let folder = target.workspaceURL
        let answer: GitHubPullRequestClient.Answer
        switch subject {
        case let .link(text):
            guard let url = URL(string: text) else { return }
            answer = await sources.gitHub.pullRequest(at: url, in: folder)
        case let .branch(_, branch):
            answer = await sources.gitHub.pullRequest(forBranch: branch, in: folder)
        }
        lastAnswers[subject] = (askedAt, answer)
        for (taskID, other) in records where other.subject == subject {
            records[taskID]?.lastAsked = askedAt
            apply(answer, about: subject, link: other.link, to: taskID)
        }
        for (taskID, other) in records where other.otherLinks.contains(where: { .link($0.url.absoluteString) == subject }) {
            showOthers(for: taskID)
        }
    }

    private func apply(_ answer: GitHubPullRequestClient.Answer, about subject: Subject, link: TaskPullRequestLink?,
                       to id: UUID) {
        switch answer {
        case var .found(pullRequest):
            if case .link = subject, let link {
                guard pullRequest.number == link.number else { return }
                pullRequest = pullRequest.named(by: link)
            }
            if pullRequests[id] != pullRequest { pullRequests[id] = pullRequest }
        case .none:
            if case .branch = subject, pullRequests[id] != nil { pullRequests[id] = nil }
        case .unavailable:
            break
        }
    }

    private func acquireQuerySlot() async {
        if runningQueries < max(1, policy.maximumConcurrentQueries) {
            runningQueries += 1
            return
        }
        await withCheckedContinuation { queryWaiters.append($0) }
    }

    private func releaseQuerySlot() {
        if queryWaiters.isEmpty {
            runningQueries -= 1
        } else {
            queryWaiters.removeFirst().resume()
        }
    }
}

extension AppModel {
    func pullRequestTargets() -> [TaskPullRequestTarget] {
        var ids = splitWindows.onScreenSessionIDs
        if splits.activeSplit == nil, let selected = store.selectedSessionID, !ids.contains(selected) { ids.append(selected) }
        return ids.compactMap { id in store.sessions.first { $0.id == id } }
            .map { TaskPullRequestTarget(session: $0) }
    }

    func startPullRequestLookups() {
        guard !usesVisualFixture, pullRequests.sources == nil else { return }
        let appLinks = ClaudeAppPullRequestLinks(root: claudeDesktopSessionsRoot)
        pullRequests.show(pullRequestTargets())
        pullRequests.start(.live(scanLink: { conversation, previous in
            try? ClaudeSubagentTranscriptReader(configDirectory: conversation.configDirectory)
                .pullRequestLinkScan(sessionID: conversation.providerSessionID, previous: previous)
        }, appLinks: { appLinks.links(for: $0.providerSessionID) }))
        pullRequestDetails.isTaskIdle = { [weak self] id in self?.canTakeAutoFix(id) ?? false }
        var retries = PullRequestAutoFixRetries()
        pullRequestDetails.deliver = { [weak self] id, message in
            guard let delivery = await self?.deliverAutomatically(message, to: id) else { return false }
            return retries.isDone(with: message, for: id, after: delivery)
        }
        pullRequestDetails.start(GitHubPullRequestDetailClient(cli: LocalGitHubCLI()))
    }

    func canTakeAutoFix(_ taskID: UUID) -> Bool {
        guard let session = store.sessions.first(where: { $0.id == taskID }) else { return false }
        return session.status != .running && session.status != .waitingForApproval
            && composerDrafts.tasks.draft(for: taskID).editState == nil
            && !isHeld(session, by: TaskBlocker.holdingOffActions)
            && !isHeldElsewhere(session)
    }

    func deliverAutoFix(_ message: String, to taskID: UUID) async -> Bool {
        await deliverAutomatically(message, to: taskID) == .taken
    }

    func deliverAutomatically(_ message: String, to taskID: UUID) async -> AutomaticDelivery {
        guard canTakeAutoFix(taskID), let session = store.sessions.first(where: { $0.id == taskID }) else {
            return .refused(nil)
        }
        continuations.unstartedByStop.remove(taskID)
        if continuations.holdUntilUsageLimitResets(HarnessUserInput(text: message), for: taskID) != nil
            || continuations.holdUntilAccountMoves(HarnessUserInput(text: message), for: taskID) { return .taken }
        if let limit = planLimit(for: session) {
            if errorBySessionID[taskID] != limit.message { reportTaskError(limit.message, in: taskID) }
            return .refused(limit.message)
        }
        if let refusal = sendRefusal(for: session) { return .refused(refusal.message) }
        let isTaken = if session.harness == .codex {
            await submitCodex(CodexComposerDraft(inputs: [.text(message)]), action: .automatic, to: session,
                              returning: .sender)
        } else {
            await send(HarnessUserInput(text: message), to: session, returning: .sender)
        }
        if isTaken || continuations.unstartedByStop.contains(taskID) { return .taken }
        return .failed(sendRefusal(for: session)?.message ?? errorBySessionID[taskID])
    }
}
