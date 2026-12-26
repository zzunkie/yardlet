import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class ClaudeMissingSessionResumeTests: XCTestCase {
    func testUnpersistedFirstTurnRecoversWithSessionIDInsteadOfResume() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let model = try fixture.model()
        addTeardownBlock { await model.shutdown() }

        let created = await model.createSession(
            harness: .claudeCode,
            workspaceURL: fixture.workspace,
            runtimeExecutableURL: fixture.cli,
            title: "Fresh task",
            connection: fixture.connection
        )
        let session = try XCTUnwrap(created, model.errorBySessionID.values.first ?? "Missing task")
        let providerID = try XCTUnwrap(session.providerSessionID)
        XCTAssertTrue(model.isAttached(session.id))

        await model.detachRuntime(of: session.id, reason: .memorySaver)?.value
        XCTAssertFalse(model.isAttached(session.id))

        let detached = try XCTUnwrap(model.store.sessions.first { $0.id == session.id })
        await model.send("Start my first turn", to: detached)

        XCTAssertNil(model.errorBySessionID[session.id])
        XCTAssertTrue(model.isAttached(session.id))
        let second = try XCTUnwrap(fixture.transports.all.last)
        let rawConfig = await second.configuration
        let config = try XCTUnwrap(rawConfig)
        let arguments = ClaudeProcessTransport.arguments(for: config)
        XCTAssertEqual(config.providerSessionID, providerID)
        XCTAssertFalse(config.resumesExistingSession)
        XCTAssertTrue(arguments.contains("--session-id=\(providerID)"))
        XCTAssertFalse(arguments.contains { $0.hasPrefix("--resume") })
        let sent = await second.sentValues.compactMap { $0["message"]?["content"]?.stringValue }
        XCTAssertEqual(sent, ["Start my first turn"])
        XCTAssertEqual(fixture.transports.all.count, 2)
    }

    func testEmptyJSONLOnUnpersistedFirstTurnRecoversWithFreshSessionID() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let model = try fixture.model()
        addTeardownBlock { await model.shutdown() }

        let created = await model.createSession(
            harness: .claudeCode,
            workspaceURL: fixture.workspace,
            runtimeExecutableURL: fixture.cli,
            title: "Aborted first turn",
            connection: fixture.connection
        )
        let session = try XCTUnwrap(created)
        let oldID = try XCTUnwrap(session.providerSessionID)
        try fixture.writeRawFile(oldID, contents: Data())
        await model.detachRuntime(of: session.id, reason: .streamEnded)?.value

        let detached = try XCTUnwrap(model.store.sessions.first { $0.id == session.id })
        await model.send("Try first turn again", to: detached)

        XCTAssertNil(model.errorBySessionID[session.id])
        XCTAssertTrue(model.isAttached(session.id))
        let recovered = try XCTUnwrap(model.store.sessions.first { $0.id == session.id })
        XCTAssertNotNil(recovered.providerSessionID)
        XCTAssertNotEqual(recovered.providerSessionID, oldID)
        let last = try XCTUnwrap(fixture.transports.all.last)
        let rawConfig = await last.configuration
        let config = try XCTUnwrap(rawConfig)
        XCTAssertFalse(config.resumesExistingSession)
        XCTAssertEqual(config.providerSessionID, recovered.providerSessionID)
        let sent = await last.sentValues.compactMap { $0["message"]?["content"]?.stringValue }
        XCTAssertEqual(sent, ["Try first turn again"])
    }

    func testTemporaryHistoryFreeSessionReattachesWithSessionIDInsteadOfResume() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let model = try fixture.model()
        addTeardownBlock { await model.shutdown() }

        let temp = try await model.store.createSession(
            harness: .claudeCode,
            workspaceURL: fixture.workspace,
            runtimeExecutableURL: fixture.cli,
            title: "Side chat",
            titleOrigin: .automatic,
            selectsSession: false,
            connection: fixture.connection,
            isTemporary: true
        )
        try await model.attach(temp, resumesExistingSession: false)
        let attached = try XCTUnwrap(model.store.sessions.first { $0.id == temp.id })
        let providerID = try XCTUnwrap(attached.providerSessionID)

        await model.detachRuntime(of: temp.id, reason: .streamEnded)?.value
        XCTAssertFalse(model.isAttached(temp.id))

        let detached = try XCTUnwrap(model.store.sessions.first { $0.id == temp.id })
        await model.send("Ask side question", to: detached)

        XCTAssertNil(model.errorBySessionID[temp.id])
        XCTAssertTrue(model.isAttached(temp.id))
        let second = try XCTUnwrap(fixture.transports.all.last)
        let rawConfig = await second.configuration
        let config = try XCTUnwrap(rawConfig)
        let arguments = ClaudeProcessTransport.arguments(for: config)
        XCTAssertEqual(config.providerSessionID, providerID)
        XCTAssertFalse(config.resumesExistingSession)
        XCTAssertTrue(config.keepsNoHistory)
        XCTAssertTrue(arguments.contains("--session-id=\(providerID)"))
        XCTAssertTrue(arguments.contains("--no-session-persistence"))
        XCTAssertFalse(arguments.contains { $0.hasPrefix("--resume") })
        XCTAssertEqual(fixture.transports.all.count, 2)
    }

    func testMissingSavedConversationShowsClearErrorWithoutSilentlyStartingBlankSession() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let savedID = UUID().uuidString.lowercased()
        let saved = SessionRecord(
            harness: .claudeCode,
            workspaceURL: fixture.workspace,
            runtimeExecutableURL: fixture.cli,
            title: "Existing conversation",
            titleOrigin: .provider,
            status: .ready,
            providerSessionID: savedID,
            completionState: .completed,
            connection: fixture.connection
        )
        let model = try fixture.model(sessions: [saved])
        addTeardownBlock { await model.shutdown() }
        model.composerDrafts.tasks.draft(for: saved.id).text = "Keep my draft"

        await model.send("Follow up on earlier work", to: saved)

        XCTAssertFalse(model.isAttached(saved.id))
        let updated = try XCTUnwrap(model.store.sessions.first { $0.id == saved.id })
        XCTAssertEqual(updated.providerSessionID, savedID)
        XCTAssertEqual(model.composerDrafts.tasks.draft(for: saved.id).text, "Keep my draft")
        let error = try XCTUnwrap(model.errorBySessionID[saved.id])
        XCTAssertTrue(error.contains(L10n.string(
            "Claude Code could not find this saved conversation, so it cannot continue here. Start a new task to continue."
        )), error)
        XCTAssertTrue(error.contains("No conversation found with session ID: \(savedID)"), error)
        XCTAssertEqual(fixture.transports.all.count, 1)
        let firstTransport = try XCTUnwrap(fixture.transports.all.first)
        let rawAttempted = await firstTransport.configuration
        let attempted = try XCTUnwrap(rawAttempted)
        XCTAssertTrue(attempted.resumesExistingSession)
        XCTAssertEqual(attempted.providerSessionID, savedID)
    }

    func testExistingSavedSessionStillResumesWithResumeFlag() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let savedID = UUID().uuidString.lowercased()
        try fixture.writeUserOnlySession(savedID)
        let saved = SessionRecord(
            harness: .claudeCode,
            workspaceURL: fixture.workspace,
            runtimeExecutableURL: fixture.cli,
            title: "Saved task",
            titleOrigin: .manual,
            status: .ready,
            providerSessionID: savedID,
            connection: fixture.connection
        )
        let model = try fixture.model(sessions: [saved])
        addTeardownBlock { await model.shutdown() }

        await model.send("Continue saved session", to: saved)

        XCTAssertNil(model.errorBySessionID[saved.id])
        XCTAssertTrue(model.isAttached(saved.id))
        let transport = try XCTUnwrap(fixture.transports.all.first)
        let rawConfig = await transport.configuration
        let config = try XCTUnwrap(rawConfig)
        let arguments = ClaudeProcessTransport.arguments(for: config)
        XCTAssertTrue(config.resumesExistingSession)
        XCTAssertEqual(config.providerSessionID, savedID)
        XCTAssertTrue(arguments.contains("--resume=\(savedID)"))
        XCTAssertFalse(arguments.contains { $0.hasPrefix("--session-id") })
    }

    func testTranscriptBackedConversationWithMissingFileStillFailsClearlyAndKeepsTranscript() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let savedID = UUID().uuidString.lowercased()
        let saved = SessionRecord(
            harness: .claudeCode,
            workspaceURL: fixture.workspace,
            runtimeExecutableURL: fixture.cli,
            title: "Renamed task",
            titleOrigin: .manual,
            status: .failed,
            providerSessionID: savedID,
            completionState: .failed,
            connection: fixture.connection
        )
        let model = try fixture.model(sessions: [saved], cachedTranscript: [
            saved.id: [
                TranscriptEntry(content: .user(text: "Earlier question")),
                TranscriptEntry(content: .assistant(text: "Earlier answer", isStreaming: false))
            ]
        ])
        addTeardownBlock { await model.shutdown() }
        await model.restoreIndex()
        let restored = try XCTUnwrap(model.store.sessions.first { $0.id == saved.id })

        await model.send("Continue", to: restored)

        XCTAssertFalse(model.isAttached(saved.id))
        let error = try XCTUnwrap(model.errorBySessionID[saved.id])
        XCTAssertTrue(ClaudeSessionNotFound.explains(error), error)
        let entries = try XCTUnwrap(model.transcriptBySessionID[saved.id])
        XCTAssertTrue(entries.contains { $0.content == .assistant(text: "Earlier answer", isStreaming: false) })
        XCTAssertEqual(fixture.transports.all.count, 1)
    }

    func testSavedSessionInAnotherProjectFolderStillResumesWithResumeFlag() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let savedID = UUID().uuidString.lowercased()
        let alternateFolder = fixture.configDir
            .appending(path: "projects", directoryHint: .isDirectory)
            .appending(path: "parent-worktree-repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: alternateFolder, withIntermediateDirectories: true)
        let row: [String: Any] = [
            "type": "user",
            "sessionId": savedID,
            "uuid": UUID().uuidString.lowercased(),
            "parentUuid": NSNull(),
            "message": ["role": "user", "content": "Saved in parent repo"]
        ]
        try (JSONSerialization.data(withJSONObject: row) + Data([10]))
            .write(to: alternateFolder.appending(path: "\(savedID).jsonl"))
        fixture.transports.extraResumableIDs = [savedID]
        let saved = SessionRecord(
            harness: .claudeCode,
            workspaceURL: fixture.workspace,
            runtimeExecutableURL: fixture.cli,
            title: "Worktree task",
            titleOrigin: .manual,
            status: .ready,
            providerSessionID: savedID,
            connection: fixture.connection
        )
        let model = try fixture.model(sessions: [saved])
        addTeardownBlock { await model.shutdown() }

        await model.send("Continue in worktree", to: saved)

        XCTAssertNil(model.errorBySessionID[saved.id])
        XCTAssertTrue(model.isAttached(saved.id))
        let transport = try XCTUnwrap(fixture.transports.all.first)
        let rawConfig = await transport.configuration
        let config = try XCTUnwrap(rawConfig)
        XCTAssertTrue(config.resumesExistingSession)
        XCTAssertEqual(config.providerSessionID, savedID)
    }

    func testTemporaryForkedSideChatStillLaunchesWithForkSessionAndNoPersistence() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let parentID = UUID().uuidString.lowercased()
        let answerID = UUID().uuidString.lowercased()
        let userID = UUID().uuidString.lowercased()
        let rows: [[String: Any]] = [
            ["type": "user", "sessionId": parentID, "uuid": userID, "parentUuid": NSNull(),
             "message": ["role": "user", "content": "Original request"]],
            ["type": "assistant", "sessionId": parentID, "uuid": answerID, "parentUuid": userID,
             "message": ["role": "assistant", "content": [["type": "text", "text": "Original reply"]]]]
        ]
        var data = Data()
        for row in rows { data.append(try JSONSerialization.data(withJSONObject: row)); data.append(10) }
        try fixture.writeRawFile(parentID, contents: data)
        let parent = SessionRecord(
            harness: .claudeCode,
            workspaceURL: fixture.workspace,
            runtimeExecutableURL: fixture.cli,
            title: "Parent",
            providerSessionID: parentID,
            connection: fixture.connection
        )
        let model = try fixture.model(sessions: [parent])
        addTeardownBlock { await model.shutdown() }

        let opened = await model.branch(parent, placement: .sidePanel)
        let side = try XCTUnwrap(opened)
        XCTAssertTrue(model.store.isTemporary(side.id))
        await model.send("Side question", to: side)

        XCTAssertNil(model.errorBySessionID[side.id])
        XCTAssertTrue(model.isAttached(side.id))
        let transport = try XCTUnwrap(fixture.transports.all.last)
        let rawConfig = await transport.configuration
        let config = try XCTUnwrap(rawConfig)
        let arguments = ClaudeProcessTransport.arguments(for: config)
        XCTAssertEqual(config.forkSource, HarnessSessionForkSource(providerSessionID: parentID, throughMessageID: answerID))
        XCTAssertTrue(config.keepsNoHistory)
        XCTAssertTrue(arguments.contains("--fork-session"))
        XCTAssertTrue(arguments.contains("--no-session-persistence"))
    }

    func testClaudeAdapterTranslatesStartupMissingSessionFrameDirectlyAndThroughYHP() async throws {
        for routed in [false, true] {
            for errors in [["No conversation found with session ID: missing"], []] {
                let missingID = UUID().uuidString.lowercased()
                let transport = FrameOnlyMissingTransport(errors: errors)
                let direct = ClaudeAdapter(executableURL: URL(filePath: "/tmp/claude"), transportFactory: { _ in transport })
                let adapter: any HarnessAdapter = routed
                    ? YHPProviderCompatibilityAdapter(adapter: direct, manifest: HarnessProtocolCompatibilityManifest.claude())
                    : direct
                do {
                    _ = try await adapter.resumeSession(
                        providerSessionID: missingID,
                        localSessionID: UUID(),
                        workspaceURL: URL(filePath: "/tmp")
                    )
                    XCTFail("Expected missing session resume to fail")
                } catch {
                    XCTAssertTrue(ClaudeSessionNotFound.explains(error), error.localizedDescription)
                    XCTAssertTrue(error.localizedDescription.contains(ClaudeSessionNotFound.notice), error.localizedDescription)
                }
            }
        }
    }

    func testFailedNewSessionAttachClearsPlannedIdentityBeforeLaterForkAttach() async throws {
        let localID = UUID()
        let firstID = UUID().uuidString.lowercased()
        let forkID = UUID().uuidString.lowercased()
        let source = HarnessSessionForkSource(
            providerSessionID: UUID().uuidString.lowercased(),
            throughMessageID: UUID().uuidString.lowercased()
        )
        let failing = FailingInitializeTransport()
        let succeeding = FakeClaudeTransport()
        let factory = SequencedTransportFactory(transports: [failing, succeeding])
        let adapter = ClaudeAdapter(
            executableURL: URL(filePath: "/tmp/claude"),
            transportFactory: { _ in factory.next() }
        )
        try await adapter.setNewSessionID(firstID, for: localID)
        do {
            _ = try await adapter.resumeSession(
                providerSessionID: firstID,
                localSessionID: localID,
                workspaceURL: URL(filePath: "/tmp")
            )
            XCTFail("Expected failed initialize")
        } catch {}

        try await adapter.setSessionForkSource(source, for: localID)
        let handle = try await adapter.resumeSession(
            providerSessionID: forkID,
            localSessionID: localID,
            workspaceURL: URL(filePath: "/tmp")
        )
        XCTAssertEqual(handle.providerSessionID, forkID)
        let rawConfig = await succeeding.configuration
        let config = try XCTUnwrap(rawConfig)
        XCTAssertEqual(config.forkSource, source)
        await adapter.close(handle)
    }

    private struct Fixture {
        let root: URL
        let workspace: URL
        let configDir: URL
        let cli: URL
        let connection: ProviderConnection
        let transports: StrictTransportLog

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appending(path: "yardlet-claude-missing-\(UUID())")
                .resolvingSymlinksInPath()
            workspace = root.appending(path: "workspace", directoryHint: .isDirectory)
            configDir = root.appending(path: "claude-home", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
            cli = root.appending(path: "fake-claude")
            try Data("#!/bin/sh\nif [ \"$1\" = \"--version\" ]; then echo '2.1.320 (Claude Code)'; exit 0; fi\n".utf8)
                .write(to: cli)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
            connection = ProviderConnection(
                id: "claude-test",
                name: "Claude Test",
                harness: .claudeCode,
                providerID: nil,
                homePath: configDir.path(percentEncoded: false),
                credentialSelector: nil
            )
            transports = StrictTransportLog(configDir: configDir)
        }

        func projectFolder() -> URL {
            configDir
                .appending(path: "projects", directoryHint: .isDirectory)
                .appending(path: ClaudeConversationCatalog.projectFolderName(for: workspace), directoryHint: .isDirectory)
        }

        func writeRawFile(_ sessionID: String, contents: Data) throws {
            let folder = projectFolder()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try contents.write(to: folder.appending(path: "\(sessionID.lowercased()).jsonl"))
        }

        func writeUserOnlySession(_ sessionID: String) throws {
            let row: [String: Any] = [
                "type": "user",
                "sessionId": sessionID,
                "uuid": UUID().uuidString.lowercased(),
                "parentUuid": NSNull(),
                "cwd": workspace.path(percentEncoded: false),
                "message": ["role": "user", "content": "Saved request"]
            ]
            let data = try JSONSerialization.data(withJSONObject: row) + Data([10])
            try writeRawFile(sessionID, contents: data)
        }

        @MainActor
        func model(sessions: [SessionRecord] = [], cachedTranscript: [UUID: [TranscriptEntry]] = [:]) throws -> AppModel {
            let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("ClaudeMissingSessionResumeTests")))
            let transcriptRepository = UserDefaultsTranscriptRepository(defaults: defaults)
            for (id, entries) in cachedTranscript {
                transcriptRepository.save(entries, for: id)
            }
            let transports = self.transports
            let model = AppModel(
                store: SessionStore(sessions: sessions, repository: InMemorySessionRepository(sessions: sessions)),
                runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
                registry: HarnessRegistry { _, url in
                    YHPProviderCompatibilityAdapter(
                        adapter: ClaudeAdapter(executableURL: url, transportFactory: { _ in transports.make() }),
                        manifest: HarnessProtocolCompatibilityManifest.claude()
                    )
                },
                preferences: defaults,
                transcriptRepository: transcriptRepository,
                sessionTitleResolver: { _ in nil },
                restoresIndexOnLaunch: !cachedTranscript.isEmpty
            )
            try? model.connections.save(connection)
            return model
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: root)
        }
    }
}

private final class StrictTransportLog: @unchecked Sendable {
    private let lock = NSLock()
    private let configDir: URL
    private var items: [StrictClaudeTransport] = []
    private var extraIDs: Set<String> = []

    init(configDir: URL) {
        self.configDir = configDir
    }

    var extraResumableIDs: Set<String> {
        get { lock.withLock { extraIDs } }
        set { lock.withLock { extraIDs = newValue } }
    }

    func make() -> StrictClaudeTransport {
        let extra = extraResumableIDs
        let transport = StrictClaudeTransport(configDir: configDir, extraResumableIDs: extra)
        lock.withLock { items.append(transport) }
        return transport
    }

    var all: [StrictClaudeTransport] {
        lock.withLock { items }
    }
}

private actor StrictClaudeTransport: ClaudeTransport {
    private let configDir: URL
    private let extraResumableIDs: Set<String>
    private let stream: AsyncStream<ClaudeRawFrame>
    private let continuation: AsyncStream<ClaudeRawFrame>.Continuation
    private(set) var configuration: ClaudeLaunchConfiguration?
    private(set) var sentValues: [JSONValue] = []

    init(configDir: URL, extraResumableIDs: Set<String> = []) {
        self.configDir = configDir
        self.extraResumableIDs = extraResumableIDs
        let pair = AsyncStream<ClaudeRawFrame>.makeStream()
        self.stream = pair.stream
        self.continuation = pair.continuation
    }

    func start(_ configuration: ClaudeLaunchConfiguration) async throws {
        self.configuration = configuration
    }

    func request(_ value: JSONValue, id: String) async throws -> JSONValue {
        let subtype = value["request"]?["subtype"]?.stringValue ?? ""
        guard subtype == "initialize" else { return .object([:]) }
        guard let configuration else {
            throw HarnessAdapterError.processExited(code: -1, message: "Claude CLI is not running")
        }
        let target = configDir
            .appending(path: "projects", directoryHint: .isDirectory)
            .appending(path: ClaudeConversationCatalog.projectFolderName(for: configuration.workspaceURL.resolvingSymlinksInPath()),
                       directoryHint: .isDirectory)
            .appending(path: "\(configuration.providerSessionID.lowercased()).jsonl")
        let exists = FileManager.default.fileExists(atPath: target.path(percentEncoded: false))
        let hasMessages = extraResumableIDs.contains(configuration.providerSessionID.lowercased())
            || (exists && ((try? String(contentsOf: target, encoding: .utf8))?.contains(#""type":"user""#) == true))
        if configuration.forkSource == nil {
            if configuration.resumesExistingSession {
                if !hasMessages {
                    let message = "No conversation found with session ID: \(configuration.providerSessionID)"
                    let frame: JSONValue = .object([
                        "type": .string("result"),
                        "subtype": .string("error_during_execution"),
                        "is_error": .bool(true),
                        "startup_failure_reason": .string("resume_target_not_found"),
                        "errors": .array([.string(message)])
                    ])
                    continuation.yield(ClaudeRawFrame(value: frame, data: Data()))
                    throw HarnessAdapterError.processExited(code: 1, message: message)
                }
            } else if exists {
                throw HarnessAdapterError.processExited(
                    code: 1,
                    message: "Error: Session ID \(configuration.providerSessionID) is already in use."
                )
            }
        }
        return .object(["models": .array([])])
    }

    func send(_ value: JSONValue) async throws {
        sentValues.append(value)
    }

    func messages() async -> AsyncStream<ClaudeRawFrame> {
        stream
    }

    func stop() async {
        continuation.finish()
    }
}

private actor FrameOnlyMissingTransport: ClaudeTransport {
    private let errors: [String]
    private let stream: AsyncStream<ClaudeRawFrame>
    private let continuation: AsyncStream<ClaudeRawFrame>.Continuation

    init(errors: [String]) {
        self.errors = errors
        let pair = AsyncStream<ClaudeRawFrame>.makeStream()
        self.stream = pair.stream
        self.continuation = pair.continuation
    }

    func start(_ configuration: ClaudeLaunchConfiguration) async throws {}

    func request(_ value: JSONValue, id: String) async throws -> JSONValue {
        let frame: JSONValue = .object([
            "type": .string("result"),
            "subtype": .string("error_during_execution"),
            "is_error": .bool(true),
            "startup_failure_reason": .string("resume_target_not_found"),
            "errors": .array(errors.map(JSONValue.string))
        ])
        continuation.yield(ClaudeRawFrame(value: frame, data: Data()))
        throw HarnessAdapterError.processExited(code: 1, message: "")
    }

    func send(_ value: JSONValue) async throws {}

    func messages() async -> AsyncStream<ClaudeRawFrame> {
        stream
    }

    func stop() async {
        continuation.finish()
    }
}

private final class SequencedTransportFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: [any ClaudeTransport]

    init(transports: [any ClaudeTransport]) {
        self.remaining = transports
    }

    func next() -> any ClaudeTransport {
        lock.withLock { remaining.removeFirst() }
    }
}

private actor FailingInitializeTransport: ClaudeTransport {
    private let stream: AsyncStream<ClaudeRawFrame>
    private let continuation: AsyncStream<ClaudeRawFrame>.Continuation

    init() {
        let pair = AsyncStream<ClaudeRawFrame>.makeStream()
        self.stream = pair.stream
        self.continuation = pair.continuation
    }

    func start(_ configuration: ClaudeLaunchConfiguration) async throws {}

    func request(_ value: JSONValue, id: String) async throws -> JSONValue {
        throw HarnessAdapterError.processExited(code: 1, message: "startup failure")
    }

    func send(_ value: JSONValue) async throws {}

    func messages() async -> AsyncStream<ClaudeRawFrame> {
        stream
    }

    func stop() async {
        continuation.finish()
    }
}
