import Foundation
import WinUI

@MainActor
struct TaskDetailPanes {
    let model: AppModel
    let controls: TaskAgentControls
    let answer: @MainActor (ConversationRequest, ConversationRequestResponse, SessionRecord) -> Void

    func make(_ detail: TaskSideDetail, in id: SessionRecord.ID,
              onClose: @escaping @MainActor () -> Void) -> (any TaskSideDetailPane)? {
        guard let session = Self.session(id, in: model) else { return nil }
        switch detail {
        case let .subtask(activityID, title): return subtask(activityID, title: title, session: session, onClose: onClose)
        case let .panel(.agentRun(runID, title)): return agentRun(runID, title: title, session: session, onClose: onClose)
        case let .panel(.codexThread(threadID, title)):
            return codexThread(threadID, title: title, session: session, onClose: onClose)
        case let .panel(.antigravitySubagent(conversationID, title)):
            return antigravity(conversationID, title: title, session: session, onClose: onClose)
        case let .panel(.claudeTaskOutput(activityID, title)):
            return taskOutput(activityID, title: title, session: session, onClose: onClose)
        case let .panel(.codexTerminal(processID, itemID, title)):
            return terminal(processID, itemID: itemID, title: title, session: session, onClose: onClose)
        }
    }

    private static func session(_ id: SessionRecord.ID, in model: AppModel) -> SessionRecord? {
        model.store.sessions.first { $0.id == id }
    }

    private static func activity(_ activityID: String, of id: SessionRecord.ID,
                                 in model: AppModel) -> (activity: HarnessActivity, isRunning: Bool)? {
        for entry in model.transcript(for: id).railEntries.reversed() {
            if case let .activity(activity, state) = entry.content, activity.id == activityID {
                return (activity, state == .running)
            }
        }
        return nil
    }

    private static func gone() -> HarnessAdapterError {
        .capabilityUnavailable(L10n.string("This task is no longer available."))
    }

    private func subtask(_ activityID: String, title: String, session: SessionRecord,
                         onClose: @escaping @MainActor () -> Void) -> ChildConversationPane {
        let model = model, id = session.id
        return ChildConversationPane(
            id: "\(id)|\(activityID)", title: title, workspaceURL: session.workspaceURL,
            source: .saved(
                changes: {
                    let found = Self.activity(activityID, of: id, in: model)
                    return "\(found?.isRunning == true)|\(found?.activity.subtask?.agentID ?? "")"
                },
                read: {
                    guard let session = Self.session(id, in: model) else { throw Self.gone() }
                    let transcript = try await model.readClaudeSubtask(activityID: activityID, from: session)
                    let isRunning = Self.activity(activityID, of: id, in: model)?.isRunning == true
                    return .init(presentation: TranscriptConversationProjection.presentation(
                        from: transcript.entries, harness: session.harness, status: isRunning ? .running : .ready,
                        latestTurnIsComplete: !isRunning), isTruncated: transcript.isTruncated)
                }),
            onClose: onClose)
    }

    static func remoteSubtask(_ activityID: String, title: String, taskID: String, model: RemoteHostModel,
                              onClose: @escaping @MainActor () -> Void) -> ChildConversationPane {
        ChildConversationPane(
            id: "\(taskID)|\(activityID)", title: title, workspaceURL: nil,
            source: .saved(
                changes: {
                    let turns = model.conversations[taskID]?.presentation.turns ?? []
                    for item in turns.reversed().lazy.flatMap({ $0.work.reversed() }) {
                        if case let .subagent(subagent) = item.kind, subagent.routes.contains(where: {
                            if case .harnessSubtask(_, activityID) = $0 { true } else { false }
                        }) { return "\(item.phase)" }
                    }
                    return ""
                },
                read: {
                    let (presentation, isTruncated) = try await model.readSubtask(taskID: taskID, activityID: activityID)
                    return .init(presentation: presentation, isTruncated: isTruncated)
                }),
            onClose: onClose)
    }

    private func agentRun(_ runID: UUID, title: String, session: SessionRecord,
                          onClose: @escaping @MainActor () -> Void) -> ChildConversationPane {
        let model = model, id = session.id, answer = answer
        let kept = model.sessionTools.run(runID) == nil ? model.keptAgentRun(runID, hostTaskID: id) : nil
        let pane = ChildConversationPane(
            id: runID.uuidString, title: title, workspaceURL: session.workspaceURL,
            source: .live {
                if let run = model.sessionTools.run(runID) {
                    let stop: @MainActor () -> Void = { Task { await model.stopAgentRun(run) } }
                    return .init(presentation: run.presentation(), stop: run.state.isFinished ? nil : stop)
                }
                guard let kept, !kept.entries.isEmpty else {
                    return .init(missing: L10n.string("This subagent's conversation was not kept."))
                }
                return .init(presentation: TranscriptConversationProjection.presentation(
                    from: kept.entries, harness: HarnessKind(rawValue: kept.harness), status: .ready,
                    latestTurnIsComplete: kept.state == "completed"))
            },
            onClose: onClose)
        pane.timeline.respond = { request, response in
            if let session = Self.session(id, in: model) { answer(request, response, session) }
        }
        return pane
    }

    private func codexThread(_ threadID: String, title: String, session: SessionRecord,
                             onClose: @escaping @MainActor () -> Void) -> ChildConversationPane {
        let model = model, id = session.id, folder = session.workspaceURL
        return ChildConversationPane(
            id: threadID, title: title, workspaceURL: folder,
            source: .saved(
                changes: {
                    let state = model.codexRailStateBySessionID[id]
                    return "\(state?.activeTurnID ?? "")|\(state?.thread?.turns.last?.items.count ?? 0)"
                },
                read: {
                    guard let session = Self.session(id, in: model) else { throw Self.gone() }
                    let state = try await model.readCodexChildThread(threadID, of: session)
                    return .init(presentation: CodexConversationProjection.presentation(state, workspaceURL: folder,
                                                                                       historySelection: nil))
                }),
            onClose: onClose)
    }

    private func antigravity(_ conversationID: String, title: String, session: SessionRecord,
                             onClose: @escaping @MainActor () -> Void) -> ChildConversationPane {
        let model = model, id = session.id
        return ChildConversationPane(
            id: conversationID, title: title, workspaceURL: session.workspaceURL,
            source: .saved(
                changes: { Self.session(id, in: model).map { "\($0.status)|\($0.completionState)" } ?? "" },
                read: {
                    guard let session = Self.session(id, in: model) else { throw Self.gone() }
                    let transcript = try await model.readAntigravitySubagent(conversationID, of: session)
                    return .init(presentation: TranscriptConversationProjection.presentation(
                        from: transcript.entries, harness: session.harness, status: .ready, latestTurnIsComplete: true))
                }),
            onClose: onClose)
    }

    private func taskOutput(_ activityID: String, title: String, session: SessionRecord,
                            onClose: @escaping @MainActor () -> Void) -> TaskOutputPane {
        let model = model, id = session.id
        return TaskOutputPane(
            title: title, isRunning: { Self.activity(activityID, of: id, in: model)?.isRunning == true },
            read: {
                guard let session = Self.session(id, in: model),
                      let activity = Self.activity(activityID, of: id, in: model)?.activity else { return nil }
                if let output = await model.readClaudeTaskOutput(activity, of: session) {
                    return (output.text, output.isTruncated)
                }
                return activity.output.map { ($0, false) }
            },
            onClose: onClose)
    }

    private func terminal(_ processID: String, itemID: String, title: String, session: SessionRecord,
                          onClose: @escaping @MainActor () -> Void) -> TaskOutputPane {
        let model = model, controls = controls, id = session.id
        return TaskOutputPane(
            title: title.isEmpty ? L10n.string("Background terminal") : title,
            isRunning: { !controls.state(in: id.uuidString).stopping.contains(processID) },
            read: {
                for turn in (model.codexRailStateBySessionID[id]?.thread?.turns ?? []).reversed() {
                    for item in turn.items where item.id == itemID {
                        if case let .commandExecution(command) = item.content { return (command.aggregatedOutput ?? "", false) }
                    }
                }
                return ("", false)
            },
            onClose: onClose)
    }
}
