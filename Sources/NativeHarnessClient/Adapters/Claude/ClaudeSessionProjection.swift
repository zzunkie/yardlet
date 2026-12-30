import Foundation

struct ClaudeSessionProjection: Sendable {
    private struct TaskState: Sendable {
        var activity: HarnessActivity
        var terminal = false
        var foregroundTurnEnded = false
    }

    private var activities: [String: HarnessActivity] = [:]
    private var toolInputs: [String: (name: String, input: JSONValue)] = [:]
    private var tasks: [String: TaskState] = [:]
    private var taskOrder: [String] = []
    private var hiddenTaskIDs: Set<String> = []
    private var shownSubagentTaskIDs: Set<String> = []
    private var agentModels: [String: String] = [:]
    private var taskList = ClaudeTaskListProjection()
    private let projector = ClaudeEventProjector()
    private var isCompacting = false
    private var latestRateLimit: HarnessRateLimit?
    private var rejectedThisTurn = false
    private var turnLimit: HarnessRateLimit?
    private var heldErrorNotice: String?
    private var reportedBillingRefusal = false
    var hasLiveTasks: Bool { tasks.values.contains { !$0.terminal } }
    var rateLimitStatus: HarnessRateLimit.Status? { latestRateLimit?.status }

    static func errorNotice(in frame: JSONValue) -> String? {
        guard frame["type"]?.stringValue == "assistant", let category = frame["error"]?.stringValue,
              category != "rate_limit" else { return nil }
        let words = assistantText(frame)
        return words.isEmpty ? nil : words
    }

    mutating func payloads(from frame: JSONValue) -> [HarnessEventPayload] {
        guard frame["parent_tool_use_id"]?.stringValue?.isEmpty != false else { return [] }
        var shown: [HarnessEventPayload] = []
        let type = frame["type"]?.stringValue
        if let held = heldErrorNotice, ["assistant", "user", "stream_event", "result"].contains(type) {
            heldErrorNotice = nil
            let repeated = type == "result" && frame["is_error"]?.boolValue == true
                && frame["result"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                    == held.trimmingCharacters(in: .whitespacesAndNewlines)
            if !repeated { shown.append(.assistantMessageCompleted(held)) }
        }
        if type == "assistant", frame["error"]?.stringValue != nil {
            let message = Self.assistantText(frame)
            if ProviderSignIn.needsSubscriptionPayment(message, harness: .claudeCode) {
                if !reportedBillingRefusal { shown.append(.error(message: message, recoverable: true)) }
                reportedBillingRefusal = true
                return shown
            }
        }
        if let notice = Self.errorNotice(in: frame) {
            heldErrorNotice = notice
            return shown
        }
        return shown + projectedPayloads(from: frame)
    }

    private mutating func projectedPayloads(from frame: JSONValue) -> [HarnessEventPayload] {
        if frame["type"]?.stringValue == "rate_limit_event" {
            return rateLimitPayloads(from: frame)
        }
        if frame["type"]?.stringValue == "prompt_suggestion" {
            return ClaudeProtocol.promptSuggestion(in: frame).map { [.nextMessageSuggestion($0)] } ?? []
        }
        if frame["type"]?.stringValue == "system" {
            switch frame["subtype"]?.stringValue {
            case "local_command_output":
                return projector.payloads(from: frame)
            case "status":
                return compactionStatusPayloads(from: frame)
            case "compact_boundary":
                isCompacting = false
                return [.contextCompaction(ClaudeEventProjector.compactionBoundary(from: frame))]
            case "api_retry":
                return ClaudeEventProjector.retry(from: frame).map { [.providerRetrying($0)] } ?? []
            default:
                return taskPayloads(from: frame)
            }
        }
        if frame["type"]?.stringValue == "assistant", frame["error"]?.stringValue == "rate_limit" {
            return [.usageLimitReached(stoppedTurn(message: Self.assistantText(frame), in: frame))]
        }

        if frame["type"]?.stringValue == "assistant" {
            if ClaudeLocalCommand.isFailedCompaction(run: frame["local_command_run"], outcome: frame["local_command_outcome"]) {
                isCompacting = false
                return [.contextCompaction(ClaudeLocalCommand.failedCompaction(
                    reason: Self.assistantText(frame), id: frame["uuid"]?.stringValue))]
            }
            for block in frame["message"]?["content"]?.arrayValue ?? [] {
                guard block["type"]?.stringValue == "tool_use",
                      let id = block["id"]?.stringValue,
                      let name = block["name"]?.stringValue else { continue }
                toolInputs[id] = (name, block["input"] ?? .object([:]))
                if ["Agent", "Task"].contains(name), let model = block["input"]?["model"]?.stringValue, !model.isEmpty {
                    agentModels[id] = model
                }
            }
        }
        correlateAgentResult(frame)

        let started = taskOrder.reduce(into: activities) { known, id in
            if let activity = tasks[id]?.activity, known[activity.id] == nil { known[activity.id] = activity }
        }
        var result: [HarnessEventPayload] = []
        for payload in projector.payloads(from: frame, activities: started) {
            switch payload {
            case let .activityStarted(activity):
                if let taskID = taskOrder.first(where: { tasks[$0]?.activity.id == activity.id }),
                   tasks[taskID]?.terminal == true {
                    continue
                }
                var started = activity
                if let tool = toolInputs[activity.id], ["Agent", "Task"].contains(tool.name),
                   let description = tool.input["description"]?.stringValue {
                    started = replacing(activity, title: description)
                }
                if let previous = activities[started.id] {
                    started = TranscriptBuilder.merging(started, with: previous)
                }
                activities[started.id] = started
                result.append(.activityStarted(started))

            case let .activityCompleted(activity):
                let taskID = taskOrder.first { tasks[$0]?.activity.id == activity.id }
                let previous = activities[activity.id] ?? taskID.flatMap { tasks[$0]?.activity }
                var completed = previous.map { TranscriptBuilder.merging($0, with: activity) } ?? activity
                if let report = agentReport(in: frame, for: completed) { completed.output = report }
                if let applied = appliedFileChange(in: frame, for: completed) { completed.diff = applied }
                if let returned = typedOutput(in: frame, for: completed) { completed.output = returned }
                if let tool = toolInputs[completed.id], tool.name == ClaudeAnswerableTool.askUserQuestion,
                   var answered = ClaudeProtocol.answeredQuestions(
                       input: tool.input, result: typedResult(in: frame, for: completed.id)) {
                    answered.answeredAt = frame["timestamp"]?.stringValue.flatMap(ClaudeSubagentTranscriptReader.timestamp)
                        ?? Date()
                    completed.answeredQuestions = answered
                }
                if let taskID, var task = tasks[taskID] {
                    if task.terminal {
                        completed.outcome = task.activity.outcome ?? completed.outcome
                        completed.output = task.activity.output ?? completed.output
                    }
                    if !task.terminal && completed.isBackground == true && completed.outcome == nil {
                        task.activity = completed
                        tasks[taskID] = task
                        activities[completed.id] = completed
                        result.append(.activityUpdated(completed))
                    } else {
                        task.activity = completed
                        task.terminal = true
                        tasks[taskID] = task
                        activities.removeValue(forKey: completed.id)
                        result.append(.activityCompleted(completed))
                    }
                } else {
                    activities.removeValue(forKey: completed.id)
                    result.append(.activityCompleted(completed))
                }
                if completed.outcome == nil, let tool = toolInputs.removeValue(forKey: completed.id) {
                    if let plan = taskList.completedTool(
                        name: tool.name, input: tool.input,
                        result: typedResult(in: frame, for: completed.id)
                    ) {
                        result.append(.planUpdated(plan))
                    }
                } else {
                    toolInputs.removeValue(forKey: completed.id)
                }

            case let .error(message, _, _) where frame["type"]?.stringValue == "result":
                if reportedBillingRefusal { continue }
                if ProviderSignIn.needsSubscriptionPayment(message, harness: .claudeCode) {
                    result.append(payload)
                    continue
                }
                if turnLimit != nil { continue }
                if rejectedThisTurn {
                    result.append(.usageLimitReached(stoppedTurn(message: frame["result"]?.stringValue, in: frame)))
                } else {
                    result.append(payload)
                }

            default:
                result.append(payload)
            }
        }

        if frame["type"]?.stringValue == "result" {
            isCompacting = false
            rejectedThisTurn = false
            reportedBillingRefusal = false
            turnLimit = nil
            for id in taskOrder {
                guard var task = tasks[id], !task.terminal,
                      task.activity.isBackground != true else { continue }
                task.foregroundTurnEnded = true
                task.activity.outcome = .stopped
                tasks[id] = task
            }
            activities = activities.filter { $0.value.isBackground == true }
            toolInputs.removeAll()
        }
        trimTerminalTasks()
        return result
    }

    mutating func processEnded() -> [HarnessEventPayload] {
        var result: [HarnessEventPayload] = heldErrorNotice.map { [.assistantMessageCompleted($0)] } ?? []
        heldErrorNotice = nil
        for id in taskOrder {
            guard var task = tasks[id], !task.terminal, task.activity.isBackground == true,
                  task.activity.subtask?.isSubagentWork != true || shownSubagentTaskIDs.contains(id) else { continue }
            task.terminal = true
            task.activity.outcome = .stopped
            tasks[id] = task
            activities.removeValue(forKey: task.activity.id)
            shownSubagentTaskIDs.remove(id)
            result.append(.activityCompleted(task.activity))
        }
        return result
    }

    mutating func processStopped() -> [HarnessEventPayload] {
        var result = processEnded()
        if isCompacting { result.append(.contextCompaction(HarnessContextCompaction(phase: .failed))) }
        isCompacting = false
        for var activity in activities.values.sorted(by: { $0.id < $1.id }) where activity.isBackground != true {
            activity.outcome = .stopped
            activities.removeValue(forKey: activity.id)
            result.append(.activityCompleted(activity))
        }
        return result
    }

    private mutating func rateLimitPayloads(from frame: JSONValue) -> [HarnessEventPayload] {
        guard let limit = ClaudeEventProjector.rateLimit(from: frame["rate_limit_info"]) else { return [] }
        latestRateLimit = limit
        var payloads: [HarnessEventPayload] = [.rateLimitUpdated(limit)]
        guard limit.status == .rejected, !limit.isUsingOverage else { return payloads }
        rejectedThisTurn = true
        if let shown = turnLimit {
            payloads.append(.usageLimitReached(stoppedTurn(message: shown.message)))
        }
        return payloads
    }

    private mutating func stoppedTurn(message: String?, in frame: JSONValue? = nil) -> HarnessRateLimit {
        var limit = latestRateLimit.flatMap { $0.status == .rejected ? $0 : nil }
            ?? HarnessRateLimit(status: .rejected)
        let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        limit.message = trimmed.isEmpty ? turnLimit?.message : trimmed
        if limit.resetsAt == nil, let words = limit.message, let named = ClaudeEventProjector.rateLimit(inMessage: words,
            writtenAt: frame?["timestamp"]?.stringValue.flatMap(ClaudeSubagentTranscriptReader.timestamp) ?? Date()) {
            limit.window = limit.window ?? named.window
            limit.model = limit.model ?? named.model
            limit.resetsAt = named.resetsAt
        }
        turnLimit = limit
        return limit
    }

    private static func assistantText(_ frame: JSONValue) -> String {
        (frame["message"]?["content"]?.arrayValue ?? []).compactMap { block in
            block["type"]?.stringValue == "text" ? block["text"]?.stringValue : nil
        }.joined()
    }

    private mutating func compactionStatusPayloads(from frame: JSONValue) -> [HarnessEventPayload] {
        if let outcome = frame["compact_result"]?.stringValue {
            isCompacting = false
            return [.contextCompaction(HarnessContextCompaction(
                phase: outcome == "failed" ? .failed : .completed,
                message: frame["compact_error"]?.stringValue
            ))]
        }
        guard frame["status"]?.stringValue == "compacting", !isCompacting else { return [] }
        isCompacting = true
        return [.contextCompaction(HarnessContextCompaction(phase: .started))]
    }

    private mutating func taskPayloads(from frame: JSONValue) -> [HarnessEventPayload] {
        guard let subtype = frame["subtype"]?.stringValue,
              ["task_started", "task_progress", "task_updated", "task_notification"].contains(subtype),
              let id = frame["task_id"]?.stringValue else { return [] }
        if frame["skip_transcript"]?.boolValue == true || frame["ambient"]?.boolValue == true {
            hiddenTaskIDs.insert(id)
        }
        if hiddenTaskIDs.contains(id) {
            if subtype == "task_notification" || terminalStatus(frame["patch"]?["status"]?.stringValue) {
                hiddenTaskIDs.remove(id)
            }
            return []
        }
        let payloads = sessionTaskPayloads(subtype: subtype, id: id, frame: frame)
        guard let task = tasks[id], task.activity.subtask?.isSubagentWork == true else { return payloads }
        if shownSubagentTaskIDs.contains(id) {
            if task.terminal { shownSubagentTaskIDs.remove(id) }
            return payloads
        }
        guard !task.terminal, task.activity.isBackground == true else { return [] }
        shownSubagentTaskIDs.insert(id)
        return [.activityStarted(task.activity)]
    }

    private mutating func sessionTaskPayloads(subtype: String, id: String, frame: JSONValue) -> [HarnessEventPayload] {
        var task = tasks[id]
        if subtype == "task_started" {
            guard task?.terminal != true else { return [] }
            let toolID = frame["tool_use_id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            let previous = toolID.flatMap { activities[$0] }
            let parentTaskID = frame["parent_task_id"]?.stringValue
            let isSubagentWork = frame["owned_by_subagent"]?.boolValue == true
                || (frame["spawn_depth"]?.integerValue ?? 1) > 1 || parentTaskID != nil
            let activity = HarnessActivity(
                id: toolID ?? "claude-task:\(id)",
                kind: previous?.kind ?? (frame["task_type"]?.stringValue == "local_agent" ? "Agent" : "Task"),
                title: frame["description"]?.stringValue ?? previous?.title ?? "Task",
                detail: previous?.detail,
                input: previous?.input ?? frame["prompt"]?.stringValue,
                output: previous?.output,
                isBackground: frame["is_backgrounded"]?.boolValue ?? previous?.isBackground,
                subtask: HarnessSubtaskReference(
                    taskID: id,
                    agentID: frame["agent_id"]?.stringValue ?? previous?.subtask?.agentID,
                    toolUseID: toolID ?? previous?.subtask?.toolUseID,
                    taskType: frame["task_type"]?.stringValue ?? previous?.subtask?.taskType
                        ?? toolID.flatMap { toolInputs[$0] }.flatMap {
                            ["Agent", "Task"].contains($0.name) ? "local_agent" : nil
                        },
                    ownedBySubagent: isSubagentWork ? true : nil,
                    parentTaskID: parentTaskID,
                    model: previous?.subtask?.model ?? toolID.flatMap { agentModels[$0] }
                )
            )
            task = TaskState(activity: activity)
            if tasks[id] == nil { taskOrder.append(id) }
        }
        guard var task else { return [] }
        if let toolID = frame["tool_use_id"]?.stringValue, !toolID.isEmpty {
            task.activity.subtask?.toolUseID = toolID
        }
        let wasStarted = tasks[id] != nil || activities[task.activity.id] != nil
        let status = subtype == "task_notification"
            ? frame["status"]?.stringValue : frame["patch"]?["status"]?.stringValue
        let isTerminal = terminalStatus(status)
        guard !task.terminal || isTerminal else { return [] }

        if let background = frame["patch"]?["is_backgrounded"]?.boolValue {
            task.activity.isBackground = background
        }
        guard !task.foregroundTurnEnded || task.activity.isBackground == true || isTerminal else {
            return []
        }
        if !isTerminal { task.activity.outcome = nil }
        if let title = frame["patch"]?["description"]?.stringValue {
            task.activity = replacing(task.activity, title: title)
        }
        if let output = taskOutput(frame) { task.activity.output = output }
        if isTerminal {
            task.terminal = true
            task.activity.outcome = switch status {
            case "failed": .failed
            case "stopped", "killed": .stopped
            default: nil
            }
            activities.removeValue(forKey: task.activity.id)
        } else {
            activities[task.activity.id] = task.activity
        }
        tasks[id] = task
        trimTerminalTasks()
        if isTerminal { return [.activityCompleted(task.activity)] }
        return [wasStarted ? .activityUpdated(task.activity) : .activityStarted(task.activity)]
    }

    private func terminalStatus(_ status: String?) -> Bool {
        status.map { ["completed", "failed", "stopped", "killed"].contains($0) } ?? false
    }

    private func taskOutput(_ frame: JSONValue) -> String? {
        var lines: [String] = []
        if let summary = frame["summary"]?.stringValue ?? frame["patch"]?["error"]?.stringValue,
           !summary.isEmpty { lines.append(summary) }
        if let tool = frame["last_tool_name"]?.stringValue { lines.append(tool) }
        if let usage = frame["usage"], let line = usageLine(
            tools: usage["tool_uses"], tokens: usage["total_tokens"], duration: usage["duration_ms"]
        ) { lines.append(line) }
        return lines.isEmpty ? nil : String(lines.joined(separator: "\n").prefix(16_384))
    }

    private func usageLine(tools: JSONValue?, tokens: JSONValue?, duration: JSONValue?) -> String? {
        guard let tools = tools?.integerValue, let tokens = tokens?.integerValue,
              let duration = duration?.integerValue,
              tools >= 0, tokens >= 0, duration >= 0 else { return nil }
        return L10n.format(
            "%@ tool uses · %@ tokens · %@ s", String(tools), String(tokens),
            String(format: "%.1f", Double(duration) / 1_000)
        )
    }

    private func typedResult(in frame: JSONValue, for toolUseID: String) -> JSONValue? {
        let results = (frame["message"]?["content"]?.arrayValue ?? []).filter {
            $0["type"]?.stringValue == "tool_result"
        }
        guard results.count == 1, results[0]["tool_use_id"]?.stringValue == toolUseID else { return nil }
        return frame["tool_use_result"]
    }

    private func agentReport(in frame: JSONValue, for activity: HarnessActivity) -> String? {
        guard ["Agent", "Task"].contains(activity.kind), activity.outcome == nil,
              let typed = typedResult(in: frame, for: activity.id),
              let report = typed["content"]?.contentText else { return nil }
        let totals = usageLine(
            tools: typed["totalToolUseCount"], tokens: typed["totalTokens"], duration: typed["totalDurationMs"]
        )
        return String(([report] + (totals.map { [$0] } ?? [])).joined(separator: "\n").prefix(16_384))
    }

    private func appliedFileChange(in frame: JSONValue, for activity: HarnessActivity) -> HarnessActivityDiff? {
        guard let diff = activity.diff, activity.outcome == nil,
              let typed = typedResult(in: frame, for: activity.id),
              let hunks = typed["structuredPatch"]?.arrayValue, !hunks.isEmpty else { return nil }
        var lines: [String] = []
        for hunk in hunks {
            guard let oldStart = hunk["oldStart"]?.integerValue, let oldLines = hunk["oldLines"]?.integerValue,
                  let newStart = hunk["newStart"]?.integerValue, let newLines = hunk["newLines"]?.integerValue,
                  let body = hunk["lines"]?.arrayValue else { return nil }
            lines.append("@@ -\(oldStart),\(oldLines) +\(newStart),\(newLines) @@")
            lines += body.compactMap(\.stringValue)
        }
        return HarnessActivityDiff(path: diff.path, unified: lines.joined(separator: "\n") + "\n")
    }

    private func typedOutput(in frame: JSONValue, for activity: HarnessActivity) -> String? {
        guard activity.outcome == nil, activity.output?.isEmpty != false,
              let typed = typedResult(in: frame, for: activity.id) else { return nil }
        let texts = [typed["file"]?["content"], typed["stdout"], typed["stderr"]].compactMap { $0?.stringValue }
            .filter { !$0.isEmpty }
        return texts.isEmpty ? nil : texts.joined(separator: "\n")
    }

    private func replacing(_ activity: HarnessActivity, title: String) -> HarnessActivity {
        HarnessActivity(
            id: activity.id, kind: activity.kind, title: title, detail: activity.detail,
            outcome: activity.outcome, input: activity.input, output: activity.output,
            diff: activity.diff, isBackground: activity.isBackground, subtask: activity.subtask
        )
    }

    func activeTaskID(for activityID: String) -> String? {
        taskOrder.first { id in
            guard let task = tasks[id] else { return false }
            return task.activity.id == activityID && !task.terminal
                && (!task.foregroundTurnEnded || task.activity.isBackground == true)
        }
    }

    func foregroundToolUseID(for activityID: String) -> String? {
        taskOrder.lazy.compactMap { id -> String? in
            guard let task = self.tasks[id], task.activity.id == activityID, !task.terminal,
                  !task.foregroundTurnEnded, task.activity.isBackground != true else { return nil }
            return task.activity.subtask?.toolUseID.flatMap { $0.isEmpty ? nil : $0 }
        }.first
    }

    private mutating func correlateAgentResult(_ frame: JSONValue) {
        guard frame["type"]?.stringValue == "user",
              let block = frame["message"]?["content"]?.arrayValue?.first(where: {
                  $0["type"]?.stringValue == "tool_result"
              }),
              block["is_error"]?.boolValue != true,
              let id = block["tool_use_id"]?.stringValue,
              let typed = typedResult(in: frame, for: id) else { return }
        let agentID = typed["agentId"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let model = typed["resolvedModel"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        guard agentID != nil || model != nil else { return }
        if let model { agentModels[id] = model }
        let taskIDs = taskOrder.filter { tasks[$0]?.activity.id == id }
        guard let activity = activities[id] ?? taskIDs.first.flatMap({ tasks[$0]?.activity }),
              ["Agent", "Task"].contains(activity.kind) else { return }
        var reference = activity.subtask ?? HarnessSubtaskReference(toolUseID: id, taskType: "local_agent")
        if let agentID { reference.agentID = agentID }
        if let model { reference.model = model }
        activities[id]?.subtask = reference
        for taskID in taskIDs { tasks[taskID]?.activity.subtask = reference }
    }

    private mutating func trimTerminalTasks() {
        let terminalIDs = taskOrder.filter {
            guard let task = tasks[$0] else { return true }
            return task.terminal || (task.foregroundTurnEnded && task.activity.isBackground != true)
        }
        let expired = Set(terminalIDs.prefix(max(0, terminalIDs.count - 128)))
        for id in expired { tasks.removeValue(forKey: id) }
        taskOrder.removeAll { expired.contains($0) }
    }
}
