import Foundation
import WinUI

@MainActor
struct TaskDetailPanes {
    let model: AppModel
    let controls: TaskAgentControls
    let answer: @MainActor (ConversationRequest, ConversationRequestResponse, SessionRecord) -> Void

    func make(_ detail: TaskSideDetail, in id: SessionRecord.ID, links: ConversationLinks) -> (any TaskSideDetailPane)? {
        let links = links.ofSubagent
        guard let session = Self.session(id, in: model) else { return nil }
        switch detail {
        case let .subtask(activityID, _): return subtask(activityID, session: session, links: links)
        case let .panel(.agentRun(runID, _)): return agentRun(runID, session: session, links: links)
        case let .panel(.codexThread(threadID, _)):
            return codexThread(threadID, session: session, links: links)
        case let .panel(.antigravitySubagent(conversationID, _)):
            return antigravity(conversationID, session: session, links: links)
        case let .panel(.claudeTaskOutput(activityID, _)):
            return taskOutput(activityID, session: session)
        case let .panel(.codexTerminal(processID, itemID, _)):
            return terminal(processID, itemID: itemID, session: session)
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

    private static func projected(
        _ project: @escaping @Sendable () -> ConversationPresentation
    ) async -> ConversationPresentation? {
        guard !Task.isCancelled else { return nil }
        return await Task.detached(priority: .userInitiated, operation: project).value
    }

    private static func gone() -> HarnessAdapterError {
        .capabilityUnavailable(L10n.string("This task is no longer available."))
    }

    private func subtask(_ activityID: String, session: SessionRecord, links: ConversationLinks) -> ChildConversationPane {
        let model = model, id = session.id
        return ChildConversationPane(
            id: "\(id)|\(activityID)", workspaceURL: session.workspaceURL, links: links,
            source: .saved(
                changes: {
                    let found = Self.activity(activityID, of: id, in: model)
                    return "\(found?.isRunning == true)|\(found?.activity.subtask?.agentID ?? "")"
                },
                read: {
                    guard let session = Self.session(id, in: model) else { throw Self.gone() }
                    let transcript = try await model.readClaudeSubtask(activityID: activityID, from: session)
                    let isRunning = Self.activity(activityID, of: id, in: model)?.isRunning == true
                    let presentation = await Self.projected {
                        TranscriptConversationProjection.presentation(
                            from: transcript.entries, harness: session.harness, status: isRunning ? .running : .ready,
                            latestTurnIsComplete: !isRunning)
                    }
                    return .init(presentation: presentation, isTruncated: transcript.isTruncated)
                }))
    }

    static func remoteSubtask(_ activityID: String, taskID: String, model: RemoteHostModel,
                              links: ConversationLinks) -> ChildConversationPane {
        ChildConversationPane(
            id: "\(taskID)|\(activityID)", workspaceURL: nil, links: links.ofSubagent,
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
                }))
    }

    private func agentRun(_ runID: UUID, session: SessionRecord, links: ConversationLinks) -> ChildConversationPane {
        let model = model, id = session.id, answer = answer
        let page = AgentRunPage(runID, hostTaskID: id, center: model.sessionTools)
        let pane = ChildConversationPane(
            id: runID.uuidString, workspaceURL: session.workspaceURL, links: links,
            source: .live {
                var stop: (@MainActor () -> Void)?
                if let run = model.sessionTools.run(runID), !run.state.isFinished {
                    stop = { Task { await model.stopAgentRun(run) } }
                }
                let shown = page.presentation()
                let missing = page.isMissing ? L10n.string("This subagent's conversation was not kept.") : nil
                return .init(presentation: shown, stop: stop, missing: missing)
            })
        pane.timeline.respond = { request, response in
            var request = request
            request.id = AgentRun.requestID(request.id, of: runID)
            if let session = Self.session(id, in: model) { answer(request, response, session) }
        }
        return pane
    }

    private func codexThread(_ threadID: String, session: SessionRecord, links: ConversationLinks) -> ChildConversationPane {
        let model = model, id = session.id, folder = session.workspaceURL
        return ChildConversationPane(
            id: threadID, workspaceURL: folder, links: links,
            source: .saved(
                changes: {
                    let state = model.codexRailStateBySessionID[id]
                    return "\(state?.activeTurnID ?? "")|\(state?.thread?.turns.last?.items.count ?? 0)"
                },
                read: {
                    guard let session = Self.session(id, in: model) else { throw Self.gone() }
                    let state = try await model.readCodexChildThread(threadID, of: session)
                    return .init(presentation: await Self.projected {
                        CodexConversationProjection.presentation(state, workspaceURL: folder, historySelection: nil)
                    })
                }))
    }

    private func antigravity(_ conversationID: String, session: SessionRecord, links: ConversationLinks) -> ChildConversationPane {
        let model = model, id = session.id
        return ChildConversationPane(
            id: conversationID, workspaceURL: session.workspaceURL, links: links,
            source: .saved(
                changes: { Self.session(id, in: model).map { "\($0.status)|\($0.completionState)" } ?? "" },
                read: {
                    guard let session = Self.session(id, in: model) else { throw Self.gone() }
                    let transcript = try await model.readAntigravitySubagent(conversationID, of: session)
                    return .init(presentation: await Self.projected {
                        TranscriptConversationProjection.presentation(
                            from: transcript.entries, harness: session.harness, status: .ready, latestTurnIsComplete: true)
                    })
                }))
    }

    private func taskOutput(_ activityID: String, session: SessionRecord) -> TaskOutputPane {
        let model = model, id = session.id
        return TaskOutputPane(
            isRunning: { Self.activity(activityID, of: id, in: model)?.isRunning == true },
            read: {
                guard let session = Self.session(id, in: model),
                      let activity = Self.activity(activityID, of: id, in: model)?.activity else { return nil }
                if let output = await model.readClaudeTaskOutput(activity, of: session) {
                    return (output.text, output.isTruncated)
                }
                return activity.output.map { ($0, false) }
            })
    }

    private func terminal(_ processID: String, itemID: String, session: SessionRecord) -> TaskOutputPane {
        let model = model, controls = controls, id = session.id
        return TaskOutputPane(
            isRunning: { !controls.state(in: id.uuidString).stopping.contains(processID) },
            read: {
                for turn in (model.codexRailStateBySessionID[id]?.thread?.turns ?? []).reversed() {
                    for item in turn.items where item.id == itemID {
                        if case let .commandExecution(command) = item.content { return (command.aggregatedOutput ?? "", false) }
                    }
                }
                return ("", false)
            })
    }
}
