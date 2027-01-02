import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

@MainActor
class RemoteHarnessSwitchTestCase: XCTestCase {
    private var root: URL!
    private var wasOn = false

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "remote-switch-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        wasOn = NewDesign.isOn
        NewDesign.isOn = true
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root!) }
    }

    override func tearDown() async throws { NewDesign.isOn = wasOn }

    static let record = "<yardlet-context source=\"handoff\">Earlier</yardlet-context>"

    func open(_ id: String, in client: RemoteHostModel, offersSwitch: Bool = true) async throws {
        try await waitUntil { client.task(id) != nil && client.composerExtensions }
        client.select(.task(id))
        try await waitUntil { client.conversations[id]?.isLoaded == true }
        _ = await client.readComposerState(id)
        if offersSwitch { XCTAssertTrue(client.showsHarnessSwitch) }
    }

    func fixture(origin: HarnessKind = .claudeCode, target: HarnessKind = .codex, options: [String: String] = [:],
                         phase: PendingHarnessSwitch.Phase? = nil,
                         saves: SwitchSaveGate? = nil) throws -> (AppModel, SessionRecord, SwitchScriptedAdapter) {
        let runtime = root.appending(path: "runtime")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: runtime)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runtime.path)
        let began = Date().addingTimeInterval(-600)
        var record = SessionRecord(harness: origin, workspaceURL: root, runtimeExecutableURL: runtime, title: "Switch",
                                   createdAt: began, providerSessionID: "origin-1", providerOptions: options)
        if let phase {
            var chain = TaskSessionChain.starting(from: record, device: TaskSessionChain.thisDevice, at: began)
            _ = try chain.prepareSwitch(to: HarnessSwitchTarget(harness: target, runtimeExecutableURL: runtime), workspaceURL: root,
                                        options: nil, boundary: .start, context: "", device: TaskSessionChain.thisDevice,
                                        originContext: nil, at: Date().addingTimeInterval(-60))
            chain.noteHandoff(Self.record, carry: HarnessSwitchCarry(
                mode: .full, origin: origin, target: target, isReturn: false, returningAfter: nil, changedFiles: [], imagePaths: []))
            if phase != .prepared {
                chain.markSent(PendingSwitchSend(
                    targetHarness: target, targetProviderSessionID: "target-1",
                    targetStorageLocation: TaskStorageLocation(scope: .native, connection: nil, runtimeExecutableURL: runtime,
                                                               workspaceURL: root),
                    clientMessageUUID: UUID().uuidString.lowercased(), promptFingerprint: "x", startedAt: Date(),
                    receivedFirstReply: false, messageText: "Use plan A"))
                chain.pending?.phase = phase
            }
            record.sessionChain = chain
            if let entry = chain.entryInUse { record.use(entry) }
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteHarnessSwitch")))
        let adapter = SwitchScriptedAdapter(kind: target)
        let repository: any SessionRepository = saves.map { SwitchSaveFailingRepository(gate: $0) } ?? InMemorySessionRepository()
        let model = AppModel(
            store: SessionStore(sessions: [record], repository: repository),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
            registry: HarnessRegistry { _, _ in adapter },
            modelCatalogs: HarnessModelCatalogStore(locations: HarnessModelSettingsLocations(
                claudeConfigDirectory: root.appending(path: "claude"), codexHome: root.appending(path: "codex-home"),
                codexYardletHome: root.appending(path: "codex-yardlet")), environment: [:]),
            codexQueueRepository: UserDefaultsCodexQueueRepository(defaults: defaults), preferences: defaults,
            codexPendingRequestRepository: UserDefaultsCodexPendingServerRequestRepository(defaults: defaults),
            codexTimelineItemRepository: UserDefaultsCodexTimelineItemRepository(defaults: defaults),
            codexHistorySelectionRepository: UserDefaultsCodexHistorySelectionRepository(defaults: defaults),
            transcriptRepository: UserDefaultsTranscriptRepository(defaults: defaults),
            composerDraftRepository: InMemoryComposerDraftRepository(), sessionTitleResolver: { _ in nil },
            restoresIndexOnLaunch: false)
        model.connections.usesFixtureSnapshots = true
        addTeardownBlock { await model.shutdown() }
        for harness in [origin, target] { model.runtimeSelections.select(runtime, for: harness) }
        if phase == nil {
            model.mutateTranscript(for: record.id, publishImmediately: true) { builder in
                builder = TranscriptBuilder(entries: [
                    TranscriptEntry(createdAt: began, content: .user(text: "Fix the parser")),
                    TranscriptEntry(createdAt: began.addingTimeInterval(1), content: .assistant(text: "Fixed it.", isStreaming: false))
                ], limit: 100)
            }
        }
        return (model, record, adapter)
    }

    func connect(to host: AppModel) async throws -> (RemoteHostModel, RemoteServer, () -> Void) {
        let stack = try await LoopbackStack(name: "Mac Studio", bridge: AppModelRemoteBridge(model: host))
        let (client, close) = try await pair(with: stack)
        return (client, stack.server, {
            close()
            stack.stop()
        })
    }

    func pair(with stack: LoopbackStack) async throws -> (RemoteHostModel, () -> Void) {
        let ticket = await stack.server.openPairing()
        let link = try XCTUnwrap(RemoteSecurePairingURL(macKey: stack.identity.noise.publicKey, secret: ticket.secret,
                                                        name: "Mac Studio", hosts: ["127.0.0.1:\(stack.port)"]).url)
        let directory = RemoteHostDirectory(store: RemoteHostStore(fileURL: nil), keys: RemoteMemoryClientKeys(),
                                            hello: RemoteHandshakeHello(name: "MacBook Air", platform: "macos", appVersion: "test"))
        let paired = try await directory.pair(link: link.absoluteString)
        let client = try XCTUnwrap(directory.model(for: paired.id))
        return (client, { directory.close(paired.id) })
    }

    static func codexThread(asking text: String, at date: Date, id: String = "codex-thread", fails: Bool = false) throws -> CodexTaskState {
        let decoder = CodexTaskDecoder()
        var thread = try XCTUnwrap(decoder.thread(from: .object(["id": .string(id), "status": .object(["type": .string("idle")])])))
        thread.turns = [try XCTUnwrap(decoder.turn(from: .object([
            "id": .string("turn-1"), "status": .string(fails ? "failed" : "completed"),
            "error": fails ? .object(["message": .string("Overloaded"), "codexErrorInfo": .string("serverOverloaded")]) : .null,
            "startedAt": .integer(Int64(date.timeIntervalSince1970)),
            "items": .array([.object(["id": .string("u1"), "type": .string("userMessage"),
                                      "content": .array([.object(["type": .string("text"), "text": .string(text)])])])])
        ]), fallbackID: "turn-1"))]
        return CodexTaskState(thread: thread)
    }
}
