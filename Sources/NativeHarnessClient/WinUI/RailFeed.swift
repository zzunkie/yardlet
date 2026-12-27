import Foundation
import Observation

@MainActor
final class RailFeed: RailSource {
    struct Reading {
        let session: SessionRecord
        let options: ComposerSessionOptions
        let content: SessionRailContent
        let preferences: SessionRailPreferences
        let isAttached: Bool
        let suggestionProgress: [String: TaskSuggestionStore.Progress]
        let stopping: Set<String>
        let modelNames: HarnessModelNames
    }

    var onRead: (Reading) -> Void = { _ in }
    var suggestions: TaskSuggestionActions?
    var isUnseen = false {
        didSet {
            guard isUnseen != oldValue else { return }
            work?.cancel()
            (work, workKey) = (nil, nil)
            guard !isUnseen, let id, let session = model.store.sessions.first(where: { $0.id == id }) else { return }
            followWork(of: session)
        }
    }

    nonisolated static let shortestPause = Duration.milliseconds(500)
    nonisolated static let longestPause = Duration.seconds(3)
    private static var found: [SessionRecord.ID: (git: SessionRailGitInfo, sources: TaskInstructionSources)] = [:]
    private let model: AppModel
    private let controls: TaskAgentControls
    private var id: SessionRecord.ID?
    private var generation = 0
    private var readAt: ContinuousClock.Instant?
    private var pause = RailFeed.shortestPause
    private var waiting: Task<Void, Never>?
    private var git: SessionRailGitInfo?
    private var sources = TaskInstructionSources(origin: .detected, paths: [])
    private var gitKey: String?
    private var gitRead: Task<Void, Never>?
    private var terminals: [CodexBackgroundTerminal] = []
    private var subagents: [AntigravityConversationStore.Subagent] = []
    private var workKey: String?
    private var work: Task<Void, Never>?
    private var agentCalls = SessionRailAgents.Calls()
    private let codexChanges = CodexChangeList()
    private var followedPullRequests: FollowedPullRequests?
    private static var shown: [Shown] = []

    struct FollowedPullRequests: Equatable {
        struct Other: Equatable {
            let url: URL
            let state: TaskPullRequest.State?
        }

        let folder: URL
        let current: URL?
        let others: [Other]

        init(folder: URL, current: TaskPullRequest?, others: [TaskPullRequest]) {
            self.folder = folder
            self.current = current?.url
            self.others = others.map { Other(url: $0.url, state: $0.state) }
        }
    }

    private struct Shown {
        weak var feed: RailFeed?
    }

    init(model: AppModel, controls: TaskAgentControls) {
        self.model = model
        self.controls = controls
        Self.shown.removeAll { $0.feed == nil }
        Self.shown.append(Shown(feed: self))
    }

    func follow(_ id: SessionRecord.ID?) {
        guard id != self.id else { return }
        if let old = self.id, followedPullRequests != nil, !isShownElsewhere(old) {
            model.pullRequestDetails.hide(taskID: old)
        }
        followedPullRequests = nil
        self.id = id
        generation += 1
        for task in [waiting, gitRead, work] { task?.cancel() }
        (waiting, gitRead, work) = (nil, nil, nil)
        (gitKey, workKey, readAt) = (nil, nil, nil)
        let known = id.flatMap { Self.found[$0] }
        (git, sources) = (known?.git, known?.sources ?? TaskInstructionSources(origin: .detected, paths: []))
        terminals = []
        subagents = []
        agentCalls = SessionRailAgents.Calls()
        if id != nil { read() }
    }

    func refresh() {
        guard id != nil else { return }
        gitKey = nil
        read()
    }

    func read() {
        waiting?.cancel()
        waiting = nil
        guard let id else { return }
        generation += 1
        let current = generation
        let began = ContinuousClock.now
        defer {
            let ended = ContinuousClock.now
            pause = RedrawPace.pause(after: ended - began, from: Self.shortestPause, to: Self.longestPause)
            readAt = ended
        }
        let reading = withObservationTracking { make(id) } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.readSoon()
            }
        }
        guard let reading else { return }
        followFolder(of: reading.session)
        followWork(of: reading.session)
        followPullRequests(of: reading.session)
        onRead(reading)
    }

    private func readSoon() {
        guard waiting == nil else { return }
        let left = readAt.map { pause - (ContinuousClock.now - $0) } ?? .zero
        guard left > .zero else { return read() }
        waiting = Task { [weak self] in
            try? await Task.sleep(for: left)
            guard !Task.isCancelled else { return }
            self?.waiting = nil
            self?.read()
        }
    }

    private func make(_ id: SessionRecord.ID) -> Reading? {
        guard let session = model.store.sessions.first(where: { $0.id == id }) else { return nil }
        let entries = model.transcript(for: id).railEntries
        let codex = model.codexRailStateBySessionID[id]
        let usage = codex?.thread?.turns.last(where: { $0.tokenUsage != nil })?.tokenUsage
            ?? model.restoredCodexTokenUsageBySessionID[id]
        let options = ComposerSessionOptionsProjection.make(
            harness: session.harness, session: session, codexCapabilities: model.composerCodexCapabilities(for: session),
            providerCapabilities: model.composerProviderCapabilities(for: session),
            providerUsage: model.providerUsageBySessionID[id], codexTokenUsage: usage, entries: entries,
            isAttached: model.isAttached(id))
        let isRunning = session.status == .running || session.status == .waitingForApproval
        let frame = isRunning ? SessionRailComputerFrame.latest(in: codex) : nil
        let resolution = suggestions?.resolution
        let content = SessionRailContent.make(
            session: session, projectName: model.projects.displayName(for: session), instructionSources: sources,
            git: git, options: options,
            connectors: model.composerConnectorList(for: session, slot: options.connectors),
            account: SessionRailAccount(choice: model.connections.choice(for: session.harness, connection: session.connection)),
            entries: entries, codexPlan: codex?.thread?.turns.last(where: { $0.plan != nil })?.plan,
            pullRequest: model.pullRequests.pullRequest(for: id), otherPullRequests: otherPullRequests(of: id),
            pullRequestState: model.pullRequestDetails.state(for: id), autoFix: model.pullRequestDetails.autoFix.record(for: id),
            autoFixPrompt: ShownPreferences.shared.autoFixPrompt,
            codexChanges: codex.map { codexChanges.changes(from: $0, workspaceURL: session.workspaceURL) } ?? [],
            codexState: codex, antigravitySubagents: subagents,
            generatedFiles: model.generatedFilesBySessionID[id] ?? [],
            agentRuns: model.railAgentRuns(hostedBy: id), agentCalls: agentCalls,
            childTasks: model.railChildTasks(of: id), backgroundTerminals: terminals,
            sessionJobs: model.sessionJobs(of: id),
            schedules: model.scheduledTasks.schedules(continuing: id),
            preview: browserPreview(of: id, isRunning: isRunning)
                ?? frame.map { SessionRailPreview(source: .computer($0), caption: L10n.string("Computer use")) },
            suggestionResolution: resolution.map { read in { id in MainActor.assumeIsolated { read(id) } } })
        let names = HarnessModelNames(
            harness: session.harness, claude: model.modelCatalogs.claudeModels(for: session.connection),
            codex: model.modelCatalogs.codexModels(for: session.connection),
            threadModel: model.modelCatalogs.codexThreads[session.id]?.model)
        var progress: [String: TaskSuggestionStore.Progress] = [:]
        for suggestion in content.suggestions { progress[suggestion.id] = suggestions?.progress(suggestion.id) }
        return Reading(session: session, options: options, content: content,
                       preferences: model.sessionRailPreferences.preferences, isAttached: model.isAttached(id),
                       suggestionProgress: progress, stopping: controls.state(in: id.uuidString).stopping,
                       modelNames: names)
    }

    private func browserPreview(of id: SessionRecord.ID, isRunning: Bool) -> SessionRailPreview? {
        guard AppBrowser.isAvailable, let tab = AppBrowser.shared.agentTab(of: id) else { return nil }
        let shown = TaskSurfaceNavigationProjection.browserKey(inTab: model.taskWorkspaces.state(for: id).panels.trailingSurfaceID)
        return .browser(tab: tab.id, title: tab.title, isTurnRunning: isRunning, panelShowsBrowser: shown == tab.key)
    }

    private func otherPullRequests(of id: SessionRecord.ID) -> [SessionRailContent.OtherPullRequest] {
        model.pullRequests.otherPullRequests(for: id).map { pullRequest in
            let key = PullRequestDetailCenter.key(taskID: id, other: pullRequest.url)
            return SessionRailContent.OtherPullRequest(pullRequest: pullRequest, state: model.pullRequestDetails.state(for: key),
                                                       autoFix: model.pullRequestDetails.autoFix.record(for: key))
        }
    }

    private func followPullRequests(of session: SessionRecord) {
        let current = model.pullRequests.pullRequest(for: session.id)
        let others = model.pullRequests.otherPullRequests(for: session.id)
        let before = followedPullRequests
        let next = FollowedPullRequests(folder: session.workspaceURL, current: current, others: others)
        guard next != before else { return }
        followedPullRequests = next
        let details = model.pullRequestDetails
        let hasMoved = before?.folder != next.folder, hasLeft = current == nil && before?.current != nil
        if hasLeft {
            details.hide(taskID: session.id)
        } else if let current, hasMoved || before?.current != next.current {
            details.show(taskID: session.id, pullRequest: current, folder: session.workspaceURL)
        }
        if hasMoved || hasLeft || before?.others != next.others {
            details.showOthers(others, of: session.id, folder: session.workspaceURL)
        }
    }

    private func isShownElsewhere(_ id: SessionRecord.ID) -> Bool {
        Self.shown.contains { shown in
            guard let feed = shown.feed, feed !== self else { return false }
            return feed.id == id && feed.model === model && feed.followedPullRequests != nil
        }
    }

    private func followFolder(of session: SessionRecord) {
        let key = "\(session.workspaceURL.path(percentEncoded: false))|\(session.status)|\(session.completionState)"
        guard key != gitKey else { return }
        gitKey = key
        gitRead?.cancel()
        gitRead = Task { [weak self] in
            guard let sources = await self?.model.readInstructionSources(for: session) else { return }
            let git = await SessionRailGitInfo.read(folder: session.workspaceURL, knownBranch: session.branch)
            guard !Task.isCancelled, let self else { return }
            let listed = Set(self.model.store.sessions.map(\.id))
            Self.found = Self.found.filter { listed.contains($0.key) }
            if listed.contains(session.id) { Self.found[session.id] = (git, sources) }
            guard git != self.git || sources != self.sources else { return }
            self.git = git
            self.sources = sources
            self.read()
        }
    }

    private func followWork(of session: SessionRecord) {
        guard !isUnseen else { return }
        let key = "\(session.status)|\(session.providerSessionID ?? "")|\(model.isAttached(session.id))"
        guard key != workKey else { return }
        workKey = key
        work?.cancel()
        work = nil
        guard model.hasRailWorkToRead(session) else { return }
        let isRunning = session.status == .running || session.status == .waitingForApproval
        work = Task { [weak self] in
            while !Task.isCancelled {
                guard let hasWork = await self?.readWork(of: session) else { return }
                try? await Task.sleep(for: isRunning || hasWork ? .seconds(5) : .seconds(30))
            }
        }
    }

    private func readWork(of session: SessionRecord) async -> Bool? {
        let terminals = await model.codexBackgroundTerminals(of: session) ?? []
        let subagents = await model.antigravitySubagents(of: session)
        guard !Task.isCancelled else { return nil }
        if terminals != self.terminals || subagents != self.subagents {
            self.terminals = terminals
            self.subagents = subagents
            read()
        }
        return !terminals.isEmpty || subagents.contains { $0.status == .running }
    }
}
