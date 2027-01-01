import Foundation

extension ConversationPresentation {
    @MainActor mutating func join(_ others: ChainedConversationTurns?, by cache: ConversationProjectionCache) {
        guard let others else { return }
        let earlier = cache.transcript(others.turns, harness: others.harness, status: .ready, latestTurnIsComplete: true)
        let ownLast = turns.last?.id
        turns = ChainedConversation.mergedTurns(cache.readOnly(earlier.turns), into: turns, hasEarlier: self.earlier != .none,
                                                 codexStarts: others.codexStarts)
        if turns.last?.id != ownLast { limitCardEntryID = nil }
    }
}

@MainActor
final class TaskConversations {
    private let model: AppModel
    private let log: QAEventLog
    private var caches = KeptProjections<ConversationProjectionCache>(limit: 12)
    private lazy var follows = ConversationFollows { [weak self] in self?.startFollowing($0) ?? [] }

    init(model: AppModel, log: QAEventLog) {
        self.model = model
        self.log = log
        model.taskWorkspaces.placeLeftIn = { ConversationPlaces.shared.place(of: $0.uuidString)?.turnID }
    }

    func follow(_ id: SessionRecord.ID, _ state: ConversationFollows.State, in pane: TaskConversationPane) {
        follows.enter(id, state, from: pane)
    }

    func stopFollowing(_ id: SessionRecord.ID, in pane: TaskConversationPane) {
        follows.leave(id, from: pane)
        caches.note(id, at: .now)
    }

    func letUnusedGo() {
        caches.letGo(unusedFor: KeptRows.time, at: .now, except: { follows.holds($0) })
    }

    private func startFollowing(_ id: SessionRecord.ID) -> [Task<Void, Never>] {
        guard let session = model.store.sessions.first(where: { $0.id == id }) else { return [] }
        let model = model
        log.write("conversation: read and followed")
        model.prefetchSavedConversation(of: id)
        return [Task { await model.refreshConversationStatus(for: session) },
                Task { await model.followDetachedConversation(for: session) }]
    }

    func presentation(of session: SessionRecord) -> ConversationPresentation {
        let cache = cache(of: session.id)
        var presentation: ConversationPresentation
        if let state = AppModelRemoteBridge.codexState(of: session, in: model) {
            presentation = cache.codex(state, workspaceURL: session.workspaceURL,
                                       historySelection: model.codexHistorySelectionBySessionID[session.id])
            presentation.limitCardEntryID = presentation.latestLimitCard(in: nil)
            presentation.join(ChainedConversationTurns.others(of: model.transcript(for: session.id), chain: session.sessionChain,
                                                              codex: state), by: cache)
        } else {
            presentation = cache.transcript(model.transcript(for: session.id), harness: session.harness, status: session.status,
                                            latestTurnIsComplete: session.completionState == .completed,
                                            latestTurnWasCutOff: session.completionState == .interrupted)
            presentation.limitCardEntryID = presentation.latestLimitCard(in: model.transcriptBySessionID[session.id] ?? [])
        }
        if model.hasEarlierClaudeHistory(session) { presentation.earlier = .providerFile }
        presentation.showProviderRetry(model.providerRetryBySessionID[session.id])
        presentation.appendHeldRequests(model.heldRequests(in: session.id))
        return presentation
    }

    func readAnswersAhead(of id: SessionRecord.ID) async {
        guard !WindowsPower.savesBattery else { return }
        while model.isReadingSavedConversation(id) {
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled else { return }
        }
        guard let session = model.store.sessions.first(where: { $0.id == id }) else { return }
        let texts = presentation(of: session).latestAnswers, dialect = TranscriptMarkdownDialect(messagesOf: session.harness)
        let reading = Task.detached(priority: .utility) {
            for text in texts where !Task.isCancelled { LongAnswer.readAhead(text, dialect: dialect) }
        }
        await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
    }

    private func cache(of id: SessionRecord.ID) -> ConversationProjectionCache {
        caches.take(id, at: .now) { ConversationProjectionCache() }
    }

    func answer(_ request: ConversationRequest, _ response: ConversationRequestResponse, in session: SessionRecord) {
        log.write("answered: \(QAEventLog.masked(response.title))")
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

    func proceedWithPlan(_ request: ConversationRequest, mode: String, in session: SessionRecord) {
        log.write("proceeding with a plan: \(mode)")
        Task { await model.proceedWithPlan(request.id, mode: mode, in: session) }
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

    func answerWrittenQuestion(_ answer: String, in session: SessionRecord) {
        log.write("answered written codex question")
        Task {
            await model.sendPersonsCodexDraft(CodexComposerDraft(inputs: [.text(answer)]), action: .automatic, to: session,
                                              returning: .queue)
        }
    }

    func answerQuestion(_ answer: String, whileWorking: Bool, in session: SessionRecord) {
        log.write("answered codex question")
        Task {
            await model.submitCodex(CodexComposerDraft(inputs: [.text(answer)]),
                                    action: whileWorking ? .steer : .automatic, to: session, returning: .queue)
        }
    }
}

extension ConversationPresentation {
    var latestAnswers: [String] {
        turns.suffix(ConversationTurnWindow.initialTurnCount).reversed().flatMap { turn in
            turn.answers.compactMap { item in
                if case let .answer(text, isStreaming) = item.kind, !isStreaming { text } else { nil }
            }
        }
    }
}
