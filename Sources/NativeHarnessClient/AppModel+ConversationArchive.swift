import Foundation

extension AppModel {
    var conversationArchive: ConversationArchiveCoordinator {
        transcriptSnapshots.conversationArchive
    }

    func noteConversationStarted(_ session: SessionRecord) {
        guard !isVisualFixture, !store.isTemporary(session.id) else { return }
        conversationArchive.enroll(ConversationArchiveTaskIdentity(
            taskID: session.id,
            harness: session.harness.rawValue,
            providerSessionID: session.providerSessionID,
            enrolledReason: .started
        ))
        syncCurrentConversationToArchive(for: session.id)
    }

    func noteConversationOpened(_ sessionID: UUID) {
        guard !isVisualFixture, !store.isTemporary(sessionID),
              let session = store.sessions.first(where: { $0.id == sessionID }) else { return }
        conversationArchive.enroll(ConversationArchiveTaskIdentity(
            taskID: session.id,
            harness: session.harness.rawValue,
            providerSessionID: session.providerSessionID,
            enrolledReason: .opened
        ))
        syncCurrentConversationToArchive(for: session.id)
    }

    func syncCurrentConversationToArchive(for sessionID: UUID) {
        guard !isVisualFixture, !store.isTemporary(sessionID) else { return }
        if let codex = codexPresentationBySessionID[sessionID], codex.thread != nil {
            conversationArchive.syncCodexState(codex, for: sessionID, force: true)
        } else if let entries = transcriptBySessionID[sessionID], !entries.isEmpty {
            conversationArchive.syncTranscript(entries, change: nil, for: sessionID)
        }
    }

    func syncTranscriptToArchive(_ entries: [TranscriptEntry], change: TranscriptChange?, for sessionID: UUID) {
        guard !isVisualFixture, !store.isTemporary(sessionID), !entries.isEmpty else { return }
        conversationArchive.syncTranscript(
            entries,
            change: change,
            for: sessionID,
            isWorking: isRunning(sessionID),
            forceCheckPersistedEnrollment: true
        )
    }

    func syncCodexStateToArchive(_ state: CodexTaskState, for sessionID: UUID, force: Bool = false) {
        guard !isVisualFixture, !store.isTemporary(sessionID), state.thread != nil else { return }
        conversationArchive.syncCodexState(
            state,
            for: sessionID,
            force: force,
            forceCheckPersistedEnrollment: true
        )
    }

    func recordConversationArchiveRevision(
        for sessionID: UUID,
        kind: ConversationArchiveRevisionKind,
        affectedItemKey: String? = nil,
        droppedCount: Int? = nil,
        detail: String? = nil,
        rewoundToKey: String? = nil
    ) {
        guard !isVisualFixture, !store.isTemporary(sessionID) else { return }
        conversationArchive.recordRevision(
            taskID: sessionID,
            revision: ConversationArchiveRevision(
                kind: kind,
                affectedItemKey: affectedItemKey,
                droppedCount: droppedCount,
                detail: detail
            ),
            rewoundToKey: rewoundToKey
        )
    }

    func searchConversationArchive(
        _ query: String,
        scope: ConversationArchiveSearchScope,
        limit: Int = 50,
        kinds: Set<ConversationArchiveItemKind>? = nil
    ) async throws -> [ConversationArchiveSearchHit] {
        try await conversationArchive.search(
            ConversationArchiveSearchQuery(query: query, scope: scope, limit: limit, kinds: kinds)
        )
    }

    func archivedConversationItems(
        for taskID: UUID,
        limit: Int? = nil,
        afterSequence: Int64? = nil
    ) async throws -> [ConversationArchiveItem] {
        try await conversationArchive.loadItems(for: taskID, limit: limit, afterSequence: afterSequence)
    }

    func flushConversationArchive() async {
        await conversationArchive.flushed()
    }
}
