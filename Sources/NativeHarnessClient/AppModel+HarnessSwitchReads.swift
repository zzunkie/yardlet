import Foundation

extension AppModel {
    func readNativeAppTurns(of session: SessionRecord) async {
        guard !isVisualFixture, let providerID = session.providerSessionID else { return }
        switch NativeAppTurnReading.of(session.harness) {
        case .providerFile:
            switch session.harness {
            case .claudeCode: await refreshNativeClaudeConversation(for: session, afterChange: true)
            case .antigravityCLI: await refreshNativeAntigravityConversation(for: session, afterChange: true)
            default:
                await appendNativeAppTurns(of: session) {
                    try await Task.detached(priority: .utility) {
                        try PiSessionFileReader.read(sessionFile: URL(filePath: providerID))
                    }.value
                }
            }
        case .threadRead:
            await readDetachedCodexThread(for: session, afterChange: true)
        case .sessionReplay:
            let history = acpSessionHistory
            let executable = await startedExecutable(of: session)
            await appendNativeAppTurns(of: session) {
                try await Task.detached(priority: .utility) {
                    try await history.conversation(of: session.harness, executableURL: executable,
                        connection: session.connection, providerSessionID: providerID, workspaceURL: session.workspaceURL)
                }.value
            }
        case .sessionExport:
            let executable = await startedExecutable(of: session)
            await appendNativeAppTurns(of: session) {
                try await Self.museSessionTurns(executable: executable, connection: session.connection, sessionID: providerID)
            }
        case .none:
            return
        }
    }

    private func appendNativeAppTurns(of session: SessionRecord, _ read: () async throws -> [TranscriptEntry]) async {
        guard let native = try? await read(), let current = store.session(session.id),
              current.providerSessionID == session.providerSessionID, handlesBySessionID[session.id] == nil else { return }
        let shown = transcriptBySessionID[session.id] ?? []
        let ranges = current.sessionChain?.entryInUse?.ranges
        let inSegment = ranges.map { ranges in shown.filter { entry in ranges.contains { $0.contains(entry.createdAt) } } }
        let added = NativeAppTurnReading.addedTurns(native: native, shown: inSegment ?? shown)
        guard !added.isEmpty else { return }
        mutateTranscript(for: session.id, publishImmediately: true) { builder in
            let entries = Array(builder.entries) + added
            builder = TranscriptBuilder(entries: entries, limit: entries.count + 2_000)
        }
    }

    nonisolated static func museSessionTurns(executable: URL, connection: ProviderConnection?,
                                             sessionID: String) async throws -> [TranscriptEntry] {
        let output = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-muse-export-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: output) }
        let result = try await AccountCommandRunner.run(
            executableURL: executable, arguments: MuseSessionExportReader.arguments(sessionID: sessionID, output: output),
            environment: RuntimeProcessEnvironment.accountCommand(for: .museCode, connection: connection),
            timeout: .seconds(30))
        guard result.exitCode == 0 else { return [] }
        return MuseSessionExportReader.entries(exportJSON: try Data(contentsOf: output), sessionID: sessionID)
    }

    func nativeSessionIsGone(_ entry: TaskSessionEntry, workspaceURL: URL) -> Bool {
        guard let providerID = entry.providerSessionID else { return true }
        switch entry.harness {
        case .claudeCode:
            let reader = ClaudeSubagentTranscriptReader(configDirectory: ClaudeSubagentTranscriptReader.configDirectory(
                connection: entry.storage.connection, workspaceURL: workspaceURL))
            return reader.transcriptFileState(sessionID: providerID, workspaceURL: workspaceURL) == .absent
        case .antigravityCLI:
            return antigravityConversationStore.transcriptURL(conversationID: providerID) == nil
        case .pi:
            return !FileManager.default.fileExists(atPath: providerID)
        default:
            return false
        }
    }

    func harnessSwitchDelivery(of record: SessionRecord, _ send: PendingSwitchSend) async -> SwitchDeliveryVerdict {
        let known = send.targetProviderSessionID
            ?? (record.harness == send.targetHarness ? record.providerSessionID : nil)
        guard let sessionID = known else { return .notDelivered }
        var target = record
        target.connection = send.targetStorageLocation.connection
        let probe = SwitchDeliveryProbe(
            claude: send.targetHarness == .claudeCode ? claudeSessionReader(for: target) : nil,
            codex: send.targetHarness == .codex && record.harness == .codex ? await detachedCodexThreadReader(for: target) : nil,
            antigravity: antigravityConversationStore)
        return await probe.verdict(of: send, sessionID: sessionID)
    }
}
