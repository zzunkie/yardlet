import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class HarnessSwitchArchiveTests: XCTestCase {
    private var root: URL!
    private var runtime: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "switch-archive-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root!) }
        runtime = root.appending(path: "runtime")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: runtime)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runtime.path)
    }

    func testSegmentReadsKeepTheTurnsTheyDoNotShow() async throws {
        let store = SQLiteConversationArchiveStore(inMemory: true)
        let taskID = UUID()
        try await store.enrollTask(ConversationArchiveTaskIdentity(taskID: taskID, harness: HarnessKind.codex.rawValue,
                                                                   providerSessionID: "thread", enrolledReason: .started))
        let origin = turn("Start in Claude", at: -600)
        _ = try await store.syncItems(taskID: taskID, items: ConversationArchiveProjection.records(from: origin),
                                      anchorKey: nil, droppedFromHead: 0, isFullSnapshot: true, timestamp: Date())
        let anchor = origin[1].id.uuidString
        let segment = (0..<25).flatMap { turn("Request \($0)", at: -500 + Double($0) * 10) }
        func sync(_ entries: [TranscriptEntry]) async throws {
            _ = try await store.syncItems(taskID: taskID, items: ConversationArchiveProjection.records(from: entries),
                                          anchorKey: anchor, droppedFromHead: 0, isFullSnapshot: false, timestamp: Date())
        }
        try await sync(segment)
        try await sync(Array(segment.suffix(20)))
        var revisions = try await store.loadItems(for: taskID).compactMap(\.payload.revision)
        XCTAssertEqual(revisions, [], "A read of the last turns keeps the earlier ones")

        try await sync(Array(segment.dropLast(2)))
        revisions = try await store.loadItems(for: taskID).compactMap(\.payload.revision)
        XCTAssertEqual(revisions.count, 1)
        XCTAssertEqual(revisions.first?.droppedCount, 2)
        XCTAssertEqual(revisions.first?.rewoundToKey, segment[segment.count - 3].id.uuidString)

        let coordinator = ConversationArchiveCoordinator(store: store, streamingDebounce: .zero)
        coordinator.enroll(ConversationArchiveTaskIdentity(taskID: taskID, harness: HarnessKind.codex.rawValue,
                                                           providerSessionID: "thread", enrolledReason: .opened))
        coordinator.startSegment(ConversationArchiveSegment(afterKey: anchor, startedAt: Date().addingTimeInterval(-500)),
                                 for: taskID)
        coordinator.syncTranscript(origin, change: nil, for: taskID)
        await coordinator.flushed()
        revisions = try await store.loadItems(for: taskID).compactMap(\.payload.revision)
        XCTAssertEqual(revisions.count, 1, "Nothing in the segment is no reason to empty it")
    }

    func testACodexTaskOpenedAfterASwitchKeepsItsArchive() async throws {
        let origin = turn("Start in Claude", at: -600)
        let codex = turn("Codex request", at: -50)
        var record = SessionRecord(harness: .claudeCode, workspaceURL: root, runtimeExecutableURL: runtime, title: "Switch",
                                   createdAt: Date().addingTimeInterval(-700), providerSessionID: "claude-origin")
        try move(&record, to: .codex, providerID: "thread-1", at: -100,
                 after: TaskArchiveBoundary(sequence: 2, itemKey: origin[1].id.uuidString))
        let model = try makeModel(record)
        model.mutateTranscript(for: record.id, publishImmediately: true) { builder in
            builder = TranscriptBuilder(entries: origin + turn("Codex request", at: -10), limit: 100)
        }
        await model.flushConversationArchive()
        try await model.conversationArchive.store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: record.id, harness: HarnessKind.codex.rawValue, providerSessionID: "thread-1", enrolledReason: .started))
        try await write(origin, to: model, task: record.id, after: nil)
        try await write(codex, to: model, task: record.id, after: origin[1].id.uuidString)
        model.prepareSessionChainsAtLaunch()

        model.noteConversationOpened(record.id)
        await model.flushConversationArchive()
        let items = try await model.conversationArchive.loadItems(for: record.id)
        XCTAssertEqual(items.compactMap(\.payload.revision), [])
        XCTAssertEqual(items.map(\.itemKey), (origin + codex).map(\.id.uuidString))

        model.mutateTranscript(for: record.id, publishImmediately: true) { $0.appendUser("Typed before the thread loads") }
        await model.flushConversationArchive()
        let after = try await model.conversationArchive.loadItems(for: record.id)
        XCTAssertEqual(after.map(\.itemKey), (origin + codex).map(\.id.uuidString))
    }

    func testTurnsMadeInTheOtherAppBetweenUsesAreAddedOnceAndArchived() async throws {
        try await addOnceAndArchive(madeAt: -250)
    }

    func testATurnMissedInAnEarlierUseIsAddedOnceAndArchived() async throws {
        try await addOnceAndArchive(madeAt: -420)
    }

    private func addOnceAndArchive(madeAt made: TimeInterval) async throws {
        let claude = turn("Start in Claude", at: -590)
        let pi = turn("Pi one", at: -450)
        let back = turn("Back in Claude", at: -350)
        let piFile = root.appending(path: "pi.jsonl")
        var record = SessionRecord(harness: .claudeCode, workspaceURL: root, runtimeExecutableURL: runtime, title: "Switch",
                                   createdAt: Date().addingTimeInterval(-600), providerSessionID: "claude-origin")
        try move(&record, to: .pi, providerID: piFile.path, at: -500,
                 after: TaskArchiveBoundary(sequence: 2, itemKey: claude[1].id.uuidString))
        try move(&record, to: .claudeCode, providerID: nil, at: -400,
                 after: TaskArchiveBoundary(sequence: 4, itemKey: pi[1].id.uuidString))
        try move(&record, to: .pi, providerID: nil, at: -100,
                 after: TaskArchiveBoundary(sequence: 6, itemKey: back[1].id.uuidString))
        XCTAssertEqual(record.providerSessionID, piFile.path)
        try piSession([("Pi one", -450), ("Made in the Pi app", made)]).write(to: piFile)
        let model = try makeModel(record)
        try await model.conversationArchive.store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: record.id, harness: HarnessKind.pi.rawValue, providerSessionID: piFile.path, enrolledReason: .started))
        try await write(claude, to: model, task: record.id, after: nil)
        try await write(pi, to: model, task: record.id, after: claude[1].id.uuidString)
        try await write(back, to: model, task: record.id, after: pi[1].id.uuidString)
        let written = try await model.conversationArchive.loadItems(for: record.id)
        XCTAssertEqual(written.map(\.sequence), Array(1...6))
        model.prepareSessionChainsAtLaunch()

        for _ in 0..<2 {
            await model.readNativeAppTurns(of: try XCTUnwrap(model.store.session(record.id)))
            await model.flushConversationArchive()
        }
        let shown = (model.transcriptBySessionID[record.id] ?? []).filter { $0.content == .user(text: "Made in the Pi app") }
        XCTAssertEqual(shown.count, 1)
        let items = try await model.conversationArchive.loadItems(for: record.id)
        XCTAssertEqual(items.filter { $0.payload.text == "Made in the Pi app" }.count, 1)
        XCTAssertEqual(items.compactMap(\.payload.revision), [])
        XCTAssertEqual(items.prefix(6).map(\.itemKey), (claude + pi + back).map(\.id.uuidString))
    }

    func testAChainedReplayAddsToTheEarlierAgentsConversation() async throws {
        let claude = turn("Start in Claude", at: -590)
        var record = SessionRecord(harness: .claudeCode, workspaceURL: root, runtimeExecutableURL: runtime, title: "Switch",
                                   createdAt: Date().addingTimeInterval(-600), providerSessionID: "claude-origin")
        try move(&record, to: .kimiCode, providerID: "s-2", at: -500,
                 after: TaskArchiveBoundary(sequence: 2, itemKey: claude[1].id.uuidString))
        let model = try makeModel(record)
        model.runtimeSelections.select(runtime, for: .kimiCode)
        let agent = ScriptedACPAgent(sessions: [], replays: ["s-2": ACPSessionHistoryTests.replay])
        model.acpSessionHistory = ACPSessionHistory(makeTransport: { _ in agent.transport() }, timeout: .seconds(10))
        try await model.conversationArchive.store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: record.id, harness: HarnessKind.kimiCode.rawValue, providerSessionID: "s-2", enrolledReason: .started))
        try await write(claude, to: model, task: record.id, after: nil)
        model.prepareSessionChainsAtLaunch()

        await model.replayACPConversation(for: record)
        await model.flushConversationArchive()
        let items = try await model.conversationArchive.loadItems(for: record.id)
        XCTAssertEqual(items.compactMap(\.payload.revision), [])
        XCTAssertEqual(items.prefix(2).map(\.itemKey), claude.map(\.id.uuidString))
        XCTAssertEqual(items.filter { $0.kind == .userMessage }.compactMap(\.payload.text),
                       ["Start in Claude", "Read the importer", "Thanks"])
        XCTAssertTrue((model.transcriptBySessionID[record.id] ?? []).contains { $0.content == .user(text: "Thanks") })
    }

    func testAnEditInTheCurrentRangeNeverRewindsAnEarlierHarness() async throws {
        let claude = turn("Start in Claude", at: -590)
        let codex = turn("First Codex request", at: -450)
        var record = SessionRecord(harness: .claudeCode, workspaceURL: root, runtimeExecutableURL: runtime, title: "Switch",
                                   createdAt: Date().addingTimeInterval(-600), providerSessionID: "claude-origin")
        try move(&record, to: .codex, providerID: "thread-1", at: -500,
                 after: TaskArchiveBoundary(sequence: 2, itemKey: claude[1].id.uuidString))
        let model = try makeModel(record)
        try await model.conversationArchive.store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: record.id, harness: HarnessKind.codex.rawValue, providerSessionID: "thread-1", enrolledReason: .started))
        try await write(claude, to: model, task: record.id, after: nil)
        try await write(codex, to: model, task: record.id, after: claude[1].id.uuidString)
        model.prepareSessionChainsAtLaunch()

        model.recordConversationArchiveRevision(for: record.id, kind: .edit, affectedItemKey: codex[0].id.uuidString,
                                                droppedCount: 2, detail: "Edited message", rewoundToKey: "")
        await model.flushConversationArchive()
        let items = try await model.conversationArchive.loadItems(for: record.id)
        XCTAssertEqual(items.compactMap(\.payload.revision).last?.rewoundToKey, claude[1].id.uuidString)
        let context = contextText(items)
        XCTAssertTrue(context.contains("Start in Claude"), context)
        XCTAssertFalse(context.contains("First Codex request"), context)

        let range = try XCTUnwrap(model.store.session(record.id)?.sessionChain?.entryInUse?.ranges.last)
        let second = Date(timeIntervalSince1970: range.startedAt.timeIntervalSince1970.rounded(.down))
        XCTAssertTrue(model.harnessSwitchAllowsEdit(of: record, turnAt: second))
        XCTAssertFalse(model.harnessSwitchAllowsEdit(of: record, turnAt: second.addingTimeInterval(-1)))
        XCTAssertFalse(model.harnessSwitchAllowsEdit(of: record, turnAt: TranscriptEntry.unrecordedTime))
    }

    func testAnEditAfterComingBackKeepsTheOtherHarnessesTurns() async throws {
        let first = turn("Codex one", at: -590)
        let middle = turn("Claude two", at: -450)
        let last = turn("Codex three", at: -350)
        var record = SessionRecord(harness: .codex, workspaceURL: root, runtimeExecutableURL: runtime, title: "Switch",
                                   createdAt: Date().addingTimeInterval(-600), providerSessionID: "thread-1")
        try move(&record, to: .claudeCode, providerID: "claude-1", at: -500,
                 after: TaskArchiveBoundary(sequence: 2, itemKey: first[1].id.uuidString))
        try move(&record, to: .codex, providerID: nil, at: -400,
                 after: TaskArchiveBoundary(sequence: 4, itemKey: middle[1].id.uuidString))
        XCTAssertEqual(record.providerSessionID, "thread-1")
        let model = try makeModel(record)
        try await model.conversationArchive.store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: record.id, harness: HarnessKind.codex.rawValue, providerSessionID: "thread-1", enrolledReason: .started))
        try await write(first, to: model, task: record.id, after: nil)
        try await write(middle, to: model, task: record.id, after: first[1].id.uuidString)
        try await write(last, to: model, task: record.id, after: middle[1].id.uuidString)
        model.prepareSessionChainsAtLaunch()

        model.recordConversationArchiveRevision(for: record.id, kind: .edit, affectedItemKey: last[1].id.uuidString,
                                                droppedCount: 1, detail: "Edited message", rewoundToKey: last[0].id.uuidString)
        model.recordConversationArchiveRevision(for: record.id, kind: .edit, affectedItemKey: last[0].id.uuidString,
                                                droppedCount: 2, detail: "Edited message", rewoundToKey: first[1].id.uuidString)
        await model.flushConversationArchive()
        let items = try await model.conversationArchive.loadItems(for: record.id)
        XCTAssertEqual(items.compactMap(\.payload.revision).map(\.rewoundToKey),
                       [last[0].id.uuidString, middle[1].id.uuidString])
        let context = contextText(items)
        XCTAssertTrue(context.contains("Codex one"), context)
        XCTAssertTrue(context.contains("Claude two"), context)
        XCTAssertFalse(context.contains("Codex three"), context)
    }

    func testASwitchAfterARewindStartsItsRangeAtAnItemStillInTheConversation() async throws {
        let kept = turn("Start in Claude", at: -590)
        let rewound = turn("Dropped before the switch", at: -560)
        let store = SQLiteConversationArchiveStore(inMemory: true)
        let taskID = UUID()
        try await store.enrollTask(ConversationArchiveTaskIdentity(taskID: taskID, harness: HarnessKind.claudeCode.rawValue,
                                                                   providerSessionID: "claude-origin", enrolledReason: .started))
        _ = try await store.syncItems(taskID: taskID, items: ConversationArchiveProjection.records(from: kept + rewound),
                                      anchorKey: nil, droppedFromHead: 0, isFullSnapshot: true, timestamp: Date())
        try await store.recordRevision(taskID: taskID, revision: ConversationArchiveRevision(kind: .edit, detail: "Edited message"),
                                       timestamp: Date(), rewoundToKey: kept[1].id.uuidString)
        let boundary = HarnessSwitchContext.boundary(of: try await store.loadItems(for: taskID))
        XCTAssertEqual(boundary.itemKey, kept[1].id.uuidString)

        let codex = turn("First Codex request", at: -450)
        _ = try await store.syncItems(taskID: taskID, items: ConversationArchiveProjection.records(from: codex),
                                  anchorKey: boundary.itemKey, droppedFromHead: 0, isFullSnapshot: false, timestamp: Date())
        try await store.recordRevision(taskID: taskID, revision: ConversationArchiveRevision(kind: .edit, detail: "Edited message"),
                                       timestamp: Date(), rewoundToKey: "", notBefore: boundary.itemKey)
        let context = contextText(try await store.loadItems(for: taskID))
        XCTAssertTrue(context.contains("Start in Claude"), context)
        XCTAssertFalse(context.contains("First Codex request"), context)
    }

    func testATaskBroughtBackFromTheArchiveKeepsItsRange() async throws {
        let claude = turn("Start in Claude", at: -590)
        let codex = turn("First Codex request", at: -450)
        var record = SessionRecord(harness: .claudeCode, workspaceURL: root, runtimeExecutableURL: runtime, title: "Switch",
                                   createdAt: Date().addingTimeInterval(-600), providerSessionID: "claude-origin")
        try move(&record, to: .codex, providerID: "thread-1", at: -500,
                 after: TaskArchiveBoundary(sequence: 2, itemKey: claude[1].id.uuidString))
        for unarchives in [true, false] {
            let model = try makeModel(record, keepsRows: true)
            try await model.conversationArchive.store.enrollTask(ConversationArchiveTaskIdentity(
                taskID: record.id, harness: HarnessKind.codex.rawValue, providerSessionID: "thread-1", enrolledReason: .started))
            try await write(claude, to: model, task: record.id, after: nil)
            try await write(codex, to: model, task: record.id, after: claude[1].id.uuidString)
            let revision = ConversationArchiveRevision(kind: .edit, detail: "Edited message")
            if unarchives {
                await model.archive(record)
                await model.loadArchivedTasks()
                let archived = try XCTUnwrap(model.store.archivedSessions?.first { $0.session.id == record.id })
                await model.unarchive(archived)
                XCTAssertNotNil(model.store.session(record.id))
                model.conversationArchive.recordRevision(taskID: record.id, revision: revision, rewoundToKey: "")
            } else {
                model.recordConversationArchiveRevision(for: record.id, kind: .edit, rewoundToKey: "")
            }
            await model.flushConversationArchive()
            let items = try await model.conversationArchive.loadItems(for: record.id)
            XCTAssertEqual(items.compactMap(\.payload.revision).last?.rewoundToKey, claude[1].id.uuidString, "\(unarchives)")
            XCTAssertTrue(contextText(items).contains("Start in Claude"))
        }
    }

    func testAnArchivedTaskKeepsTheWordsOfEveryAI() async throws {
        let claude = turn("Start in Claude", at: -590), codex = turn("First Codex request", at: -450)
        var record = SessionRecord(harness: .claudeCode, workspaceURL: root, runtimeExecutableURL: runtime, title: "Switch",
                                   createdAt: Date().addingTimeInterval(-600), providerSessionID: "claude-origin")
        try move(&record, to: .codex, providerID: "thread-1", at: -500,
                 after: TaskArchiveBoundary(sequence: 2, itemKey: claude[1].id.uuidString))
        let model = try makeModel(record, keepsRows: true)
        model.transcriptSnapshots.scheduleSave(claude + codex, for: record.id)
        await model.archive(record)
        await model.loadArchivedTasks()
        let archived = try XCTUnwrap(model.store.archivedSessions?.first { $0.session.id == record.id })
        XCTAssertEqual(model.transcriptSnapshots.load(for: record.id).map(\.id), (claude + codex).map(\.id))
        let reading = ArchivedTaskReading(record: archived)
        await model.readArchivedConversation(reading)
        XCTAssertEqual(reading.outcome, .shown)
        XCTAssertEqual(reading.transcript.entries.map(\.id), (claude + codex).map(\.id))
        await model.unarchive(archived)
        XCTAssertEqual(model.transcript(for: record.id).entries.map(\.id), (claude + codex).map(\.id))
        await model.delete(try XCTUnwrap(model.store.session(record.id)), providerCopy: .kept)
        XCTAssertTrue(model.transcriptSnapshots.load(for: record.id).isEmpty)
    }

    func testQuittingKeepsTheWordsOfEveryAI() async throws {
        let state = codexState()
        for returns in [false, true] {
            let claude = turn("Start in Claude", at: -590), last = turn("Back in Claude", at: -190)
            var record = SessionRecord(harness: .claudeCode, workspaceURL: root, runtimeExecutableURL: runtime, title: "Switch",
                                       createdAt: Date().addingTimeInterval(-600), providerSessionID: "claude-origin")
            try move(&record, to: .codex, providerID: "thread-1", at: -500,
                     after: TaskArchiveBoundary(sequence: 2, itemKey: claude[1].id.uuidString))
            if returns {
                try move(&record, to: .claudeCode, providerID: nil, at: -200, after: TaskArchiveBoundary(sequence: 3, itemKey: nil))
            }
            let model = try makeModel(record)
            let codex = CodexTranscriptSnapshotProjection.entries(from: state)
            XCTAssertEqual(codex.count, 1)
            let said = returns ? claude + codex + last : claude
            model.mutateTranscript(for: record.id, publishImmediately: true) { $0 = TranscriptBuilder(entries: said) }
            model.codexPresentations[record.id] = state
            await model.shutdown()
            XCTAssertEqual(model.transcriptSnapshots.load(for: record.id).map(\.id),
                           (returns ? said : claude + codex).map(\.id), "\(returns)")
        }
    }

    func testADeviceAndAnAgentReadTheWordsOfEveryAI() async throws {
        let claude = turn("Start in Claude", at: -590), notes = root.appending(path: "NOTES.md")
        let diff = HarnessActivityDiff(path: notes.path(percentEncoded: false), newText: "Said\n")
        let edited = TranscriptEntry(createdAt: Date().addingTimeInterval(-580), content: .activity(
            HarnessActivity(id: "claude-edit", kind: "file_change", title: "Edit", diff: diff), state: .completed))
        let limit = TranscriptEntry(createdAt: Date().addingTimeInterval(-550),
                                    content: .usageLimit(HarnessRateLimit(status: .rejected, window: .session)))
        var record = SessionRecord(harness: .claudeCode, workspaceURL: root, runtimeExecutableURL: runtime, title: "Switch",
                                   createdAt: Date().addingTimeInterval(-600), providerSessionID: "claude-origin")
        try move(&record, to: .codex, providerID: "thread-1", at: -500,
                 after: TaskArchiveBoundary(sequence: 2, itemKey: claude[1].id.uuidString))
        let model = try makeModel(record, files: FileTaskIndex(repository: FileTouchRepository(
            directoryURL: root.appending(path: "file-activity"))))
        model.mutateTranscript(for: record.id, publishImmediately: true) {
            $0 = TranscriptBuilder(entries: claude + [edited, limit])
        }
        let bridge = AppModelRemoteBridge(model: model)
        let moved = bridge.presentation(of: record, in: model)
        XCTAssertNil(AppModelRemoteBridge.lastTurnLimit(moved, of: record, in: model), "the limit is Claude's, not Codex's")

        model.codexPresentations[record.id] = codexState()
        let expected = [claude[0].id.uuidString, "turn-1"]
        XCTAssertEqual(bridge.presentation(of: record, in: model).turns.map(\.id), expected)
        XCTAssertEqual(model.sessionToolPresentation(of: record).turns.map(\.id), expected)
        let told = try XCTUnwrap(bridge.conversation(of: record.id.uuidString, detail: .full))
        XCTAssertEqual(told.turns.map(\.id), expected)
        XCTAssertFalse(told.turns[0].items.contains { $0.options?.contains("continueWithAccount") == true })
        let read = try XCTUnwrap(model.sessionToolConversation(of: record, turns: 10, cursor: nil))
        XCTAssertEqual(read.totalTurns, 2)
        XCTAssertTrue(read.text.contains("Start in Claude") && read.text.contains("Asked Codex"))
        let tasks = await model.tasks(touching: notes)
        XCTAssertEqual(tasks.edited.map(\.callID), ["claude-edit"])
    }

    func testGoingOnInAnotherFolderTakesTheWordsOfEveryAI() async throws {
        let claude = turn("Start in Claude", at: -590)
        var record = SessionRecord(harness: .claudeCode, workspaceURL: root.appending(path: "gone"), runtimeExecutableURL: runtime,
                                   title: "Switch", createdAt: Date().addingTimeInterval(-600), providerSessionID: "claude-origin")
        try move(&record, to: .codex, providerID: "thread-1", at: -500,
                 after: TaskArchiveBoundary(sequence: 2, itemKey: claude[1].id.uuidString))
        let model = try makeModel(record, keepsRows: true, looksForFolders: true)
        model.mutateTranscript(for: record.id, publishImmediately: true) { $0 = TranscriptBuilder(entries: claude) }
        model.codexPresentations[record.id] = codexState()
        model.taskWorkspaces.state(for: record.id).sideChatSessionID = UUID()

        let next = await model.continueInAnotherFolder(record.id, to: root)
        let child = try XCTUnwrap(next)
        XCTAssertNotEqual(child.id, record.id)
        XCTAssertEqual(child.inheritedContext?.messages.map(\.text),
                       ["Start in Claude", "Answer to Start in Claude", "Asked Codex"])
    }

    private func codexState() -> CodexTaskState {
        CodexTaskState(thread: CodexTaskDecoder().thread(from: .object([
            "id": .string("thread-1"), "status": .object(["type": .string("idle")]),
            "turns": .array([.object([
                "id": .string("turn-1"), "status": .string("completed"),
                "startedAt": .integer(Int64(Date().addingTimeInterval(-400).timeIntervalSince1970.rounded())),
                "items": .array([.object([
                    "id": .string("asked"), "type": .string("userMessage"),
                    "content": .array([.object(["type": .string("text"), "text": .string("Asked Codex")])])
                ])])
            ])])
        ])))
    }

    private func contextText(_ items: [ConversationArchiveItem]) -> String {
        HarnessSwitchContext.envelope(HarnessSwitchContext.bundle(archive: items, nativeTurns: [], returningAfter: nil,
                                                                  changedFiles: []), isReturn: false, from: .codex).text
    }

    private func turn(_ request: String, at offset: TimeInterval) -> [TranscriptEntry] {
        [TranscriptEntry(createdAt: Date().addingTimeInterval(offset), content: .user(text: request)),
         TranscriptEntry(createdAt: Date().addingTimeInterval(offset + 1),
                         content: .assistant(text: "Answer to \(request)", isStreaming: false))]
    }

    private func move(_ record: inout SessionRecord, to harness: HarnessKind, providerID: String?, at offset: TimeInterval,
                      after boundary: TaskArchiveBoundary) throws {
        let date = Date().addingTimeInterval(offset)
        var chain = record.sessionChain ?? .starting(from: record, device: TaskSessionChain.thisDevice,
                                                     at: record.createdAt)
        _ = try chain.prepareSwitch(to: HarnessSwitchTarget(harness: harness, runtimeExecutableURL: runtime),
                                    workspaceURL: root, options: nil, boundary: boundary, context: "",
                                    device: TaskSessionChain.thisDevice, originContext: nil, at: date)
        if let providerID { chain.noteTargetSession(providerID) }
        chain.confirm(at: date)
        record.sessionChain = chain
        if let entry = chain.entryInUse { record.use(entry) }
    }

    private func write(_ entries: [TranscriptEntry], to model: AppModel, task: UUID, after anchor: String?) async throws {
        _ = try await model.conversationArchive.store.syncItems(
            taskID: task, items: ConversationArchiveProjection.records(from: entries), anchorKey: anchor,
            droppedFromHead: 0, isFullSnapshot: anchor == nil, timestamp: Date())
    }

    private func piSession(_ turns: [(String, TimeInterval)]) -> Data {
        let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        var lines = [#"{"type":"session","version":3,"id":"s","timestamp":"\#(iso.format(Date().addingTimeInterval(-500)))","cwd":"/repo"}"#]
        var parent = "null"
        for (index, (request, offset)) in turns.enumerated() {
            let asked = iso.format(Date().addingTimeInterval(offset))
            let answered = iso.format(Date().addingTimeInterval(offset + 1))
            lines.append(#"{"type":"message","id":"u\#(index)","parentId":\#(parent),"timestamp":"\#(asked)","message":{"role":"user","content":"\#(request)"}}"#)
            lines.append(#"{"type":"message","id":"a\#(index)","parentId":"u\#(index)","timestamp":"\#(answered)","message":{"role":"assistant","content":[{"type":"text","text":"Answer to \#(request)"}]}}"#)
            parent = "\"a\(index)\""
        }
        return Data(lines.joined(separator: "\n").utf8)
    }

    private func makeModel(_ record: SessionRecord, keepsRows: Bool = false, files: FileTaskIndex? = nil,
                           looksForFolders: Bool = false) throws -> AppModel {
        let suite = testDefaultsSuite("NativeHarnessClientTests.HarnessSwitchArchive")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let model = AppModel(store: SessionStore(sessions: [record],
                                                 repository: InMemorySessionRepository(sessions: keepsRows ? [record] : [])),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
            registry: HarnessRegistry(factory: { kind, _ in SwitchScriptedAdapter(kind: kind) },
                                      startsHarnessesInTaskFolders: looksForFolders),
            modelCatalogs: HarnessModelCatalogStore(locations: HarnessModelSettingsLocations(
                claudeConfigDirectory: root.appending(path: "claude"), codexHome: root.appending(path: "codex-home"),
                codexYardletHome: root.appending(path: "codex-yardlet")), environment: [:]),
            codexQueueRepository: UserDefaultsCodexQueueRepository(defaults: defaults),
            preferences: defaults,
            codexPendingRequestRepository: UserDefaultsCodexPendingServerRequestRepository(defaults: defaults),
            codexTimelineItemRepository: UserDefaultsCodexTimelineItemRepository(defaults: defaults),
            fileTaskIndex: files,
            codexHistorySelectionRepository: UserDefaultsCodexHistorySelectionRepository(defaults: defaults),
            transcriptRepository: UserDefaultsTranscriptRepository(defaults: defaults),
            sessionTitleResolver: { _ in nil },
            restoresIndexOnLaunch: false)
        addTeardownBlock { await model.shutdown() }
        return model
    }
}
