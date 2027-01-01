import Foundation
import YardletAgentTools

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
        keepArchiveSegment(of: sessionID)
        if let codex = codexPresentationBySessionID[sessionID], codex.thread != nil {
            conversationArchive.syncCodexState(codex, for: sessionID, force: true)
        } else if archivesTranscript(of: sessionID), let entries = transcriptBySessionID[sessionID], !entries.isEmpty {
            conversationArchive.syncTranscript(entries, change: nil, for: sessionID)
        }
    }

    func archivesTranscript(of id: UUID) -> Bool {
        guard let record = store.session(id), record.harness == .codex else { return true }
        return Self.withoutPreparedSwitch(record).harness != .codex
    }

    private func keepArchiveSegment(of id: UUID) {
        if let session = store.session(id) { followArchiveSegment(of: session) }
    }

    func syncTranscriptToArchive(_ entries: [TranscriptEntry], change: TranscriptChange?, for sessionID: UUID) {
        guard !isVisualFixture, !store.isTemporary(sessionID), !entries.isEmpty, archivesTranscript(of: sessionID) else { return }
        keepArchiveSegment(of: sessionID)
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
        keepArchiveSegment(of: sessionID)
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
        keepArchiveSegment(of: sessionID)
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

    func readTaskArchive(
        _ resolved: ResolvedReadTask,
        request: SessionToolArchive.Request,
        caller: SessionToolCaller
    ) async -> AgentToolResult {
        var session = resolved.session
        let id = session.id
        let archivedRecord: ArchivedSessionRecord? = switch resolved {
        case .active: nil
        case let .archived(record): record
        }

        var unopened: AgentToolResult?
        do {
            if conversationArchive.store.isUpgrading {
                throw ConversationArchiveStoreError.openFailed("The archive is being upgraded")
            }
            if archivedRecord == nil, try await conversationArchive.isEnrolled(id) {
                syncCurrentConversationToArchive(for: id)
            }

            if let metadata = try await conversationArchive.taskMetadata(for: id), metadata.itemCount > 0 {
                let head = readTaskDetailsJSON(for: session, archivedRecord: archivedRecord, caller: caller)
                switch request {
                case let .search(query, limit):
                    let hits = try await conversationArchive.search(
                        ConversationArchiveSearchQuery(query: query, scope: .task(id), limit: limit)
                    )
                    let body = SessionToolArchive.formatSearchResults(
                        query: query,
                        hits: hits,
                        totalItems: metadata.itemCount
                    )
                    return .text(head + "\n\n" + body)

                case let .neighbors(position, window):
                    let range = SessionToolArchive.neighborRange(
                        around: position,
                        window: window,
                        totalItems: metadata.itemCount
                    )
                    let items = range.isEmpty ? [] : try await conversationArchive.loadItems(for: id, range: range)
                    let body = SessionToolArchive.formatNeighbors(
                        items: items,
                        centerPosition: position,
                        totalItems: metadata.itemCount
                    )
                    return .text(head + "\n\n" + body)
                }
            }
        } catch {
            let failure = AgentToolResult.failure(
                "Not read: could not read the local conversation archive (\(Self.archiveErrorSummary(error))).",
                .unreachable,
                retry: .later
            )
            guard case .openFailed = error as? ConversationArchiveStoreError else { return failure }
            unopened = failure
        }

        let records: [ConversationArchiveRecordInput]
        switch resolved {
        case .active:
            if transcriptBySessionID[id]?.isEmpty != false, codexPresentationBySessionID[id] == nil {
                await refreshConversationStatus(for: session)
                session = store.sessions.first(where: { $0.id == id }) ?? session
            }
            if let codex = codexPresentationBySessionID[id], codex.thread != nil {
                records = ConversationArchiveProjection.records(from: codex)
            } else {
                records = ConversationArchiveProjection.records(from: transcriptBySessionID[id] ?? [])
            }
        case let .archived(record):
            let reading = await readArchivedTaskForSessionTool(record, turns: SessionToolPolicy.readMaximumTurns, cursor: nil)
            if let codex = reading.codexState, codex.thread != nil {
                records = ConversationArchiveProjection.records(from: codex)
            } else {
                records = ConversationArchiveProjection.records(from: reading.transcript.entries)
            }
        }

        if records.isEmpty, let unopened { return unopened }
        let head = readTaskDetailsJSON(for: session, archivedRecord: archivedRecord, caller: caller)
            + (unopened == nil ? "" : "\n\n" + SessionToolArchive.ownRecordsNote)
        let projected = SessionToolArchive.inMemoryItems(taskID: id, records: records)
        switch request {
        case let .search(query, limit):
            let hits = ConversationArchiveSearch.searchInMemory(
                items: projected.items,
                searchableTextBySequence: projected.searchableBySequence,
                query: ConversationArchiveSearchQuery(query: query, scope: .task(id), limit: limit)
            )
            let body = SessionToolArchive.formatSearchResults(
                query: query,
                hits: hits,
                totalItems: projected.items.count
            )
            return .text(head + "\n\n" + body)

        case let .neighbors(position, window):
            let range = SessionToolArchive.neighborRange(
                around: position,
                window: window,
                totalItems: projected.items.count
            )
            let slice = range.isEmpty ? [] : Array(projected.items[range])
            let body = SessionToolArchive.formatNeighbors(
                items: slice,
                centerPosition: position,
                totalItems: projected.items.count
            )
            return .text(head + "\n\n" + body)
        }
    }

    private static func archiveErrorSummary(_ error: any Error) -> String {
        let raw: String
        if let storeError = error as? ConversationArchiveStoreError {
            raw = switch storeError {
            case let .openFailed(message): message
            case let .statementFailed(message): message
            case let .invalidRow(message): message
            case .newerVersion: "archive was written by a newer version"
            }
        } else {
            raw = error.localizedDescription
        }
        return CredentialText.scrub(raw)
    }
}
