import Foundation

extension AppModel {
    func readNativeAppTurns(of session: SessionRecord, replacing: Bool = false) async {
        guard !isVisualFixture, let providerID = session.providerSessionID else { return }
        let chained = replacing || isChainedAcrossHarnesses(session)
        switch NativeAppTurnReading.of(session.harness) {
        case .providerFile:
            switch session.harness {
            case .claudeCode where !chained: await refreshNativeClaudeConversation(for: session, afterChange: true)
            case .antigravityCLI where !chained: await refreshNativeAntigravityConversation(for: session, afterChange: true)
            case .claudeCode:
                let reader = claudeSessionReader(for: session)
                await appendNativeAppTurns(of: session) {
                    let snapshot = try await Task.detached(priority: .utility) { try reader.readSession(sessionID: providerID) }.value
                    return (snapshot?.transcript.entries ?? [], snapshot?.transcript.isTruncated != true)
                }
            case .antigravityCLI:
                let conversations = antigravityConversationStore
                await appendNativeAppTurns(of: session) {
                    let read = try await Task.detached(priority: .utility) {
                        try conversations.readTranscript(conversationID: providerID)
                    }.value
                    return (read.entries, true)
                }
            default:
                await appendNativeAppTurns(of: session) {
                    let entries = try await Task.detached(priority: .utility) {
                        try PiSessionFileReader.read(sessionFile: URL(filePath: providerID))
                    }.value
                    return (entries, true)
                }
            }
        case .threadRead:
            await readDetachedCodexThread(for: session, afterChange: true)
        case .sessionReplay:
            let history = acpSessionHistory
            let executable = await startedExecutable(of: session)
            await appendNativeAppTurns(of: session) {
                let entries = try await Task.detached(priority: .utility) {
                    try await history.conversation(of: session.harness, executableURL: executable,
                        connection: session.connection, providerSessionID: providerID, workspaceURL: session.workspaceURL)
                }.value
                return (entries, true)
            }
        case .sessionExport:
            let executable = await startedExecutable(of: session)
            await appendNativeAppTurns(of: session) {
                (try await Self.museSessionTurns(executable: executable, connection: session.connection, sessionID: providerID),
                 true)
            }
        case .none:
            return
        }
    }

    private func appendNativeAppTurns(of session: SessionRecord,
                                      _ read: () async throws -> (entries: [TranscriptEntry], isComplete: Bool)) async {
        guard let native = try? await read(), let current = readingRecord(of: session),
              handlesBySessionID[session.id] == nil else { return }
        let entry = current.sessionChain?.entryInUse, ranges = entry?.ownRanges
        let inRanges = { (date: Date) in ranges.map { $0.contains { $0.contains(date) } } ?? true }
        let isSinceReturn = { (date: Date) in entry.map { $0.ranges.last?.contains(date) == true } ?? true }
        let shown = (transcriptBySessionID[session.id] ?? []).filter { inRanges($0.createdAt) }
        let archived = (try? await conversationArchive.loadItems(for: session.id)) ?? []
        let archivedRequests = archived.filter { $0.kind == .userMessage && inRanges($0.timestamp) }.count
        let now = Date()
        let added = NativeAppTurnReading.addedTurns(native: native.entries, shown: shown, archivedRequests: archivedRequests,
                                                    nativeIsComplete: native.isComplete)
            .map { $0.createdAt == TranscriptEntry.unrecordedTime || !isSinceReturn($0.createdAt) ? $0.made(at: now) : $0 }
        guard !added.isEmpty, readingRecord(of: session) != nil, handlesBySessionID[session.id] == nil else { return }
        mutateTranscript(for: session.id, publishImmediately: true) { builder in
            let entries = Array(builder.entries) + added
            builder = TranscriptBuilder(entries: entries, limit: entries.count + 2_000)
        }
    }

    private func readingRecord(of session: SessionRecord) -> SessionRecord? {
        guard let stored = store.session(session.id) else { return nil }
        return stored.providerSessionID == session.providerSessionID ? stored : preparedSwitchOrigin(of: session)
    }

    func preparedSwitchOrigin(of session: SessionRecord) -> SessionRecord? {
        guard let stored = store.session(session.id) else { return nil }
        let origin = Self.withoutPreparedSwitch(stored)
        return origin != stored && origin.providerSessionID == session.providerSessionID
            && origin.harness == session.harness ? origin : nil
    }

    nonisolated static func museSessionTurns(executable: URL, connection: ProviderConnection?,
                                             sessionID: String) async throws -> [TranscriptEntry] {
        guard MuseSessionExportReader.isSessionID(sessionID) else { return [] }
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-muse-export-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { TemporaryItem.remove(folder) }
        let output = folder.appending(path: "export.json")
        let result = try await AccountCommandRunner.run(
            executableURL: executable, arguments: MuseSessionExportReader.arguments(sessionID: sessionID, output: output),
            environment: RuntimeProcessEnvironment.accountCommand(for: .museCode, connection: connection),
            timeout: .seconds(30))
        guard result.exitCode == 0, let data = MuseSessionExportReader.readExport(at: output) else { return [] }
        return MuseSessionExportReader.entries(exportJSON: data, sessionID: sessionID)
    }

    func nativeSessionIsGone(_ entry: TaskSessionEntry, workspaceURL: URL) async -> Bool {
        guard let providerID = entry.providerSessionID else { return true }
        switch entry.harness {
        case .claudeCode:
            let reader = ClaudeSubagentTranscriptReader(configDirectory: ClaudeSubagentTranscriptReader.configDirectory(
                connection: entry.storage.connection, workspaceURL: workspaceURL))
            return reader.transcriptFileState(sessionID: providerID, workspaceURL: workspaceURL) == .absent
        case .antigravityCLI:
            return antigravityConversationStore.transcriptURL(conversationID: providerID) == nil
        case .pi:
            return !PiSessionFileReader.isSessionFile(providerID)
        case .codex:
            var record = store.sessions.first { $0.sessionChain?.entries.contains { $0.id == entry.id } == true }
            record?.use(entry)
            guard let record, let reader = await detachedCodexThreadReader(for: record) else { return false }
            do {
                _ = try await reader.readThreadPresentation(threadID: providerID, newestTurns: 1)
                return false
            } catch {
                return CodexUnsavedThread.explains(error)
            }
        default:
            return false
        }
    }

    func harnessSwitchDelivery(of record: SessionRecord, _ send: PendingSwitchSend) async -> SwitchDeliveryVerdict {
        let known = send.targetProviderSessionID
            ?? (record.harness == send.targetHarness ? record.providerSessionID : nil)
        guard let sessionID = known else { return .notDelivered }
        var target = record
        target.replaceHarness(with: send.targetHarness, scope: send.targetStorageLocation.scope)
        target.connection = send.targetStorageLocation.connection
        target.runtimeExecutableURL = send.targetStorageLocation.runtimeExecutableURL
        target.providerSessionID = sessionID
        let probe = SwitchDeliveryProbe(
            claude: send.targetHarness == .claudeCode ? claudeSessionReader(for: target) : nil,
            codex: send.targetHarness == .codex ? await detachedCodexThreadReader(for: target) : nil,
            antigravity: antigravityConversationStore)
        return await probe.verdict(of: send, sessionID: sessionID)
    }
}
