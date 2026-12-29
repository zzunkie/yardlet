import Foundation

enum ConversationActivityProjection {
    static let claudeShellTools: Set<String> = ["Bash", "PowerShell"]

    static func kind(
        _ activity: HarnessActivity,
        harness: HarnessKind,
        phase: ConversationItemPhase,
        isApproved: Bool
    ) -> ConversationItemKind {
        if harness == .claudeCode, let command = claudeShellCommand(activity, phase: phase, isApproved: isApproved) {
            return .command(command)
        }
        if let subtask = activity.subtask {
            return .subagent(ConversationSubagent(
                title: activity.title, status: nil, detail: legacyDetail(activity),
                routes: [.harnessSubtask(subtask, activityID: activity.id)], isApproved: isApproved,
                kind: activity.kind, input: activity.input, output: activity.output,
                isBackground: activity.isBackground == true, model: subtask.model
            ))
        }
        if activity.diff != nil {
            return .fileChange(ConversationFileChange(
                rows: activity.diffs.map { ConversationFileChangeProjection.row(for: $0, phase: phase, workspaceURL: nil) },
                handoffs: [],
                errorMessage: phase == .failed ? activity.output : nil,
                isApproved: isApproved,
                placesRowsInWorkspace: true
            ))
        }
        if phase == .completed, let suggestion = ConversationTaskSuggestionProjection.suggestion(from: activity) {
            return .taskSuggestion(suggestion)
        }
        if phase == .completed, let creation = ConversationScheduleProjection.creation(from: activity) {
            return .scheduleCreated(creation)
        }
        if phase == .completed, let change = ConversationSettingProjection.change(from: activity) {
            return .settingChanged(change)
        }
        if let run = ConversationAgentRunProjection.subagent(from: activity, phase: phase, isApproved: isApproved) {
            return .subagent(run)
        }
        let allowsBarePrefix = activity.kind.isEmpty || activity.kind.lowercased() == "other"
        let connector = ConnectorToolLabels.shared.label(forHarnessTool: activity.kind)
            ?? ConnectorToolLabels.shared.label(forHarnessTool: activity.title,
                                                allowsBareServerPrefix: allowsBarePrefix)
        let widget = phase == .completed && connector == nil ? ConversationWidget.of(activity) : nil
        return .tool(ConversationTool(
            kind: .activity(activity.kind), name: activity.title, input: activity.input,
            output: activity.output, isBackground: activity.isBackground == true, isApproved: isApproved,
            detail: legacyDetail(activity), images: widget == nil ? activity.images ?? [] : [],
            connector: connector?.label,
            view: phase == .completed ? connector.flatMap { connector in
                ConversationConnectorView.of(tool: connector.name, label: connector.label,
                                             arguments: MCPAppArguments.parse(activity.input),
                                             harnessResult: ConversationConnectorView.textResult(activity.output))
            } : nil,
            widget: widget
        ))
    }

    private static func claudeShellCommand(
        _ activity: HarnessActivity, phase: ConversationItemPhase, isApproved: Bool
    ) -> ConversationCommand? {
        let isShellCall = claudeShellTools.contains(activity.kind)
        guard isShellCall || activity.subtask?.taskType == "local_bash" else { return nil }
        return ConversationCommand(
            command: activity.detail ?? (isShellCall ? activity.input ?? activity.title : ""),
            workingDirectory: nil,
            status: statusWord(phase),
            output: activity.output,
            exitCode: nil,
            durationMilliseconds: nil,
            liveOutputHeadByteCount: nil,
            isApproved: isApproved,
            isBackground: activity.isBackground == true,
            description: isShellCall
                ? ClaudeToolArguments(tool: activity.kind, input: activity.input, lead: activity.detail)["description"]
                : activity.title,
            task: activity.subtask.map { ConversationCommandTask(activityID: activity.id, reference: $0) },
            shell: activity.kind == "PowerShell" ? .powerShell : .bash
        )
    }

    static func copyDetails(_ activity: HarnessActivity) -> String? {
        let parts = copiedParts(activity)
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    static func hasCopyDetails(_ activity: HarnessActivity) -> Bool { !copiedParts(activity).isEmpty }

    private static func copiedParts(_ activity: HarnessActivity) -> [String] {
        [activity.title, activity.input ?? activity.detail, activity.output, activity.diff?.path]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
    }

    private static func legacyDetail(_ activity: HarnessActivity) -> String? {
        activity.hasSeparatedContent ? nil : activity.detail
    }

    private static func statusWord(_ phase: ConversationItemPhase) -> String {
        switch phase {
        case .running: "inProgress"
        case .completed: "completed"
        case .failed: "failed"
        case .stopped: "interrupted"
        }
    }
}
