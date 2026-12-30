import Foundation
import YardletAgentTools

struct SessionRailAgents: Equatable {
    struct Agent: Identifiable, Equatable {
        enum Kind: Equatable {
            case harnessSubtask(HarnessActivity)
            case codexThread(String)
            case antigravitySubagent(String)
            case yardletAgent(agentID: UUID?, prompt: String)
            case childTask(UUID)
        }

        enum Status: Equatable {
            case pending
            case running
            case waiting
            case completed
            case failed
            case stopped
            case idle

            var isActive: Bool { self == .running || self == .waiting }
            var isUnderWay: Bool { isActive || self == .pending }
        }

        let id: String
        var kind: Kind
        var title: String
        var harnessLabel: String?
        var harness: HarnessKind?
        var model: String?
        var status: Status
        var startedAt: Date?
        var depth = 0
        var canStop = false
        var requests: [ConversationRequest] = []
        var questions: [CodexAsyncQuestion] = []
        var waitingFor: TaskPendingRequest = .approval

        var opensPanel: Bool {
            switch kind {
            case let .harnessSubtask(activity): activity.subtask?.hasConversation == true
            case .codexThread, .antigravitySubagent: true
            case let .yardletAgent(agentID, _): agentID != nil
            case .childTask: false
            }
        }
    }

    struct Run: Equatable {
        var id: UUID
        var harness: HarnessKind
        var model: String?
        var prompt: String
        var state: AgentRun.State
        var startedAt: Date
        var isTasksOwn = true
        var requests: [ConversationRequest] = []

        @MainActor
        init(_ run: AgentRun) {
            id = run.id
            harness = run.harness
            model = run.model
            prompt = run.prompt
            state = run.state
            startedAt = run.startedAt
            isTasksOwn = run.callerID == run.hostTaskID
            requests = run.state == .waitingForApproval ? run.pendingRequests : []
        }

        init(id: UUID, harness: HarnessKind, model: String? = nil, prompt: String, state: AgentRun.State,
             startedAt: Date, isTasksOwn: Bool = true, requests: [ConversationRequest] = []) {
            self.id = id
            self.harness = harness
            self.model = model
            self.prompt = prompt
            self.state = state
            self.startedAt = startedAt
            self.isTasksOwn = isTasksOwn
            self.requests = requests
        }
    }

    struct Child: Equatable {
        var id: UUID
        var title: String
        var harness: HarnessKind
        var status: Agent.Status
        var createdAt: Date
        var requests: [ConversationRequest] = []
        var questions: [CodexAsyncQuestion] = []
        var waitingFor: TaskPendingRequest = .approval

        init(id: UUID, title: String, harness: HarnessKind, status: Agent.Status, createdAt: Date) {
            self.id = id
            self.title = title
            self.harness = harness
            self.status = status
            self.createdAt = createdAt
        }

        init(_ session: SessionRecord, waitsForPerson: Bool = false) {
            let status: Agent.Status = switch session.status {
            case .running: waitsForPerson ? .waiting : .running
            case .waitingForApproval: .waiting
            case .failed: .failed
            case .completed, .ready:
                session.completionState == .failed ? .failed : session.completionState == .completed ? .completed : .idle
            }
            self.init(id: session.id, title: session.title, harness: session.harness, status: status,
                      createdAt: session.createdAt)
        }

        init(_ session: SessionRecord, wait: Wait?, isQueued: Bool = false) {
            self.init(session, waitsForPerson: wait != nil)
            if isQueued { status = .pending }
            guard let wait else { return }
            status = .waiting
            requests = wait.requests
            questions = wait.questions
            waitingFor = wait.kind
        }
    }

    struct Wait: Equatable {
        var requests: [ConversationRequest] = []
        var questions: [CodexAsyncQuestion] = []
        var kind: TaskPendingRequest = .approval

        init(requests: [ConversationRequest] = [], questions: [CodexAsyncQuestion] = [],
             attention: TaskPendingRequest? = nil) {
            self.requests = requests
            self.questions = questions
            kind = if requests.isEmpty, questions.isEmpty {
                attention ?? .approval
            } else {
                requests.allSatisfy(\.asksForAnswer) ? .input : .approval
            }
        }
    }

    let agents: [Agent]

    var activeCount: Int { agents.filter(\.status.isActive).count }

    static func make(harness: HarnessKind, entries: [TranscriptEntry], codexState: CodexTaskState?,
                     antigravitySubagents: [AntigravityConversationStore.Subagent] = [],
                     runs: [Run] = [], calls: Calls = Calls(), children: [Child] = [],
                     isWorking: Bool = true) -> SessionRailAgents? {
        var agents = subtasks(in: entries, harness: harness)
        agents += codexThreads(in: codexState)
        agents += Self.antigravitySubagents(antigravitySubagents, isWorking: isWorking)
        agents += yardletAgents(harness: harness, entries: entries, codexState: codexState, runs: runs, read: calls)
        agents += children.map { child in
            Agent(id: "task:\(child.id.uuidString)", kind: .childTask(child.id), title: child.title,
                  harnessLabel: child.harness == harness ? nil : child.harness.displayName, harness: child.harness,
                  status: child.status, startedAt: child.createdAt, canStop: child.status == .pending, requests: child.requests,
                  questions: child.questions, waitingFor: child.waitingFor)
        }
        guard !agents.isEmpty else { return nil }
        for index in agents.indices where agents[index].harness == nil { agents[index].harness = harness }
        return SessionRailAgents(agents: ordered(agents))
    }

    private static func antigravitySubagents(_ subagents: [AntigravityConversationStore.Subagent],
                                             isWorking: Bool) -> [Agent] {
        subagents.map { subagent in
            let status: Agent.Status = switch subagent.status {
            case .running: isWorking ? .running : .idle
            case .completed: .completed
            case .failed: .failed
            case .stopped: .stopped
            }
            return Agent(
                id: "antigravity:\(subagent.conversationID)",
                kind: .antigravitySubagent(subagent.conversationID),
                title: subagent.displayTitle,
                status: status,
                startedAt: subagent.startedAt
            )
        }
    }

    private static func ordered(_ agents: [Agent]) -> [Agent] {
        let top = agents.filter { $0.depth == 0 }
        let nested = agents.filter { $0.depth > 0 }
        let active = top.filter(\.status.isUnderWay)
            .sorted { ($0.startedAt ?? .distantPast) < ($1.startedAt ?? .distantPast) }
        let rest = top.filter { !$0.status.isUnderWay }
            .sorted { ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast) }
        var result: [Agent] = []
        var placed = Set<String>()
        for agent in active + rest {
            result.append(agent)
            placed.insert(agent.id)
            for child in nested where parentID(of: child) == agent.id {
                result.append(child)
                placed.insert(child.id)
            }
        }
        for var child in nested where !placed.contains(child.id) {
            child.depth = 0
            result.append(child)
        }
        return result
    }

    private static func parentID(of agent: Agent) -> String? {
        guard case let .harnessSubtask(activity) = agent.kind, let parent = activity.subtask?.parentTaskID else {
            return nil
        }
        return "subtask:\(parent)"
    }

    static let claudeAgentTools: Set<String> = ["Agent", "Task"]

    private static func subtasks(in entries: [TranscriptEntry], harness: HarnessKind) -> [Agent] {
        var order: [String] = []
        var latest: [String: (activity: HarnessActivity, state: TranscriptActivityState, startedAt: Date?)] = [:]
        for entry in entries {
            guard case let .activity(activity, state) = entry.content else { continue }
            let isAgent = activity.subtask.map(\.isAgent)
                ?? (harness == .claudeCode && claudeAgentTools.contains(activity.kind))
            guard isAgent else { continue }
            let id = activity.subtask?.taskID.map { "subtask:\($0)" } ?? "activity:\(activity.id)"
            if let known = latest[id] {
                latest[id] = (activity, state, known.startedAt)
            } else {
                order.append(id)
                latest[id] = (activity, state, entry.recordedAt)
            }
        }
        let taskIDs = Set(order.compactMap { latest[$0]?.activity.subtask?.taskID })
        return order.compactMap { id -> Agent? in
            guard let (activity, state, startedAt) = latest[id] else { return nil }
            let status: Agent.Status = switch state {
            case .running: .running
            case .completed:
                switch activity.outcome {
                case .failed?: .failed
                case .stopped?: .stopped
                case nil: .completed
                }
            case .failed: .failed
            case .stopped: .stopped
            }
            let nested = activity.subtask?.parentTaskID.map(taskIDs.contains) == true
            return Agent(id: id, kind: .harnessSubtask(activity), title: activity.title, model: activity.subtask?.model,
                         status: status, startedAt: startedAt, depth: nested ? 1 : 0,
                         canStop: status == .running && activity.subtask?.taskID != nil)
        }
    }

    static func codexStatus(_ value: String?) -> Agent.Status? {
        switch value {
        case "pendingInit", "running": .running
        case "completed", "shutdown": .completed
        case "interrupted": .stopped
        case "errored", "notFound": .failed
        default: nil
        }
    }

    private static func codexThreads(in state: CodexTaskState?) -> [Agent] {
        guard let turns = state?.thread?.turns else { return [] }
        var order: [String] = []
        var agents: [String: Agent] = [:]
        func add(_ threadID: String, title: String?, model: String?, startedAt: Date?) {
            guard agents[threadID] == nil else { return }
            order.append(threadID)
            let fallback = L10n.format("Subagent %@", String(threadID.prefix(8)))
            agents[threadID] = Agent(id: "codex:\(threadID)", kind: .codexThread(threadID),
                                     title: ConversationSubagent.name(asked: title) ?? fallback, model: model,
                                     status: .running, startedAt: startedAt)
        }
        for turn in turns {
            for item in turn.items {
                let startedAt = item.startedAt ?? turn.startedAt
                switch item.content {
                case let .collaboration(call):
                    if spawnTools.contains(call.tool) {
                        for id in call.receiverThreadIDs { add(id, title: call.prompt, model: call.model, startedAt: startedAt) }
                    }
                    for (id, value) in call.agentStates {
                        if let status = codexStatus(value["status"]?.stringValue) { agents[id]?.status = status }
                    }
                case let .subagentActivity(activity):
                    switch activity.kind {
                    case "started":
                        add(activity.agentThreadID, title: agentName(activity.agentPath), model: nil, startedAt: startedAt)
                        agents[activity.agentThreadID]?.status = .running
                    case "completed": agents[activity.agentThreadID]?.status = .completed
                    case "interrupted": agents[activity.agentThreadID]?.status = .stopped
                    default: break
                    }
                default:
                    break
                }
            }
        }
        let parentIsWorking = state?.activeTurnID != nil
        return order.compactMap { id in
            guard var agent = agents[id] else { return nil }
            if agent.status == .running, !parentIsWorking { agent.status = .idle }
            return agent
        }
    }

    static let spawnTools: Set<String> = ["spawnAgent", "spawn_agent"]

    static func agentName(_ path: String) -> String? {
        path.split(separator: "/").last.map(String.init).flatMap { $0.isEmpty ? nil : $0 }
    }

    final class Calls {
        struct Call: Equatable {
            var agentID: UUID?
            var prompt: String
            var harness: HarnessKind?
            var model: String?
        }

        private var kept: [UUID: (input: String?, output: String?, call: Call?)] = [:]
        private(set) var inputsRead = 0

        init() {}

        func calls(in entries: [TranscriptEntry]) -> [(entry: TranscriptEntry, activity: HarnessActivity,
                                                         state: TranscriptActivityState, call: Call)] {
            var found: [(entry: TranscriptEntry, activity: HarnessActivity, state: TranscriptActivityState, call: Call)] = []
            var seen = 0
            for entry in entries {
                guard case let .activity(activity, state) = entry.content,
                      ConversationAgentRunProjection.isRunAgentCall(activity) else { continue }
                seen += 1
                if let call = call(activity, in: entry.id) { found.append((entry, activity, state, call)) }
            }
            if kept.count > seen {
                let ids = Set(entries.lazy.map(\.id))
                kept = kept.filter { ids.contains($0.key) }
            }
            return found
        }

        private func call(_ activity: HarnessActivity, in entryID: UUID) -> Call? {
            if let known = kept[entryID], known.input == activity.input, known.output == activity.output {
                return known.call
            }
            inputsRead += 1
            let arguments = ConversationAgentRunProjection.arguments(in: activity.input)
            var call: Call?
            if let prompt = arguments?["prompt"]?.stringValue, !prompt.isEmpty {
                call = Call(agentID: ConversationAgentRunProjection.agentID(inResult: activity.output).flatMap(UUID.init(uuidString:)),
                            prompt: prompt,
                            harness: arguments?["harness"]?.stringValue.map(ConversationAgentRunProjection.harness(named:)),
                            model: arguments?["model"]?.stringValue)
            }
            kept[entryID] = (activity.input, activity.output, call)
            return call
        }
    }

    private static func yardletAgents(harness: HarnessKind, entries: [TranscriptEntry], codexState: CodexTaskState?,
                                      runs: [Run], read: Calls) -> [Agent] {
        struct Call {
            var id: String
            var agentID: UUID?
            var prompt: String
            var harness: HarnessKind?
            var model: String?
            var phase: Agent.Status
            var startedAt: Date?
        }
        var calls: [Call] = []
        for (entry, activity, state, asked) in read.calls(in: entries) {
            let status: Agent.Status = switch state {
            case .running: .running
            case .completed: .completed
            case .failed: .failed
            case .stopped: .stopped
            }
            let call = Call(id: activity.id, agentID: asked.agentID, prompt: asked.prompt, harness: asked.harness,
                            model: asked.model, phase: status, startedAt: entry.recordedAt)
            if let index = calls.lastIndex(where: { $0.id == call.id }),
               calls[index].phase == .running {
                calls[index].agentID = call.agentID ?? calls[index].agentID
                calls[index].phase = status
            } else {
                calls.append(call)
            }
        }
        for turn in codexState?.thread?.turns ?? [] {
            for item in turn.items {
                guard case let .mcpToolCall(tool) = item.content,
                      let subagent = ConversationAgentRunProjection.subagent(from: tool),
                      case let .yardletAgent(agentID, prompt)? = subagent.routes.first else { continue }
                let status: Agent.Status = switch tool.status {
                case "inProgress": turn.status == .inProgress ? .running : .stopped
                case "failed": .failed
                default: tool.errorMessage == nil ? .completed : .failed
                }
                calls.append(Call(id: "\(turn.id):\(item.id)", agentID: agentID.flatMap(UUID.init(uuidString:)), prompt: prompt,
                                  harness: tool.arguments["harness"]?.stringValue.map(HarnessKind.init(rawValue:)),
                                  model: tool.arguments["model"]?.stringValue, phase: status,
                                  startedAt: item.startedAt ?? turn.startedAt))
            }
        }

        var unmatched = runs
        var matched = calls.map { call in
            call.agentID.flatMap { id in unmatched.firstIndex { $0.id == id }.map { unmatched.remove(at: $0) } }
        }
        let unnamed = calls.indices.filter { calls[$0].agentID == nil }
        for index in unnamed.filter({ calls[$0].phase != .failed }) + unnamed.filter({ calls[$0].phase == .failed }) {
            matched[index] = unmatched.firstIndex { $0.prompt == calls[index].prompt }.map { unmatched.remove(at: $0) }
        }
        var agents = zip(calls, matched).map { call, run in
            agent(harness: harness, run: run, call: (call.id, call.agentID, call.prompt, call.harness, call.model,
                                                     call.phase, call.startedAt))
        }
        for run in unmatched {
            agents.append(agent(harness: harness, run: run, call: nil))
        }
        return agents
    }

    private static func agent(
        harness: HarnessKind, run: Run?,
        call: (id: String, agentID: UUID?, prompt: String, harness: HarnessKind?, model: String?, phase: Agent.Status, startedAt: Date?)?
    ) -> Agent {
        let agentID = run?.id ?? call?.agentID
        let prompt = run?.prompt ?? call?.prompt ?? ""
        let agentHarness = run?.harness ?? call?.harness
        let model = run?.model ?? call?.model
        let status: Agent.Status = if let run {
            switch run.state {
            case .queued: .pending
            case .starting, .running: .running
            case .waitingForApproval: .waiting
            case .completed: .completed
            case .failed: .failed
            case .stopped, .interrupted: .stopped
            }
        } else {
            call?.phase ?? .completed
        }
        let requests = run?.requests ?? []
        return Agent(id: agentID.map { "agent:\($0.uuidString)" } ?? "agent-call:\(call?.id ?? "")",
                     kind: .yardletAgent(agentID: agentID, prompt: prompt),
                     title: ConversationSubagent.name(asked: prompt) ?? AgentRun.label(harness: agentHarness, model: model),
                     harnessLabel: AgentRun.harnessLabel(harness: agentHarness ?? harness, model: model),
                     harness: agentHarness ?? harness,
                     model: model, status: status,
                     startedAt: run?.startedAt ?? call?.startedAt,
                     canStop: run != nil && status.isUnderWay, requests: requests,
                     waitingFor: Wait(requests: requests).kind)
    }
}

extension HarnessSubtaskReference {
    var isAgent: Bool {
        hasConversation || ["remote_agent", "in_process_teammate"].contains(taskType ?? "")
    }
}
