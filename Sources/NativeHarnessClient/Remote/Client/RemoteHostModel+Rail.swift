import Foundation
import YardletRemote

extension RemoteHostModel {
    func railBrowser(_ taskID: String) -> SessionRailPreview? {
        let tab = offersBrowser && looksConnected ? browser.agentTab(of: taskID) : nil
        return .hostBrowser(tabID: tab?.tabId, title: tab?.title, isTurnRunning: task(taskID)?.running == true,
                            panelShowsBrowser: browser.taskID == taskID)
    }

    func showRailBrowser(_ taskID: String) {
        showBrowser(taskID: taskID, tabID: browser.agentTab(of: taskID)?.tabId)
    }

    func readTaskRail(_ taskID: String) async {
        guard offersTaskRail, isConnected, isShowingTask(taskID) else { return }
        guard readingTaskRails.insert(taskID).inserted else {
            return await withCheckedContinuation { taskRailReaders[taskID, default: []].append($0) }
        }
        let answer: RemoteResponse = await withCheckedContinuation { continuation in
            requestInOrder(.taskRail(taskID: taskID)) { continuation.resume(returning: $0) }
        }
        readingTaskRails.remove(taskID)
        if isShowingTask(taskID), offersTaskRail, answer.ok, taskRailFacts[taskID] != answer.rail {
            taskRailFacts[taskID] = answer.rail
        }
        guard let cameMeanwhile = taskRailReaders.removeValue(forKey: taskID) else { return }
        Task {
            await readTaskRail(taskID)
            cameMeanwhile.forEach { $0.resume() }
        }
    }

    func railComposerOptions(_ taskID: String) -> ComposerSessionOptions? {
        guard taskSettings[taskID] != nil || taskRailFacts[taskID] != nil else { return nil }
        var options = RemoteTaskSettingsProjection.options(shownTaskSettings(taskID), task: task(taskID))
        if let facts = taskRailFacts[taskID] { RemoteRailProjection.applyContext(facts, to: &options) }
        return options
    }

    func compactOffer(_ taskID: String) -> (isAvailable: Bool, unavailableReason: String)? {
        guard taskControls, let facts = taskRailFacts[taskID], facts.compactOffered else { return nil }
        let running = task(taskID)?.running == true
        return (looksConnected && facts.compactAvailable && !running,
                running ? L10n.format("Available when %@ finishes this turn", task(taskID)?.harnessName ?? name)
                    : L10n.string("Available when reconnected"))
    }

    func compact(_ taskID: String) {
        Task { _ = await runComposerCommand(taskID, name: "compact", arguments: nil) }
    }

    func performRailAction(_ taskID: String, action: String, targetID: String? = nil, confirmed: Bool = false) {
        let key = taskID + ":" + action + ":" + (targetID ?? "")
        guard runningRailActions.insert(key).inserted else { return }
        Task {
            defer { runningRailActions.remove(key) }
            if await perform(.railAction(taskID: taskID, action: action, targetID: targetID, confirmed: confirmed)) {
                await readTaskRail(taskID)
            }
        }
    }

    func runRailAction<Answer>(_ taskID: String, action: String,
                               _ work: @MainActor () async -> Answer) async -> Answer? {
        let key = taskID + ":" + action + ":"
        guard runningRailActions.insert(key).inserted else { return nil }
        defer { runningRailActions.remove(key) }
        return await work()
    }

    func railFix(_ taskID: String) async -> String? {
        let request = RemoteRequest.railAction(taskID: taskID, action: "draftFix", targetID: nil, confirmed: true)
        guard let answer = await runRailAction(taskID, action: "draftFix", { await response(to: request) }) else { return nil }
        if !answer.ok { commandError = Self.message(for: answer.error, host: name) }
        return answer.ok ? answer.output : nil
    }

    func showAsked(in changes: inout SessionRailContent.Changes, of taskID: String) {
        RemoteRailProjection.showAsked(runningRailActions.compactMap {
            $0.hasPrefix(taskID + ":") ? String($0.dropFirst(taskID.count + 1)) : nil
        }, in: &changes)
    }

    func isRunningRailAction(_ action: String, targetID: String? = nil, in taskID: String) -> Bool {
        runningRailActions.contains(taskID + ":" + action + ":" + (targetID ?? ""))
    }

    func stopRailAgent(_ agent: SessionRailAgents.Agent, in taskID: String) {
        guard let wire = railAgent(agent, in: taskID) else { return }
        performRailAction(taskID, action: RemoteRailProjection.stopAction(wire.kind), targetID: wire.targetID)
    }

    func isStoppingRailAgent(_ agent: SessionRailAgents.Agent, in taskID: String) -> Bool {
        guard let wire = railAgent(agent, in: taskID) else { return false }
        return isRunningRailAction(RemoteRailProjection.stopAction(wire.kind), targetID: wire.targetID, in: taskID)
    }

    private func railAgent(_ agent: SessionRailAgents.Agent, in taskID: String) -> RemoteRailFacts.Agent? {
        taskRailFacts[taskID]?.agents.first { $0.id == agent.id }
    }
}

enum RemoteRailProjection {
    static let askedAction = "asked"
    private static let askedOfPullRequest: Set<String> = ["draftFix", "rerunFailed", "requestMerge", "confirmMerge", "setAutoFix"]

    static func showAsked(_ running: [String], in changes: inout SessionRailContent.Changes) {
        for key in running {
            let parts = key.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard let action = parts.first else { continue }
            if action == "refreshPR" { changes.pullRequestState?.isLoading = true }
            guard askedOfPullRequest.contains(action) else { continue }
            changes.pullRequestState?.runningAction = askedAction
            if action == "setAutoFix", parts.count == 2 {
                var record = changes.autoFix ?? PullRequestAutoFixRecord(choice: nil)
                record.choice = parts[1] == "true" ? .on : .off
                changes.autoFix = record
                changes.asksAboutAutoFix = false
            }
        }
    }

    static func outputRows(_ outputs: [RemoteOutput]) -> [SessionRailContent.Output] {
        outputs.map { output in
            SessionRailContent.Output(url: URL(filePath: output.path), writtenAt: output.writtenAt.map(date))
        }
    }

    static func stopAction(_ kind: String) -> String {
        switch kind {
        case "childTask": "stopChild"
        case "harnessSubtask": "stopBackground"
        default: "stopAgent"
        }
    }

    static func date(_ milliseconds: Int64) -> Date { Date(timeIntervalSince1970: Double(milliseconds) / 1000) }

    static func mergeKey(_ kind: PullRequestMergeRequest.Kind) -> String {
        switch kind {
        case let .merge(method): "merge:" + method.rawValue
        case let .enableAuto(method): "enableAuto:" + method.rawValue
        case .disableAuto: "disableAuto"
        }
    }

    static func mergeKind(_ key: String) -> PullRequestMergeRequest.Kind? {
        if key == "disableAuto" { return .disableAuto }
        let parts = key.split(separator: ":").map(String.init)
        guard parts.count == 2, let method = PullRequestDetail.MergeMethod(rawValue: parts[1]) else { return nil }
        switch parts[0] {
        case "merge": return .merge(method)
        case "enableAuto": return .enableAuto(method)
        default: return nil
        }
    }

    static func pullRequestState(_ facts: RemoteRailFacts) -> PullRequestDetailCenter.TaskState? {
        guard let pr = facts.pullRequest else { return nil }
        let detail = facts.pullRequestDetail.map { value in
            PullRequestDetail(number: value.number, url: value.url, title: value.title,
                state: TaskPullRequest.State(rawValue: value.state) ?? .open,
                headBranch: value.headBranch, baseBranch: value.baseBranch, headSHA: value.headSHA,
                mergeable: value.mergeable, mergeState: PullRequestDetail.MergeState(rawValue: value.mergeState) ?? .unknown,
                review: value.review.flatMap(TaskPullRequest.Review.init(rawValue:)),
                reviews: value.reviews.compactMap {
                    guard let decision = PullRequestDetail.Review.Decision(rawValue: $0.decision) else { return nil }
                    return PullRequestDetail.Review(author: $0.author, decision: decision, submittedAt: $0.submittedAt.map(date))
                }, autoMerge: value.autoMerge.flatMap(PullRequestDetail.MergeMethod.init(rawValue:)),
                checks: value.checks.map {
                    PullRequestDetail.Check(id: $0.id, name: $0.name, workflow: $0.workflow,
                        bucket: PullRequestDetail.Check.Bucket(rawValue: $0.bucket) ?? .pending, state: $0.state,
                        link: $0.link, startedAt: $0.startedAt.map(date), completedAt: $0.completedAt.map(date))
                })
        }
        return PullRequestDetailCenter.TaskState(url: pr.url, folder: URL(filePath: "/"), repository: pr.repository,
            detail: detail, isLoading: facts.pullRequestLoading,
            mergeMethods: facts.mergeMethods.map { PullRequestMergeMethods(squash: $0.contains("SQUASH"),
                merge: $0.contains("MERGE"), rebase: $0.contains("REBASE")) },
            logs: facts.logs.mapValues { value in
                switch value.state {
                case "loaded": .loaded(value.text ?? "")
                case "failed": .failed(value.text ?? "")
                default: .loading
                }
            }, pendingMerge: facts.pendingMerge.flatMap(mergeKind), runningAction: facts.runningAction,
            actionError: facts.actionError)
    }

    static func applyContext(_ facts: RemoteRailFacts, to options: inout ComposerSessionOptions) {
        options.contextUsage = facts.contextUsage.map {
            HarnessProtocolUsage(inputTokens: $0.inputTokens, cachedInputTokens: $0.cachedInputTokens,
                outputTokens: $0.outputTokens, reasoningTokens: $0.reasoningTokens, totalCostUSD: $0.totalCostUSD,
                contextWindowTokens: $0.contextWindowTokens, contextUsedTokens: $0.contextUsedTokens, extensionValues: [:])
        }
        options.contextUsage?.contextWindowModel = facts.contextWindowModel
        options.contextUsage?.contextBreakdown = facts.contextBreakdown.map {
            HarnessContextBreakdown(categories: $0.categories.compactMap {
                guard let kind = HarnessContextBreakdown.Category.Kind(rawValue: $0.kind) else { return nil }
                return HarnessContextBreakdown.Category(name: $0.name, tokens: $0.tokens, kind: kind)
            }, windowTokens: $0.windowTokens, autoCompactThresholdTokens: $0.autoCompactThresholdTokens,
            isAutoCompactEnabled: $0.isAutoCompactEnabled, autoCompactSource: $0.autoCompactSource)
        }
        options.reportsContextWindow = facts.reportsContextWindow
        options.usageBreakdowns = facts.usageBreakdowns.map {
            ComposerUsageBreakdown(title: $0.title, total: $0.total,
                counts: $0.counts.map { ComposerUsageBreakdown.Count(label: $0.label, tokens: $0.tokens) },
                cacheHitFraction: $0.cacheHitFraction)
        }
    }

    static func content(session: SessionRecord, projectName: String, options: ComposerSessionOptions?,
                        outputs: [RemoteOutput], hostName: String?, facts: RemoteRailFacts?,
                        connectors: ComposerConnectorList? = nil,
                        suggestions: [ConversationTaskSuggestion] = [], fallbackAccountName: String? = nil,
                        accountChoices: [AccountChoice] = []) -> SessionRailContent {
        var options = options ?? ComposerSessionOptions(harnessName: session.harness.displayName,
            input: HarnessComposerInputPolicy(harness: session.harness), submission: .providerInput)
        if let facts { applyContext(facts, to: &options) }
        let entries = (facts?.background ?? []).map {
            TranscriptEntry(id: RemoteTurnProjection.uuid("rail-background:" + $0.id), createdAt: date($0.startedAt), content: .activity(
                HarnessActivity(id: $0.id, kind: $0.kind, title: $0.title, isBackground: true,
                    subtask: HarnessSubtaskReference(taskID: $0.taskID, taskType: $0.taskType)),
                state: TranscriptActivityState(rawValue: $0.state) ?? .running))
        }
        let account = (facts?.accountName ?? fallbackAccountName).map { name in
            SessionRailAccount(name: name, label: SessionRailAccountLabel.label(named: name, among: accountChoices),
                               windows: (facts?.accountWindows ?? []).map {
                AccountLimitWindow(id: $0.id, name: $0.name, remainingPercent: $0.remainingPercent,
                    resetsAt: $0.resetsAt.map(date), evidence: UsageEvidenceKind(rawValue: $0.evidence) ?? .notExposed)
            }, checkedAt: facts?.accountCheckedAt.map(date))
        }
        let git = facts.map { facts in
            SessionRailGitInfo(branch: facts.branch, branchURL: facts.branchURL, changes: facts.changes.map {
                GitChangeSummary(changedFiles: $0.changedFiles, additions: $0.additions,
                                 deletions: $0.deletions, untrackedFiles: $0.untrackedFiles)
            })
        }
        let plan = facts.flatMap { facts -> CodexPlanState? in
            guard !facts.plan.isEmpty else { return nil }
            return CodexPlanState(explanation: facts.planExplanation, steps: facts.plan.map {
                let status: CodexPlanStepStatus = switch $0.status {
                case "pending": .pending
                case "inProgress": .inProgress
                case "completed": .completed
                default: .unknown($0.status)
                }
                return CodexPlanStep(id: $0.id, text: $0.text, status: status)
            })
        }
        let pullRequest = facts?.pullRequest.map {
            TaskPullRequest(number: $0.number, url: $0.url, repository: $0.repository,
                state: $0.state.flatMap(TaskPullRequest.State.init(rawValue:)),
                checks: $0.checks.flatMap(TaskPullRequest.Checks.init(rawValue:)),
                review: $0.review.flatMap(TaskPullRequest.Review.init(rawValue:)))
        }
        var content = SessionRailContent.make(session: session, projectName: projectName,
            instructionSources: TaskInstructionSources(origin: facts?.instructionOrigin == "provider" ? .provider : .detected,
                                                       paths: facts?.instructionPaths ?? []),
            git: git, options: options, connectors: connectors, account: account, entries: entries,
            codexPlan: plan, pullRequest: pullRequest, pullRequestState: facts.flatMap(pullRequestState),
            autoFix: facts?.autoFixOn.map { PullRequestAutoFixRecord(choice: $0 ? .on : .off) },
            backgroundTerminals: (facts?.terminals ?? []).map {
                CodexBackgroundTerminal(processID: $0.processID, itemID: $0.itemID,
                                        command: $0.command, workspacePath: $0.workspacePath)
            })
        content.changes?.asksAboutAutoFix = facts?.asksAboutAutoFix == true
        content.environment.folderURL = nil
        content.environment.hostName = hostName
        content.environment.worktreeName = facts?.worktreeName
        content.environment.folderName = facts?.folderName ?? projectName
        content.environment.additionalRoots = facts?.additionalRoots ?? []
        content.outputs = outputRows(outputs)
        content.suggestions = suggestions
        if let facts, !facts.agents.isEmpty {
            content.agents = SessionRailAgents(agents: facts.agents.compactMap(agent).map { agent in
                var agent = agent
                if agent.harnessLabel == nil { agent.harness = session.harness }
                return agent
            })
        }
        return content
    }

    static func agent(_ value: RemoteRailFacts.Agent) -> SessionRailAgents.Agent? {
        let kind: SessionRailAgents.Agent.Kind
        switch value.kind {
        case "childTask":
            guard let id = value.targetID.flatMap(UUID.init(uuidString:)) else { return nil }
            kind = .childTask(id)
        case "codexThread": kind = .codexThread(value.targetID ?? value.id)
        case "antigravitySubagent": kind = .antigravitySubagent(value.targetID ?? value.id)
        case "yardletAgent": kind = .yardletAgent(agentID: value.targetID.flatMap(UUID.init(uuidString:)), prompt: value.title)
        case "harnessSubtask": kind = .harnessSubtask(HarnessActivity(id: value.targetID ?? value.id,
            kind: "Agent", title: value.title))
        default: return nil
        }
        let status: SessionRailAgents.Agent.Status = switch value.status {
        case "pending": .pending
        case "running": .running
        case "waiting": .waiting
        case "completed": .completed
        case "failed": .failed
        case "stopped": .stopped
        default: .idle
        }
        return SessionRailAgents.Agent(id: value.id, kind: kind, title: value.title,
            harnessLabel: value.harnessLabel, model: value.model, status: status, startedAt: value.startedAt.map(date),
            depth: value.depth, canStop: value.canStop, waitingFor: value.waitingFor == "input" ? .input : .approval)
    }
}
