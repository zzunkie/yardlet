import Foundation

@MainActor
final class TaskConversations {
    private let model: AppModel
    private let log: QAEventLog
    private var caches: [SessionRecord.ID: ConversationProjectionCache] = [:]
    private var prepared: Set<SessionRecord.ID> = []

    init(model: AppModel, log: QAEventLog) {
        self.model = model
        self.log = log
    }

    func prepare(_ session: SessionRecord) {
        guard prepared.insert(session.id).inserted else { return }
        Task { await model.refreshConversationStatus(for: session) }
    }

    func presentation(of session: SessionRecord) -> ConversationPresentation {
        let cache = caches[session.id] ?? ConversationProjectionCache()
        caches[session.id] = cache
        var presentation: ConversationPresentation
        if let state = AppModelRemoteBridge.codexState(of: session, in: model) {
            presentation = cache.codex(state, workspaceURL: session.workspaceURL,
                                       historySelection: model.codexHistorySelectionBySessionID[session.id])
            presentation.limitCardEntryID = presentation.latestLimitCard(in: nil)
        } else {
            let entries = model.transcriptBySessionID[session.id] ?? []
            presentation = cache.transcript(entries, harness: session.harness, status: session.status,
                                            latestTurnIsComplete: session.completionState == .completed,
                                            latestTurnWasCutOff: session.completionState == .interrupted)
            presentation.limitCardEntryID = presentation.latestLimitCard(in: entries)
        }
        if model.hasEarlierClaudeHistory(session) { presentation.earlier = .providerFile }
        presentation.appendHeldRequests(model.heldRequests(in: session.id))
        return presentation
    }

    func answer(_ request: ConversationRequest, _ response: ConversationRequestResponse, in session: SessionRecord) {
        log.write("answered: \(response.title)")
        Task {
            switch response.route {
            case let .decision(decision): await model.respond(to: request.id, decision: decision, in: session)
            case let .providerAction(action): await model.respond(to: request.id, action: action, in: session)
            case let .answer(answer): await model.respond(to: request.id, answer: answer, in: session)
            case let .codex(reply): await model.respondCodex(to: request.id, response: reply, in: session)
            case .structured: break
            }
        }
    }

    func startsCodexTurns(in session: SessionRecord) -> Bool {
        session.status != .running && session.status != .waitingForApproval
            && AppModelRemoteBridge.codexState(of: session, in: model)?.activeTurnID == nil
            && model.composerDrafts.tasks.existingDraft(for: session.id)?.editState == nil
            && model.followUps.queue(for: session.id).isEmpty
    }

    func canRetry(in session: SessionRecord) -> Bool {
        (session.status == .ready || session.status == .failed)
            && model.composerDrafts.tasks.existingDraft(for: session.id)?.editState == nil
            && model.followUps.queue(for: session.id).isEmpty
    }

    func implementPlan(_ plan: String, in session: SessionRecord) {
        log.write("implementing codex plan")
        Task { await model.implementCodexPlan(plan, in: session) }
    }

    func answerQuestion(_ answer: String, whileWorking: Bool, in session: SessionRecord) {
        log.write("answered codex question")
        Task {
            await model.submitCodex(CodexComposerDraft(inputs: [.text(answer)]),
                                    action: whileWorking ? .steer : .automatic, to: session)
        }
    }
}
