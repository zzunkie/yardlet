import Foundation
import XCTest
@testable import NativeHarnessClient

final class ComposerAttachmentParityTests: XCTestCase {
    private func makeImage(_ name: String, bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47]) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "nhc-attachment-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: name)
        try Data(bytes).write(to: url)
        return url
    }

    private func makeExecutable(_ name: String, version: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "nhc-runtime-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: name)
        try Data("#!/bin/sh\necho '\(version)'\n".utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: url.path(percentEncoded: false)
        )
        return url
    }

    func testMentionsBecomePathLinesAndUnsupportedInputsAreReportedNotDropped() throws {
        let image = try makeImage("shot.png")
        let audio = URL(filePath: "/tmp/note.wav")
        let draft = CodexComposerDraft(inputs: [
            .text("look here"),
            .localImage(image, detail: .auto),
            .mention(name: "Package.swift", path: URL(filePath: "/repo/Package.swift")),
            .localAudio(audio),
            .skill(name: "review", path: URL(filePath: "/repo/.codex/skills/review"))
        ])

        let projection = HarnessUserInput.projecting(draft)

        XCTAssertEqual(projection.input.text, "look here")
        XCTAssertEqual(projection.input.images.map(\.mimeType), ["image/png"])
        XCTAssertEqual(projection.input.media.map(\.mimeType), ["audio/wav"])
        XCTAssertEqual(projection.input.promptText, "look here\n@/repo/Package.swift\n@/tmp/note.wav")
        XCTAssertFalse(projection.carriesEverything)
        XCTAssertEqual(projection.unsupported, [
            .skill(name: "review", path: URL(filePath: "/repo/.codex/skills/review"))
        ])
    }

    func testTextOnlyInputProjectsToTheSamePromptTheTextSendAlwaysUsed() {
        let input = HarnessUserInput(text: "  hello  ")
        XCTAssertEqual(input.promptText, "hello")
        XCTAssertEqual(input.transcriptImages, [])
        XCTAssertFalse(input.hasAttachments)
    }

    func testTextOnlySubmissionsKeepEachHarnessWireShape() {
        let claude = ClaudeProtocol.userMessage(text: "hello", images: [], sessionID: "session-1")
        XCTAssertEqual(claude, ClaudeProtocol.userMessage("hello", sessionID: "session-1"))
        XCTAssertEqual(claude["message"]?["content"]?.stringValue, "hello")

        let acp = ACPProtocol.prompt(
            id: 1,
            providerSessionID: "acp-1",
            text: "hello",
            images: []
        )
        XCTAssertEqual(acp, ACPProtocol.prompt(id: 1, providerSessionID: "acp-1", text: "hello"))
        let acpBlocks = acp["params"]?["prompt"]?.arrayValue ?? []
        XCTAssertEqual(acpBlocks.count, 1)
        XCTAssertEqual(acpBlocks.first?["type"]?.stringValue, "text")

        let pi = PiRPCProtocol.prompt(id: "prompt-1", text: "hello", images: [])
        XCTAssertEqual(pi, PiRPCProtocol.prompt(id: "prompt-1", text: "hello"))
        XCTAssertNil(pi["images"])
    }

    func testClaudeSendsABase64ImageBlockBesideTheTextBlock() async throws {
        let image = try makeImage("shot.png")
        let transport = FakeClaudeTransport()
        let adapter = ClaudeAdapter(
            executableURL: URL(filePath: "/tmp/fake-claude"),
            transportFactory: { _ in transport }
        )
        let handle = try await adapter.createSession(
            CreateHarnessSessionRequest(
                localSessionID: UUID(),
                workspaceURL: URL(filePath: "/tmp/workspace"),
                initialPrompt: nil
            )
        )

        try await adapter.send(
            HarnessUserInput(
                text: "describe this",
                images: [HarnessUserInput.ImageAttachment(url: image, mimeType: "image/png")],
                mentions: [URL(filePath: "/repo/README.md")]
            ),
            to: handle
        )

        let sent = await transport.sentValues
        let message = try XCTUnwrap(sent.last)
        let content = try XCTUnwrap(message["message"]?["content"]?.arrayValue)
        XCTAssertEqual(content.count, 2)
        XCTAssertEqual(content.first?["type"]?.stringValue, "text")
        XCTAssertEqual(content.first?["text"]?.stringValue, "describe this\n@/repo/README.md")
        XCTAssertEqual(content.last?["type"]?.stringValue, "image")
        XCTAssertEqual(content.last?["source"]?["type"]?.stringValue, "base64")
        XCTAssertEqual(content.last?["source"]?["media_type"]?.stringValue, "image/png")
        XCTAssertEqual(
            content.last?["source"]?["data"]?.stringValue,
            try Data(contentsOf: image).base64EncodedString()
        )
        await adapter.close(handle)
    }

    func testACPSendsAnImageBlockOnlyWhenTheAgentAdvertisedPromptImages() async throws {
        let image = try makeImage("diagram.jpg", bytes: [0xFF, 0xD8, 0xFF])
        let advertising = FakeACPTransport(advertisesImagePrompts: true)
        let advertisingAdapter = ACPAdapter(
            kind: .grokBuild,
            executableURL: try makeExecutable("grok", version: "grok 1.0.30"),
            transportFactory: { advertising }
        )
        let advertisingHandle = try await advertisingAdapter.createSession(
            CreateHarnessSessionRequest(
                localSessionID: UUID(),
                workspaceURL: URL(filePath: "/tmp/acp-workspace"),
                initialPrompt: nil
            )
        )
        let attachment = HarnessUserInput(
            text: "review",
            images: [HarnessUserInput.ImageAttachment(url: image, mimeType: "image/jpeg")]
        )

        try await advertisingAdapter.send(attachment, to: advertisingHandle)
        try await waitUntil { await advertising.requestMethods.contains("session/prompt") }
        let advertisingRequests = await advertising.requestValues
        let prompt = try XCTUnwrap(
            advertisingRequests.last { $0["method"]?.stringValue == "session/prompt" }
        )
        let blocks = try XCTUnwrap(prompt["params"]?["prompt"]?.arrayValue)
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(blocks.first?["text"]?.stringValue, "review")
        XCTAssertEqual(blocks.last?["type"]?.stringValue, "image")
        XCTAssertEqual(blocks.last?["mimeType"]?.stringValue, "image/jpeg")
        XCTAssertEqual(
            blocks.last?["data"]?.stringValue,
            try Data(contentsOf: image).base64EncodedString()
        )
        let advertisedRuntime = try await advertisingAdapter.probeRuntime()
        XCTAssertTrue(advertisedRuntime.capabilities.acceptsImages)

        let silent = FakeACPTransport()
        let silentAdapter = ACPAdapter(
            kind: .kimiCode,
            executableURL: URL(filePath: "/tmp/fake-kimi"),
            transportFactory: { silent }
        )
        let silentHandle = try await silentAdapter.createSession(
            CreateHarnessSessionRequest(
                localSessionID: UUID(),
                workspaceURL: URL(filePath: "/tmp/acp-workspace"),
                initialPrompt: nil
            )
        )
        do {
            try await silentAdapter.send(attachment, to: silentHandle)
            XCTFail("Expected an agent without promptCapabilities.image to refuse the attachment")
        } catch let error as HarnessAdapterError {
            guard case let .capabilityUnavailable(message) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertTrue(message.contains("Kimi Code"))
        }
        let silentMethods = await silent.requestMethods
        XCTAssertFalse(silentMethods.contains("session/prompt"))

        await advertisingAdapter.close(advertisingHandle)
        await silentAdapter.close(silentHandle)
    }

    func testPiSendsImagesBesideTheMessage() async throws {
        let image = try makeImage("shot.png")
        let sessionFile = "/tmp/pi-sessions/\(UUID().uuidString).jsonl"
        let transport = FakePiRPCTransport(sessionFile: sessionFile)
        let adapter = PiRPCAdapter(
            kind: .pi,
            executableURL: URL(filePath: "/tmp/fake-pi"),
            transportFactory: { _ in transport }
        )
        let handle = try await adapter.createSession(
            CreateHarnessSessionRequest(
                localSessionID: UUID(),
                workspaceURL: URL(filePath: "/tmp/pi-workspace"),
                initialPrompt: nil
            )
        )

        try await adapter.send(
            HarnessUserInput(
                text: "look",
                images: [HarnessUserInput.ImageAttachment(url: image, mimeType: "image/png")]
            ),
            to: handle
        )
        try await waitUntil { await transport.requestTypes.contains("prompt") }

        let piRequests = await transport.requestValues
        let prompt = try XCTUnwrap(
            piRequests.last { $0["type"]?.stringValue == "prompt" }
        )
        XCTAssertEqual(prompt["message"]?.stringValue, "look")
        let images = try XCTUnwrap(prompt["images"]?.arrayValue)
        XCTAssertEqual(images.count, 1)
        XCTAssertEqual(images.first?["type"]?.stringValue, "image")
        XCTAssertEqual(images.first?["mimeType"]?.stringValue, "image/png")
        XCTAssertEqual(
            images.first?["data"]?.stringValue,
            try Data(contentsOf: image).base64EncodedString()
        )
        await adapter.close(handle)
    }

    func testAHarnessWithoutImageInputRefusesTheAttachmentInsteadOfSendingTextOnly() async throws {
        let adapter = TextOnlyStubAdapter(kind: .cursorAgent)
        let handle = HarnessSessionHandle(
            harness: .cursorAgent,
            localSessionID: UUID(),
            providerSessionID: "cursor-1",
            workspaceURL: URL(filePath: "/tmp/workspace")
        )

        do {
            try await adapter.send(
                HarnessUserInput(
                    text: "look",
                    images: [
                        HarnessUserInput.ImageAttachment(
                            url: URL(filePath: "/tmp/shot.png"),
                            mimeType: "image/png"
                        )
                    ]
                ),
                to: handle
            )
            XCTFail("Expected a harness without image input to refuse the attachment")
        } catch let error as HarnessAdapterError {
            guard case let .capabilityUnavailable(message) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertTrue(message.contains("Cursor"))
        }
        let sent = await adapter.sentPrompts
        XCTAssertTrue(sent.isEmpty)

        try await adapter.send(HarnessUserInput(text: "hello"), to: handle)
        let afterText = await adapter.sentPrompts
        XCTAssertEqual(afterText, ["hello"])
    }

    func testYHPCarriesAnAttachmentToTheLegacyAdapterAndWithholdsImagesWhenTheRuntimeDoesNot()
        async throws {
        let carrying = RecordingImageAdapter(kind: .pi, acceptsImages: true)
        let adapter = YHPCompatibilityAdapter(
            adapter: carrying,
            manifest: HarnessProtocolCompatibilityManifest.piRPC(.pi)
        )
        let localID = UUID()
        let handle = try await adapter.createSession(
            CreateHarnessSessionRequest(
                localSessionID: localID,
                workspaceURL: URL(filePath: "/tmp/workspace"),
                initialPrompt: nil
            )
        )
        try await adapter.send(
            HarnessUserInput(
                text: "look",
                images: [
                    HarnessUserInput.ImageAttachment(
                        url: URL(filePath: "/tmp/shot.png"),
                        mimeType: "image/png"
                    )
                ],
                mentions: [URL(filePath: "/repo/README.md")]
            ),
            to: handle
        )

        let carriedInputs = await carrying.sentInputs
        let received = try XCTUnwrap(carriedInputs.last)
        XCTAssertEqual(received.text, "look")
        XCTAssertEqual(received.mentions, [URL(filePath: "/repo/README.md")])
        XCTAssertEqual(received.promptText, "look\n@/repo/README.md")
        XCTAssertEqual(received.images.map(\.mimeType), ["image/png"])
        XCTAssertEqual(
            received.images.map { $0.url.path(percentEncoded: false) },
            ["/tmp/shot.png"]
        )
        let carryingRuntime = try await adapter.probeRuntime()
        XCTAssertTrue(carryingRuntime.capabilities.acceptsImages)

        let silent = RecordingImageAdapter(kind: .kimiCode, acceptsImages: false)
        let silentAdapter = YHPCompatibilityAdapter(
            adapter: silent,
            manifest: HarnessProtocolCompatibilityManifest.acp(.kimiCode)
        )
        let silentRuntime = try await silentAdapter.probeRuntime()
        XCTAssertFalse(silentRuntime.capabilities.acceptsImages)
    }

    func testComposerAttachmentControlsFollowTheProtocolNotTheHarnessName() {
        for harness in [HarnessKind.codex, .claudeCode, .pi, .museCode] {
            XCTAssertEqual(
                HarnessComposerInputPolicy(harness: harness).imageSupport,
                .always,
                "\(harness) carries image input"
            )
            XCTAssertTrue(HarnessComposerInputPolicy(harness: harness).showsAttachmentControl)
            XCTAssertTrue(HarnessComposerInputPolicy(harness: harness).showsMentionControl)
        }
        for harness in [HarnessKind.grokBuild, .openCode, .antigravityCLI, .kimiCode, .hermes, .kiroCLI] {
            XCTAssertEqual(
                HarnessComposerInputPolicy(harness: harness).imageSupport,
                .negotiated,
                "\(harness) negotiates image input with its agent"
            )
            XCTAssertTrue(HarnessComposerInputPolicy(harness: harness).showsAttachmentControl)
            XCTAssertTrue(HarnessComposerInputPolicy(harness: harness).showsMentionControl)
        }
        for harness in [HarnessKind.cursorAgent] {
            let policy = HarnessComposerInputPolicy(harness: harness)
            XCTAssertEqual(policy.imageSupport, .unavailable, "\(harness) has no image input")
            XCTAssertFalse(policy.showsAttachmentControl)
            XCTAssertFalse(policy.showsMentionControl)
        }
        XCTAssertTrue(HarnessComposerInputPolicy(harness: .codex).acceptsAudioAttachments)
        XCTAssertFalse(HarnessComposerInputPolicy(harness: .claudeCode, negotiatedAudioInput: true).acceptsAudioAttachments)
        XCTAssertTrue(HarnessComposerInputPolicy(harness: .antigravityCLI, negotiatedAudioInput: true).acceptsAudioAttachments)
        for answer in [false, nil] as [Bool?] {
            let policy = HarnessComposerInputPolicy(harness: .antigravityCLI, negotiatedAudioInput: answer)
            XCTAssertFalse(policy.acceptsAudioAttachments)
            let draft = CodexComposerDraft(inputs: [.text("listen"), .localAudio(URL(filePath: "/tmp/note.m4a"))])
            XCTAssertEqual(policy.submission(for: draft), .refuse(policy.attachmentRefusalNotice))
            let dropped = ComposerAttachmentIntake.inputs(forFiles: [URL(filePath: "/tmp/note.m4a")], policy: policy,
                                                          isDirectory: { _ in false })
            XCTAssertEqual(dropped.inputs, [.mention(name: "note.m4a", path: URL(filePath: "/tmp/note.m4a"))])
        }
        let listening = HarnessComposerInputPolicy(harness: .antigravityCLI, negotiatedAudioInput: true)
        let dropped = ComposerAttachmentIntake.inputs(
            forFiles: [URL(filePath: "/tmp/note.m4a"), URL(filePath: "/tmp/paper.pdf")], policy: listening,
            isDirectory: { _ in false })
        XCTAssertEqual(dropped.inputs, [.localAudio(URL(filePath: "/tmp/note.m4a")),
                                        .mention(name: "paper.pdf", path: URL(filePath: "/tmp/paper.pdf"))])
        guard case let .send(input) = listening.submission(for: CodexComposerDraft(inputs: [.text("listen")] + dropped.inputs))
        else { return XCTFail("Expected the sound to be carried") }
        XCTAssertEqual(input.media.map(\.mimeType), ["audio/mp4"])
        XCTAssertEqual(input.mentions, [URL(filePath: "/tmp/paper.pdf")])
    }

    func testACPSendsSoundAsAnAudioBlockAndEmbedsPDFAndVideoOnlyWhenTheAgentOffersMedia() async throws {
        let sound = try makeImage("note.m4a", bytes: [1, 2, 3])
        let paper = try makeImage("paper.pdf", bytes: Array("%PDF-1.4".utf8))
        let clip = try makeImage("clip.mov", bytes: [4, 5])
        let notes = URL(filePath: "/repo/notes.md")
        let input = HarnessUserInput(
            text: "look",
            media: [try XCTUnwrap(HarnessUserInput.MediaAttachment(url: sound))],
            mentions: [paper, notes, clip]
        )
        func promptBlocks(_ transport: FakeACPTransport) async throws -> [JSONValue] {
            let adapter = YHPProviderCompatibilityAdapter(
                adapter: ACPAdapter(kind: .antigravityCLI, executableURL: URL(filePath: "/tmp/agy"),
                                    transportFactory: { transport }),
                manifest: HarnessProtocolCompatibilityManifest.acp(.antigravityCLI))
            let handle = try await adapter.createSession(CreateHarnessSessionRequest(
                localSessionID: UUID(), workspaceURL: URL(filePath: "/tmp/acp-workspace"), initialPrompt: nil))
            try await adapter.send(input, to: handle)
            try await waitUntil { await transport.requestMethods.contains("session/prompt") }
            let prompt = await transport.requestValues.last { $0["method"]?.stringValue == "session/prompt" }
            await adapter.close(handle)
            return prompt?["params"]?["prompt"]?.arrayValue ?? []
        }

        let blocks = try await promptBlocks(FakeACPTransport(advertisesMediaPrompts: true))
        XCTAssertEqual(blocks.map { $0["type"]?.stringValue }, ["text", "resource", "resource", "audio"])
        XCTAssertEqual(blocks[0]["text"]?.stringValue, "look\n@/repo/notes.md")
        XCTAssertEqual(blocks[1]["resource"]?["uri"]?.stringValue, paper.standardizedFileURL.absoluteString)
        XCTAssertEqual(blocks[1]["resource"]?["mimeType"]?.stringValue, "application/pdf")
        XCTAssertEqual(blocks[1]["resource"]?["blob"]?.stringValue, Data("%PDF-1.4".utf8).base64EncodedString())
        XCTAssertEqual(blocks[2]["resource"]?["mimeType"]?.stringValue, "video/quicktime")
        XCTAssertEqual(blocks[3]["mimeType"]?.stringValue, "audio/mp4")
        XCTAssertEqual(blocks[3]["data"]?.stringValue, Data([1, 2, 3]).base64EncodedString())

        let earlier = try await promptBlocks(FakeACPTransport())
        XCTAssertEqual(earlier.map { $0["type"]?.stringValue }, ["text"])
        XCTAssertEqual(earlier.first?["text"]?.stringValue, input.promptText)
    }

    @MainActor
    func testRetryAfterClaudeFailedToStartSendsTheSavedFirstMessageAndAttachmentsOnce() async throws {
        let image = try makeImage("shot.png")
        let cli = try makeExecutable("claude", version: "2.1.291 (Claude Code)")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("ClaudeStartupRetry")))
        let sessions = InMemorySessionRepository()
        func openModel(_ transport: FakeClaudeTransport) async -> AppModel {
            let model = AppModel(
                store: SessionStore(repository: sessions),
                runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
                registry: HarnessRegistry { _, url in
                    YHPProviderCompatibilityAdapter(
                        adapter: ClaudeAdapter(executableURL: url, transportFactory: { _ in transport }),
                        manifest: HarnessProtocolCompatibilityManifest.claude())
                },
                codexQueueRepository: UserDefaultsCodexQueueRepository(defaults: defaults),
                preferences: defaults, transcriptRepository: UserDefaultsTranscriptRepository(defaults: defaults)
            )
            await model.restoreIndex()
            return model
        }

        let failed = FakeClaudeTransport(initializeResponse: .null)
        let first = await openModel(failed)
        let readme = image.deletingLastPathComponent().appending(path: "README.md")
        try Data("Parser".utf8).write(to: readme)
        let attachments: [CodexUserInput] = [
            .localImage(image, detail: .auto), .mention(name: "README.md", path: readme)
        ]
        let created = await first.createSession(
            harness: .claudeCode, workspaceURL: image.deletingLastPathComponent(), runtimeExecutableURL: cli,
            title: "First message", initialPrompt: "Fix the tests", initialAttachments: attachments)
        XCTAssertNil(created)
        let originalSends = await failed.sentValues
        XCTAssertTrue(originalSends.isEmpty)
        await first.shutdown()

        let transport = FakeClaudeTransport()
        let model = await openModel(transport)
        addTeardownBlock { await model.shutdown() }
        let task = try XCTUnwrap(model.store.sessions.first)
        XCTAssertNil(task.providerSessionID)
        let item = try XCTUnwrap(model.followUps.queue(for: task.id).first)
        XCTAssertEqual(item.state, .failed)
        XCTAssertEqual(item.draft.inputs, [.text("Fix the tests")] + attachments)
        let text = "Fix the tests\n@\(readme.path(percentEncoded: false))"
        let message = TranscriptEntryContent.user(text: text, images: [.init(url: image.standardizedFileURL)])
        func messages() -> [TranscriptEntryContent] {
            (model.transcriptBySessionID[task.id] ?? []).compactMap { entry in
                if case .user = entry.content { return entry.content }
                return nil
            }
        }
        XCTAssertEqual(messages(), [message])

        model.retryQueued(item.id, for: task)
        try await waitUntil { model.followUps.queue(for: task.id).isEmpty }
        let sent = await transport.sentValues
        XCTAssertEqual(sent.count, 1)
        let blocks = try XCTUnwrap(sent.first?["message"]?["content"]?.arrayValue)
        XCTAssertEqual(blocks.map { $0["type"]?.stringValue }, ["text", "image"])
        XCTAssertEqual(blocks.first?["text"]?.stringValue, text)
        XCTAssertEqual(blocks.last?["source"]?["data"]?.stringValue, try Data(contentsOf: image).base64EncodedString())
        XCTAssertEqual(messages(), [message])
        XCTAssertEqual(model.transcriptBySessionID[task.id]?.last?.content, message)
    }

    @MainActor
    func testAMessageAndAQueuedOneCarryTheirFilesFromTheAppToTheAgent() async throws {
        let sound = try makeImage("note.wav", bytes: [1, 2])
        let paper = try makeImage("paper.pdf", bytes: Array("%PDF".utf8))
        let root = sound.deletingLastPathComponent()
        let agy = try makeExecutable("agy", version: "1.5.27")
        let transport = FakeACPTransport(advertisesMediaPrompts: true, exposesAntigravity: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("AttachmentParityMedia")))
        let model = AppModel(
            store: SessionStore(repository: InMemorySessionRepository()),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
            registry: HarnessRegistry { _, _ in
                YHPProviderCompatibilityAdapter(
                    adapter: ACPAdapter(kind: .antigravityCLI, executableURL: agy,
                                        transportFactory: { transport }),
                    manifest: HarnessProtocolCompatibilityManifest.acp(.antigravityCLI))
            },
            codexQueueRepository: UserDefaultsCodexQueueRepository(defaults: defaults, keyPrefix: "queue."),
            preferences: defaults,
            restoresIndexOnLaunch: false
        )
        addTeardownBlock { await model.shutdown() }
        let created = await model.createSession(harness: .antigravityCLI, workspaceURL: root,
                                                runtimeExecutableURL: agy, title: "Media")
        let task = try XCTUnwrap(created, model.errorBySessionID.values.first ?? "Missing task")
        let input = HarnessUserInput(text: "listen", media: [try XCTUnwrap(.init(url: sound))], mentions: [paper])
        func lastPrompt() async -> [JSONValue] {
            let prompt = await transport.requestValues.last { $0["method"]?.stringValue == "session/prompt" }
            return prompt?["params"]?["prompt"]?.arrayValue ?? []
        }

        await model.send(input, to: task)
        try await waitUntil { await transport.pendingPromptCount == 1 }
        let sent = await lastPrompt()
        XCTAssertEqual(sent.map { $0["type"]?.stringValue }, ["text", "resource", "audio"])
        XCTAssertEqual(sent.first?["text"]?.stringValue, "listen")
        XCTAssertEqual(sent[1]["resource"]?["mimeType"]?.stringValue, "application/pdf")
        XCTAssertEqual(sent[2]["data"]?.stringValue, Data([1, 2]).base64EncodedString())

        let queued = CodexComposerDraft(input)
        XCTAssertEqual(HarnessUserInput.projecting(queued).input, input)
        model.followUps.append(QueuedFollowUp(draft: queued), to: task.id)
        await transport.completePrompt()
        try await waitUntil { await transport.requestValues.filter { $0["method"]?.stringValue == "session/prompt" }.count == 2 }
        let next = await lastPrompt()
        XCTAssertEqual(next.map { $0["type"]?.stringValue }, ["text", "resource", "audio"])
        XCTAssertEqual(next.first?["text"]?.stringValue, "listen")
        await transport.completePrompt()
    }

    func testMediaThatCannotGoEmbeddedStaysAPathLine() throws {
        let sound = try makeImage("a.wav", bytes: [1])
        let empty = try makeImage("empty.pdf", bytes: [])
        let large = try makeImage("large.mp4", bytes: [0])
        let handle = try FileHandle(forWritingTo: large)
        try handle.truncate(atOffset: UInt64(ACPPromptContent.maximumMediaBytes + 1))
        try handle.close()
        let link = sound.deletingLastPathComponent().appending(path: "link.wav")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: sound)
        let input = HarnessUserInput(text: "", mentions: [sound, empty, large, link, sound.deletingLastPathComponent()])

        let audioOnly = ACPPromptContent.prepare(input, support: ACPPromptMediaSupport(
            promptCapabilities: .object(["audio": .bool(true), "embeddedContext": .bool(false)])))
        XCTAssertEqual(audioOnly.media.map(\.url), [sound.standardizedFileURL])
        XCTAssertEqual(audioOnly.text, HarnessUserInput(text: "", mentions: Array(input.mentions.dropFirst())).promptText)
        XCTAssertEqual(ACPPromptMediaSupport(promptCapabilities: .object(["embeddedContext": .bool(true)])), .none)

        let full = ACPPromptMediaSupport(audio: true, embeddedMedia: true)
        XCTAssertEqual(ACPPromptContent.prepare(input, support: full).media.map(\.url), [sound.standardizedFileURL])

        let clips = (1...3).map { URL(filePath: "/tmp/clip\($0).mp4") }
        var limits: [Int] = []
        let budgeted = ACPPromptContent.prepare(HarnessUserInput(text: "", mentions: clips), support: full) { _, limit in
            limits.append(limit)
            return limit >= 20_000_000 ? Data(count: 20_000_000) : nil
        }
        XCTAssertEqual(limits, [20_000_000, 20_000_000, 10_000_000])
        XCTAssertEqual(budgeted.media.map(\.url), Array(clips.prefix(2)))
        XCTAssertEqual(budgeted.text, "@/tmp/clip3.mp4")
    }

    func testTheNegotiatedImageAnswerReachesTheSessionCapabilityStateAndDecidesThePlusButton()
        async throws {
        let unasked = HarnessComposerInputPolicy(harness: .kimiCode, negotiatedImageInput: nil)
        XCTAssertTrue(unasked.showsAttachmentControl)
        XCTAssertTrue(unasked.showsMentionControl)

        let silent = FakeACPTransport()
        let silentAdapter = ACPAdapter(
            kind: .kimiCode,
            executableURL: URL(filePath: "/tmp/fake-kimi"),
            transportFactory: { silent }
        )
        let silentHandle = try await silentAdapter.createSession(
            CreateHarnessSessionRequest(
                localSessionID: UUID(),
                workspaceURL: URL(filePath: "/tmp/acp-workspace"),
                initialPrompt: nil
            )
        )
        let silentState = try await silentAdapter.providerCapabilities(for: silentHandle)
        XCTAssertEqual(silentState.acceptsImageInput, false)

        let refusing = HarnessComposerInputPolicy(
            harness: .kimiCode,
            negotiatedImageInput: silentState.acceptsImageInput
        )
        XCTAssertFalse(refusing.showsAttachmentControl, "A settled no takes `+` away")
        XCTAssertTrue(
            refusing.showsMentionControl,
            "A mention travels as a path line, so a settled no does not take `@`"
        )

        let image = try makeImage("shot.png")
        let draft = CodexComposerDraft(inputs: [.text("ship it"), .localImage(image, detail: .auto)])
        guard case let .refuse(notice) = refusing.submission(for: draft) else {
            return XCTFail("Expected an agent that declined images to refuse the attachment")
        }
        XCTAssertEqual(notice, refusing.attachmentRefusalNotice)

        let advertising = FakeACPTransport(advertisesImagePrompts: true)
        let advertisingAdapter = ACPAdapter(
            kind: .kimiCode,
            executableURL: URL(filePath: "/tmp/fake-kimi"),
            transportFactory: { advertising }
        )
        let advertisingHandle = try await advertisingAdapter.createSession(
            CreateHarnessSessionRequest(
                localSessionID: UUID(),
                workspaceURL: URL(filePath: "/tmp/acp-workspace"),
                initialPrompt: nil
            )
        )
        let advertisingState = try await advertisingAdapter.providerCapabilities(
            for: advertisingHandle
        )
        XCTAssertEqual(advertisingState.acceptsImageInput, true)
        let carrying = HarnessComposerInputPolicy(
            harness: .kimiCode,
            negotiatedImageInput: advertisingState.acceptsImageInput
        )
        XCTAssertTrue(carrying.showsAttachmentControl)
        guard case .send = carrying.submission(for: draft) else {
            return XCTFail("Expected an agent that advertised images to carry the attachment")
        }

        XCTAssertTrue(
            HarnessComposerInputPolicy(harness: .claudeCode, negotiatedImageInput: false)
                .showsAttachmentControl
        )

        await silentAdapter.close(silentHandle)
        await advertisingAdapter.close(advertisingHandle)
    }

    func testTheACPRouteTheAppShipsCarriesTheNegotiatedImageAnswerAcrossYHP() async throws {
        let transport = FakeACPTransport()
        let routed: any HarnessAdapter = YHPProviderCompatibilityAdapter(
            adapter: ACPAdapter(
                kind: .kimiCode,
                executableURL: URL(filePath: "/tmp/fake-kimi"),
                transportFactory: { transport }
            ),
            manifest: HarnessProtocolCompatibilityManifest.acp(.kimiCode)
        )
        let localSessionID = UUID()
        let handle = try await routed.createSession(
            CreateHarnessSessionRequest(
                localSessionID: localSessionID,
                workspaceURL: URL(filePath: "/tmp/acp-workspace"),
                initialPrompt: nil
            )
        )

        let reporting = try XCTUnwrap(routed as? any HarnessImageInputReporting)
        let answer = await reporting.acceptsImageInput(for: localSessionID)
        XCTAssertEqual(answer, false, "The wrapper must not swallow the agent's own answer")
        let audioAnswer = await reporting.acceptsAudioInput(for: localSessionID)
        XCTAssertEqual(audioAnswer, false)

        let provider = try XCTUnwrap(routed as? any ProviderCapabilityProviding)
        let state = try await provider.providerCapabilities(for: handle)
        XCTAssertEqual(
            state.acceptsImageInput,
            false,
            "The YHP option catalog is rebuilt, so the answer has to be laid back on"
        )
        XCTAssertEqual(state.acceptsAudioInput, false)
        await routed.close(handle)
    }

    func testARestoredAttachmentOnAHarnessWithoutImageInputIsReportedNotDropped() throws {
        let image = try makeImage("shot.png")
        let draft = CodexComposerDraft(inputs: [
            .text("ship it"),
            .localImage(image, detail: .auto)
        ])

        let refused = HarnessComposerInputPolicy(harness: .cursorAgent).submission(for: draft)
        guard case let .refuse(notice) = refused else {
            return XCTFail("Expected Cursor Agent to refuse a restored image attachment")
        }
        XCTAssertEqual(
            notice,
            L10n.format(
                "%@ cannot send this attachment. Remove it to send the message.",
                HarnessKind.cursorAgent.displayName
            )
        )

        guard case let .send(input) = HarnessComposerInputPolicy(harness: .claudeCode)
            .submission(for: draft) else {
            return XCTFail("Expected Claude Code to carry the image attachment")
        }
        XCTAssertEqual(input.text, "ship it")
        XCTAssertEqual(input.images.map(\.mimeType), ["image/png"])

        guard case let .send(textOnly) = HarnessComposerInputPolicy(harness: .cursorAgent)
            .submission(for: CodexComposerDraft(inputs: [.text("ship it")])) else {
            return XCTFail("Expected a text-only draft to send everywhere")
        }
        XCTAssertEqual(textOnly.promptText, "ship it")

        guard case let .send(mentioned) = HarnessComposerInputPolicy(harness: .cursorAgent)
            .submission(for: CodexComposerDraft(inputs: [
                .text("ship it"),
                .mention(name: "README.md", path: URL(filePath: "/repo/README.md"))
            ])) else {
            return XCTFail("Expected a mention to travel as text")
        }
        XCTAssertEqual(mentioned.promptText, "ship it\n@/repo/README.md")
    }
}

private actor TextOnlyStubAdapter: HarnessAdapter {
    nonisolated let kind: HarnessKind
    private(set) var sentPrompts: [String] = []

    init(kind: HarnessKind) { self.kind = kind }

    func probeRuntime() async throws -> HarnessRuntimeDescriptor {
        HarnessRuntimeDescriptor(
            harness: kind,
            executableURL: URL(filePath: "/tmp/stub"),
            version: "stub",
            capabilities: .unavailable,
            fingerprint: "stub"
        )
    }

    func createSession(_ request: CreateHarnessSessionRequest) async throws
        -> HarnessSessionHandle {
        HarnessSessionHandle(
            harness: kind,
            localSessionID: request.localSessionID,
            providerSessionID: "stub-session",
            workspaceURL: request.workspaceURL
        )
    }

    func resumeSession(
        providerSessionID: String,
        localSessionID: UUID,
        workspaceURL: URL
    ) async throws -> HarnessSessionHandle {
        HarnessSessionHandle(
            harness: kind,
            localSessionID: localSessionID,
            providerSessionID: providerSessionID,
            workspaceURL: workspaceURL
        )
    }

    func send(_ prompt: String, to session: HarnessSessionHandle) async throws {
        sentPrompts.append(prompt)
    }

    func interrupt(_ session: HarnessSessionHandle) async throws {}

    func respond(
        to permissionRequestID: String,
        decision: PermissionDecision,
        in session: HarnessSessionHandle
    ) async throws {}

    func events(for session: HarnessSessionHandle) async -> AsyncStream<HarnessEventEnvelope> {
        AsyncStream { $0.finish() }
    }

    func close(_ session: HarnessSessionHandle) async {}
}

private actor RecordingImageAdapter: HarnessAdapter {
    nonisolated let kind: HarnessKind
    private let acceptsImages: Bool
    private var continuations: [UUID: AsyncStream<HarnessEventEnvelope>.Continuation] = [:]
    private(set) var sentPrompts: [String] = []
    private(set) var sentInputs: [HarnessUserInput] = []

    init(kind: HarnessKind, acceptsImages: Bool) {
        self.kind = kind
        self.acceptsImages = acceptsImages
    }

    func probeRuntime() async throws -> HarnessRuntimeDescriptor {
        HarnessRuntimeDescriptor(
            harness: kind,
            executableURL: URL(filePath: "/tmp/stub"),
            version: "stub",
            capabilities: HarnessCapabilities(
                canResume: true,
                canInterrupt: true,
                hasStructuredPermissions: true,
                hasStructuredActivities: true,
                hasPlans: true,
                acceptsImages: acceptsImages,
                hasSubagents: false
            ),
            fingerprint: "stub"
        )
    }

    func createSession(_ request: CreateHarnessSessionRequest) async throws
        -> HarnessSessionHandle {
        HarnessSessionHandle(
            harness: kind,
            localSessionID: request.localSessionID,
            providerSessionID: "stub-session",
            workspaceURL: request.workspaceURL
        )
    }

    func resumeSession(
        providerSessionID: String,
        localSessionID: UUID,
        workspaceURL: URL
    ) async throws -> HarnessSessionHandle {
        HarnessSessionHandle(
            harness: kind,
            localSessionID: localSessionID,
            providerSessionID: providerSessionID,
            workspaceURL: workspaceURL
        )
    }

    func send(_ prompt: String, to session: HarnessSessionHandle) async throws {
        sentPrompts.append(prompt)
    }

    func send(_ input: HarnessUserInput, to session: HarnessSessionHandle) async throws {
        sentInputs.append(input)
    }

    func interrupt(_ session: HarnessSessionHandle) async throws {}

    func respond(
        to permissionRequestID: String,
        decision: PermissionDecision,
        in session: HarnessSessionHandle
    ) async throws {}

    func events(for session: HarnessSessionHandle) async -> AsyncStream<HarnessEventEnvelope> {
        let pair = AsyncStream<HarnessEventEnvelope>.makeStream()
        continuations[session.localSessionID] = pair.continuation
        return pair.stream
    }

    func close(_ session: HarnessSessionHandle) async {
        continuations.removeValue(forKey: session.localSessionID)?.finish()
    }
}
