import Foundation

extension AppModel {
    func readArchivedConversation(_ reading: ArchivedTaskReading) async {
        defer { reading.finishReading() }
        guard reading.outcome == .reading, !isVisualFixture else { return }
        let session = reading.session
        if session.sessionChain?.spansHarnesses == true { await keepEveryHarnessesWords(in: reading) }
        guard let providerID = session.providerSessionID else { return }
        switch session.harness {
        case .claudeCode:
            let reader = claudeSessionReader(for: session)
            guard let read = try? await Task.detached(priority: .utility, operation: {
                try reader.refreshConversation(sessionID: providerID, window: nil, shown: [], keeping: nil)
            }).value else { return }
            reading.claudeWindow = read.window
            reading.show(read.entries)
        case .codex:
            guard let reader = await detachedCodexThreadReader(for: session),
                  var state = try? await reader.readThreadPresentation(
                      threadID: providerID, newestTurns: CodexThreadPaging.newestTurns),
                  state.thread?.id == providerID else { return }
            CodexTaskReducer().endRuntime(in: &state)
            reading.show(state)
        case .antigravityCLI:
            let store = antigravityConversationStore
            guard let read = try? await Task.detached(priority: .utility, operation: {
                try store.readTranscript(conversationID: providerID)
            }).value else { return }
            reading.show(read.entries)
        default:
            guard ACPSessionHistory.reads(session.harness) else { return }
            let history = acpSessionHistory
            let executable = await startedExecutable(of: session)
            guard let entries = try? await Task.detached(priority: .utility, operation: {
                try await history.conversation(of: session.harness, executableURL: executable,
                    connection: session.connection, providerSessionID: providerID, workspaceURL: session.workspaceURL)
            }).value else { return }
            reading.show(entries)
        }
    }

    private func keepEveryHarnessesWords(in reading: ArchivedTaskReading) async {
        let session = reading.session
        let saved: [UUID: [TranscriptEntry]] = await transcriptSnapshots.restore([session.id]) { _, saved in (saved, nil) }
        let providerID = session.providerSessionID
        let readsOwn = Self.readsSavedConversation(of: session.harness) && providerID != nil
        let all = ChainedConversation.archivedRanges(in: session.sessionChain, otherThan: nil)
        let others = readsOwn ? ChainedConversation.archivedRanges(in: session.sessionChain, otherThan: session.harness,
                                                                   session: providerID) : all
        let items = all.isEmpty ? [] : (try? await archivedConversationItems(for: session.id)) ?? []
        reading.keep(saved[session.id] ?? [], archived: ChainedConversation.archivedEntries(items, in: others),
                     own: readsOwn ? ChainedConversation.archivedEntries(items, in: all) : [])
    }

    func readEarlierArchivedHistory(_ reading: ArchivedTaskReading) async {
        guard reading.outcome == .shown, reading.hasEarlierHistory, !reading.isReadingEarlier,
              let providerID = reading.session.providerSessionID else { return }
        reading.isReadingEarlier = true
        defer { reading.isReadingEarlier = false }
        let session = reading.session
        if var state = reading.codexState, let cursor = state.thread?.turnsNextCursor {
            guard let reader = await detachedCodexThreadReader(for: session),
                  let page = try? await reader.readThreadTurns(threadID: providerID, cursor: cursor,
                                                               limit: CodexThreadPaging.earlierTurns),
                  reading.codexState?.thread?.turnsNextCursor == cursor else { return }
            CodexTaskReducer().mergeTurnPage(page, prepending: true, into: &state)
            CodexTaskReducer().endRuntime(in: &state)
            reading.show(state)
        } else if let window = reading.claudeWindow, window.hasEarlierRecords {
            let reader = claudeSessionReader(for: session)
            guard let read = try? await Task.detached(priority: .utility, operation: {
                try reader.readEarlierTurns(window)
            }).value, reading.claudeWindow == window else { return }
            reading.claudeWindow = read.window
            reading.show(read.applied(to: reading.entries))
        }
    }
}
