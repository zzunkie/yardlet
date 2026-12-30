import Foundation

struct SessionRailAccount: Equatable, Sendable {
    var name: String
    var label: String
    var windows: [AccountLimitWindow]
    var checkedAt: Date?

    init(name: String, label: String? = nil, windows: [AccountLimitWindow] = [], checkedAt: Date? = nil) {
        self.name = name
        self.label = label ?? name
        self.windows = windows
        self.checkedAt = checkedAt
    }

    init(choice: AccountChoice, among choices: [AccountChoice] = []) {
        self.init(name: choice.fullTitle, label: SessionRailAccountLabel.label(choice, among: choices),
                  windows: MenuBarMenuProjection.summaryMetrics(choice.quotas).map { AccountLimitWindow(metric: $0.metric) },
                  checkedAt: choice.snapshot?.checkedAt)
    }
}

struct SessionRailGitInfo: Equatable, Sendable {
    var branch: String?
    var branchURL: URL?
    var changes: GitChangeSummary?

    static func read(folder: URL, knownBranch: String?) async -> SessionRailGitInfo {
        let files = await Task.detached(priority: .utility) { () -> (String?, URL?) in
            let branch = GitWorktreeOriginResolver.currentBranch(folder) ?? knownBranch
            let repository = GitWorktreeOriginResolver.remoteURLs(folder).lazy.compactMap(GitHubRemote.webURL).first
            return (branch, both(repository, branch).flatMap { GitHubRemote.branchURL(repository: $0, branch: $1) })
        }.value
        let changes = try? await GitDiffService().changeSummary(workspaceURL: folder)
        return SessionRailGitInfo(branch: files.0, branchURL: files.1, changes: changes)
    }
}

private func both<A, B>(_ a: A?, _ b: B?) -> (A, B)? {
    guard let a, let b else { return nil }
    return (a, b)
}

struct SessionRailContent: Equatable {
    struct Environment: Equatable {
        var worktreeName: String?
        var folderName: String
        var folderURL: URL?
        var additionalRoots: [String]
        var branch: String?
        var branchURL: URL?
        var instructionSources: TaskInstructionSources
        var harness: HarnessKind

        var hostName: String? = nil

        var locationTitle: String { worktreeName == nil ? (hostName ?? L10n.string("Local")) : L10n.string("Worktree") }
    }

    struct Settings: Equatable {
        var model: ComposerModelSlot?
        var mode: ComposerModeSlot?
        var permission: ComposerPermissionSlot?
        var accountName: String?
        var accountLabel: String?

        var summary: String? {
            let mode: String? = switch self.mode {
            case let .selector(selector, _, _)?: ProviderCapabilityAccessibility.selectedChoiceName(for: selector)
            case .planIndicator?: L10n.string("Plan mode indicator")
            case nil: nil
            }
            let parts = [model.map(\.menu.title), mode, permission?.title].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
    }

    struct Progress: Equatable {
        var plan: ConversationPlan

        var total: Int { plan.steps.count }
        var done: Int { plan.completedCount }

        var currentStepID: String? {
            if let step = plan.steps.first(where: { $0.status == .inProgress }) { return step.id }
            guard done > 0 else { return nil }
            return plan.steps.first { $0.status == .pending }?.id
        }

        var summary: String { L10n.format("%lld of %lld", Int64(done), Int64(total)) }
    }

    struct OtherPullRequest: Equatable {
        var pullRequest: TaskPullRequest
        var state: PullRequestDetailCenter.TaskState?
        var autoFix: PullRequestAutoFixRecord?

        var settled: TaskPullRequest? {
            [state?.detail?.summary, pullRequest].compactMap(\.self)
                .first { $0.state == .merged || $0.state == .closed }
        }
    }

    struct Changes: Equatable {
        var summary: GitChangeSummary?
        var pullRequest: TaskPullRequest?
        var otherPullRequests: [OtherPullRequest] = []
        var pullRequestState: PullRequestDetailCenter.TaskState?
        var autoFix: PullRequestAutoFixRecord?
        var asksAboutAutoFix = false

        var detail: PullRequestDetail? { pullRequestState?.detail }

        var rollup: String? {
            if let pullRequest { return "#\(pullRequest.number)" }
            guard let summary, !summary.isEmpty else { return nil }
            return summary.fileCount == 1 ? L10n.string("1 file") : L10n.format("%lld files", Int64(summary.fileCount))
        }
    }

    var environment: Environment
    var settings: Settings?
    var context: ComposerContextSummary?
    var contextUsage: HarnessProtocolUsage?
    var usageBreakdowns: [ComposerUsageBreakdown] = []
    var contextLimit: ComposerContextLimitSlot?
    var usage: SessionRailAccount?
    var connectors: ComposerConnectorList?
    var progress: Progress?
    var changes: Changes?
    var agents: SessionRailAgents?
    var suggestions: [ConversationTaskSuggestion] = []
    var backgroundTasks: BackgroundTasksProjection?
    var backgroundTerminals: [CodexBackgroundTerminal] = []
    var sessionJobs: [ClaudeSessionJob] = []
    var schedules: [ScheduledTask] = []
    var preview: SessionRailPreview?
    var outputs: [Output] = []
    var isWorking = false

    struct Output: Identifiable, Equatable {
        let url: URL
        let writtenAt: Date?
        var id: String { url.path(percentEncoded: false) }
        var name: String { url.lastPathComponent }
    }

    static let outputLimit = 50
    static let documentExtensions: Set<String> = [
        "md", "markdown", "txt", "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "key", "pages", "numbers", "csv",
        "tsv", "html", "htm", "rtf", "png", "jpg", "jpeg", "gif", "webp", "svg", "heic", "mp4", "mov", "webm", "mp3",
        "wav", "m4a", "zip"
    ]

    static func make(
        session: SessionRecord,
        projectName: String,
        instructionSources: TaskInstructionSources,
        git: SessionRailGitInfo?,
        options: ComposerSessionOptions,
        connectors: ComposerConnectorList?,
        account: SessionRailAccount?,
        entries: [TranscriptEntry],
        codexPlan: CodexPlanState?,
        pullRequest: TaskPullRequest?,
        otherPullRequests: [OtherPullRequest] = [],
        pullRequestState: PullRequestDetailCenter.TaskState?,
        autoFix: PullRequestAutoFixRecord? = nil,
        autoFixPrompt: PullRequestAutoFixPrompt = .ask,
        codexChanges: [CodexChangeHandoff] = [],
        codexState: CodexTaskState? = nil,
        antigravitySubagents: [AntigravityConversationStore.Subagent] = [],
        generatedFiles: [Output] = [],
        agentRuns: [SessionRailAgents.Run] = [],
        agentCalls: SessionRailAgents.Calls = SessionRailAgents.Calls(),
        childTasks: [SessionRailAgents.Child] = [],
        backgroundTerminals: [CodexBackgroundTerminal] = [],
        sessionJobs: [ClaudeSessionJob] = [],
        schedules: [ScheduledTask] = [],
        preview: SessionRailPreview? = nil,
        suggestionResolution: ((String) -> TaskSuggestionResolution?)? = nil
    ) -> SessionRailContent {
        let environment = Environment(
            worktreeName: session.originWorkspacePath == nil ? nil : (session.worktreeName ?? session.branch),
            folderName: projectName,
            folderURL: session.workspaceURL,
            additionalRoots: session.additionalRoots,
            branch: git?.branch ?? session.branch,
            branchURL: git?.branchURL,
            instructionSources: instructionSources,
            harness: session.harness)

        let settings = Settings(model: options.model.flatMap { $0.menu.isEmpty ? nil : $0 }, mode: options.mode,
                                permission: options.permission, accountName: account?.name ?? session.connection?.name,
                                accountLabel: account?.label ?? session.connection?.name)
        let hasSettings = settings.model != nil || settings.mode != nil || settings.permission != nil
            || settings.accountName != nil

        let plan = codexPlan.map(ConversationPlan.init(codex:)) ?? Self.latestPlan(in: entries)
        let background = BackgroundTasksProjection(entries: entries, includesAgents: false)
        let changes = Changes(
            summary: git?.changes, pullRequest: pullRequest, otherPullRequests: otherPullRequests,
            pullRequestState: pullRequestState, autoFix: autoFix,
            asksAboutAutoFix: pullRequest != nil && PullRequestAutoFixPolicy.asks(
                record: autoFix, prompt: autoFixPrompt, detail: pullRequestState?.detail))
        let hasChanges = pullRequest != nil || git?.changes?.isEmpty == false

        return SessionRailContent(
            environment: environment,
            settings: hasSettings ? settings : nil,
            context: ComposerContextSummary.make(usage: options.contextUsage,
                                                 reportsContextWindow: options.reportsContextWindow),
            contextUsage: options.contextUsage,
            usageBreakdowns: options.usageBreakdowns,
            contextLimit: options.contextLimit,
            usage: account.flatMap { $0.windows.isEmpty ? nil : $0 },
            connectors: connectors.flatMap { $0.rows.isEmpty ? nil : $0 },
            progress: plan.flatMap { $0.steps.isEmpty ? nil : Progress(plan: $0) },
            changes: hasChanges ? changes : nil,
            agents: SessionRailAgents.make(harness: session.harness, entries: entries, codexState: codexState,
                                           antigravitySubagents: antigravitySubagents,
                                           runs: agentRuns, calls: agentCalls, children: childTasks,
                                           isWorking: session.status == .running || session.status == .waitingForApproval),
            suggestions: suggestionResolution.map { resolution in
                ConversationTaskSuggestionProjection.suggestions(in: entries, codexState: codexState)
                    .filter { resolution($0.id) == nil }
            } ?? [],
            backgroundTasks: background.isShown ? background : nil,
            backgroundTerminals: backgroundTerminals,
            sessionJobs: sessionJobs,
            schedules: schedules.filter { $0.isEnabled || $0.canResume },
            preview: preview,
            outputs: outputs(entries: entries, codexChanges: codexChanges,
                             generatedFiles: generatedFiles + generatedImages(in: codexState),
                             workspaceURL: session.workspaceURL),
            isWorking: session.status == .running || session.status == .waitingForApproval)
    }

    static func reads(_ entry: TranscriptEntry) -> Bool {
        switch entry.content {
        case .plan, .permission(_, .pending):
            return true
        case let .activity(activity, state):
            if activity.subtask != nil || SessionRailAgents.claudeAgentTools.contains(activity.kind)
                || ConversationAgentRunProjection.isRunAgentCall(activity) {
                return true
            }
            guard state == .completed else { return false }
            if activity.diffs.contains(where: { $0.oldText == nil && $0.newText != nil && !$0.path.isEmpty }) { return true }
            return ConversationTaskSuggestionProjection.suggestion(from: activity) != nil
        default:
            return false
        }
    }

    static func reads(_ item: CodexItemState) -> Bool {
        switch item.content {
        case .collaboration, .subagentActivity, .mcpToolCall, .fileChange, .imageGeneration: true
        default: false
        }
    }

    static func outputs(entries: [TranscriptEntry], codexChanges: [CodexChangeHandoff],
                        generatedFiles: [Output] = [], workspaceURL: URL) -> [Output] {
        let root = PathRules.current.path(of: workspaceURL.standardized)
        var seen = Set<String>()
        var result: [Output] = []
        func add(_ url: URL, at date: Date?) {
            guard WorkspaceFileLocation.isHere(url, from: [workspaceURL]) else { return }
            let url = url.standardized
            let path = url.path(percentEncoded: false)
            guard result.count < outputLimit, seen.insert(path).inserted else { return }
            if PathRules.current.isStrictlyInside(PathRules.current.path(of: url), folder: root),
               !documentExtensions.contains(url.pathExtension.lowercased()) { return }
            result.append(Output(url: url, writtenAt: date))
        }
        for entry in entries.reversed() {
            guard result.count < outputLimit else { break }
            guard case let .activity(activity, .completed) = entry.content else { continue }
            for diff in activity.diffs where diff.oldText == nil && diff.newText != nil && !diff.path.isEmpty {
                add(PathRules.current.url(for: diff.path, in: workspaceURL), at: entry.recordedAt)
            }
        }
        for change in codexChanges.reversed() where change.status == "add" && change.isApplied {
            guard result.count < outputLimit else { break }
            if let url = change.verifiedURL { add(url, at: nil) }
        }
        for file in generatedFiles.prefix(outputLimit) where WorkspaceFileLocation.isHere(file.url, from: [workspaceURL]) {
            let url = file.url.standardized
            guard seen.insert(url.path(percentEncoded: false)).inserted else { continue }
            let place = result.firstIndex { ($0.writtenAt ?? .distantPast) < (file.writtenAt ?? .distantPast) }
            result.insert(Output(url: url, writtenAt: file.writtenAt), at: place ?? result.count)
        }
        return Array(result.prefix(outputLimit))
    }

    static func generatedImages(in state: CodexTaskState?) -> [Output] {
        (state?.thread?.turns ?? []).reversed().flatMap { turn in
            turn.items.reversed().compactMap { item -> Output? in
                guard case let .imageGeneration(image) = item.content, image.status == "completed",
                      image.failure == nil || image.failure == .null, let path = image.savedPath,
                      PathRules.current.isAbsolute(path) else { return nil }
                return Output(url: URL(filePath: path), writtenAt: item.completedAt ?? turn.completedAt)
            }
        }
    }

    func has(_ kind: SessionRailCardKind) -> Bool {
        switch kind {
        case .environment: true
        case .settings: settings != nil
        case .context: context != nil
        case .usage: usage != nil
        case .connectors: connectors != nil
        case .progress: progress != nil
        case .changes: changes != nil
        case .suggestions: !suggestions.isEmpty
        case .agents: agents != nil
        case .backgroundTasks:
            backgroundTasks != nil || !backgroundTerminals.isEmpty || !sessionJobs.isEmpty || !schedules.isEmpty
        case .preview: preview != nil
        case .outputs: !outputs.isEmpty
        case .goal, .servers: false
        }
    }

    func cards(_ preferences: SessionRailPreferences) -> [SessionRailCardKind] {
        preferences.resolvedOrder.filter { has($0) && !preferences.isHidden($0) }
    }

    func rollup(_ kind: SessionRailCardKind) -> String? {
        switch kind {
        case .environment:
            return environment.worktreeName ?? environment.locationTitle
        case .settings:
            return settings?.summary
        case .context:
            return context?.percent.map { "\($0)%" }
        case .usage:
            let measured = (usage?.windows ?? []).filter { $0.usedPercent != nil }
            if measured.count > 1 {
                return measured.prefix(2).map { window in
                    "\(Self.shortWindowName(window.name)) \(Int64(saturating: window.usedPercent!.rounded()))%"
                }.joined(separator: " · ")
            }
            guard let window = usage?.windows.first, let used = window.usedPercent else { return nil }
            return L10n.format("%.0f%% used", used)
        case .connectors:
            guard let connectors else { return nil }
            let reconnect = connectors.needsReconnectionCount
            if reconnect > 0 {
                return reconnect == 1 ? L10n.string("1 needs reconnection")
                    : L10n.format("%lld need reconnection", Int64(reconnect))
            }
            let connected = connectors.rows.filter { $0.state == .connected }.count
            return L10n.format("%lld connected", Int64(connected))
        case .progress:
            return progress?.summary
        case .changes:
            return changes?.rollup
        case .suggestions:
            return suggestions.isEmpty ? nil : String(suggestions.count)
        case .agents:
            guard let agents else { return nil }
            let waiting = agents.agents.filter { $0.status == .waiting }
            if !waiting.isEmpty {
                return L10n.string(waiting.allSatisfy { $0.waitingFor == .input } ? "Needs input" : "Needs approval")
            }
            let active = agents.activeCount
            return active > 0 ? L10n.format("%lld running", Int64(active))
                : L10n.format("%lld agents", Int64(agents.agents.count))
        case .backgroundTasks:
            let count = (backgroundTasks?.rows.count ?? 0) + backgroundTerminals.count
            let scheduled = sessionJobs.count + schedules.filter(\.isEnabled).count
            let parts = [count == 0 ? nil : L10n.format("%lld running", Int64(count)),
                         scheduled == 0 ? nil : L10n.format("%lld scheduled", Int64(scheduled))]
            let rollup = parts.compactMap { $0 }.joined(separator: " · ")
            return rollup.isEmpty ? nil : rollup
        case .preview:
            return preview?.title
        case .outputs:
            return outputs.isEmpty ? nil : String(outputs.count)
        case .goal, .servers:
            return nil
        }
    }

    func meter(_ kind: SessionRailCardKind) -> Double? {
        switch kind {
        case .context: context?.fraction
        case .usage:
            (usage?.windows ?? []).filter({ $0.usedPercent != nil }).count > 1
                ? nil : usage?.windows.first?.usedPercent.map { $0 / 100 }
        default: nil
        }
    }

    static func shortWindowName(_ name: String) -> String {
        var short = name.trimmingCharacters(in: .whitespaces)
        for suffix in [" limit", " Limit", " 한도", "한도"] where short.hasSuffix(suffix) {
            short = String(short.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        return short.isEmpty ? name : short
    }

    static func latestPlan(in entries: [TranscriptEntry]) -> ConversationPlan? {
        for entry in entries.reversed() {
            if case let .plan(text) = entry.content {
                let plan = ConversationPlan.parse(text, stepIDPrefix: entry.id.uuidString)
                return plan.steps.isEmpty ? nil : plan
            }
        }
        return nil
    }
}
