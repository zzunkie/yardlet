import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class FileRewindCenterTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "rewind-center-\(UUID().uuidString)",
                                                                  directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testTheNextTurnHearsWhichFilesChangedOnlyOnceItWasDelivered() async throws {
        let center = FileRewindCenter(storageRoot: folder)
        let model = try makeModel(center)
        let task = UUID()
        XCTAssertNil(center.nextTurnContext(for: task))
        center.record(FileRewindNotice(kind: .reverted, paths: ["a.txt", "b.txt"]), for: task)
        center.record(FileRewindNotice(kind: .reapplied, paths: ["b.txt"]), for: task)

        let unsent = try XCTUnwrap(model.unreadCalls(for: task, before: "Keep going"))
        XCTAssertEqual(unsent.fileRewindNotices, 2)
        let text = unsent.envelope.text
        XCTAssertTrue(text.hasPrefix(#"<yardlet-context source="file-rewind" sections="files">"#))
        XCTAssertTrue(text.contains("Reverted to how they were before an earlier turn: a.txt."))
        XCTAssertTrue(text.contains("Reapplied after an earlier revert: b.txt."))
        XCTAssertEqual(YardletContextEnvelope.personText(unsent.envelope.attached(to: "Keep going")), "Keep going")
        XCTAssertNotNil(model.unreadCalls(for: task, before: "Keep going"), "A send that failed keeps the notice")

        let sending = try XCTUnwrap(model.unreadCalls(for: task, before: "Keep going"))
        center.record(FileRewindNotice(kind: .reverted, paths: ["c.txt"]), for: task)
        model.callsWereRead(sending)
        let left = try XCTUnwrap(center.nextTurnContext(for: task))
        XCTAssertEqual(left.count, 1)
        XCTAssertTrue(left.envelope.text.contains("c.txt"))
        XCTAssertFalse(left.envelope.text.contains("a.txt"))
        model.callsWereRead(model.unreadCalls(for: task, before: "Next"))
        XCTAssertNil(center.nextTurnContext(for: task))

        XCTAssertEqual(FileRewindNotice(kind: .reverted, paths: ["a.txt"]).timelineText, L10n.format("Reverted %d file", 1))
        XCTAssertEqual(FileRewindNotice(kind: .reapplied, paths: ["a.txt", "b.txt"]).timelineText, L10n.format("Reapplied %d files", 2))
    }

    func testACancelledTurnLeavesNoRecord() async throws {
        let center = FileRewindCenter(storageRoot: folder)
        let task = UUID()
        center.turnStarted(taskID: task, workspace: folder)
        XCTAssertTrue(center.isRunningTurn(of: task))
        center.cancelTurn(taskID: task)
        XCTAssertFalse(center.isRunningTurn(of: task))
        XCTAssertNil(center.turnEnded(taskID: task))
        let store = center.engine.store
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(store.turns(of: task).isEmpty)
    }

    func testTheRewindNoteStaysOutOfTheSentMessage() throws {
        let envelope = YardletContextEnvelope(source: FileRewindCenter.contextSource, sections: [
            .init(id: "files", title: "Files changed outside your turn", body: "Reverted: a.txt.")
        ])
        let sent = envelope.attached(to: "Keep going")
        let codex = CodexUserMessageItem(content: [.object(["type": .string("text"), "text": .string(sent)])], clientID: nil)
        XCTAssertEqual(codex.sentContent.text, "Keep going")
        let projected = TranscriptConversationProjection.presentation(
            from: [TranscriptEntry(content: .user(text: sent)), TranscriptEntry(content: .assistant(text: "Done.", isStreaming: false))],
            harness: .claudeCode, status: .ready, latestTurnIsComplete: true)
        XCTAssertEqual(try XCTUnwrap(projected.turns.first?.prompt.first).sentText, "Keep going")
    }

    func testACodexTurnIgnoresCommandsTheTurnBeforeItFinished() throws {
        let center = FileRewindCenter(storageRoot: folder)
        let model = try makeModel(center)
        let task = UUID()
        let decoder = CodexTaskDecoder()
        func command(_ id: String, _ lifecycle: CodexItemLifecycle) -> CodexItemState {
            decoder.item(from: .object([
                "id": .string(id), "type": .string("commandExecution"), "command": .string("swift build"),
                "cwd": .string(folder.path), "status": .string("completed"), "aggregatedOutput": .null
            ]), fallbackID: id, lifecycle: lifecycle)
        }
        var state = CodexTaskState(thread: decoder.thread(from: .object([
            "id": .string("thread"), "turns": .array([
                .object(["id": .string("turn-1"), "status": .string("completed"), "items": .array([])])
            ])
        ])))
        state.thread?.turns[0].items = [command("first", .completed)]
        center.turnStarted(taskID: task, workspace: folder, after: "turn-1")

        model.noteFileActivity(state, in: task)
        XCTAssertTrue(center.wantsFileActivity(of: task), "The finished turn's command is not this turn's")

        var next = try XCTUnwrap(decoder.turn(from: .object([
            "id": .string("turn-2"), "status": .string("inProgress"), "items": .array([])
        ]), fallbackID: "turn-2"))
        next.items = [command("second", .inProgress)]
        state.thread?.turns.append(next)
        model.noteFileActivity(state, in: task)
        XCTAssertFalse(center.wantsFileActivity(of: task))
        center.cancelTurn(taskID: task)
    }

    func testARewindOrReapplyReviewedBeforeTheTaskWasBusyChangesNothing() async throws {
        let center = FileRewindCenter(storageRoot: folder)
        let workspace = folder.appending(path: "repo", directoryHint: .isDirectory).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let file = workspace.appending(path: "a.txt")
        try "one\n".write(to: file, atomically: true, encoding: .utf8)
        try "gone\n".write(to: workspace.appending(path: "c.txt"), atomically: true, encoding: .utf8)
        for arguments in [["init", "-q"], ["config", "maintenance.auto", "false"], ["config", "gc.auto", "0"],
                          ["add", "-A"], ["commit", "-q", "-m", "start"]] {
            try git(arguments, in: workspace)
        }
        let model = try makeModel(center)
        let session = try await model.store.createSession(
            harness: .codex, workspaceURL: workspace, runtimeExecutableURL: URL(filePath: "/bin/echo"), title: "Rewind",
            titleOrigin: .provisional, providerSessionID: nil, selectsSession: false)
        let turnID = center.turnStarted(taskID: session.id, workspace: workspace)
        try await waitUntil { await center.engine.isCaptureReady(turnID: turnID) }
        try "two\n".write(to: file, atomically: true, encoding: .utf8)
        try "new\n".write(to: workspace.appending(path: "b.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: workspace.appending(path: "c.txt"))
        _ = await center.turnEnded(taskID: session.id)?.value
        func notes(_ review: FileRewindReview) -> [String: String] {
            Dictionary(uniqueKeysWithValues: review.files.map { ($0.path, FileRewindReviewList.note(for: $0)) })
        }

        func refuses(_ review: FileRewindReview, _ reason: String) async {
            do {
                _ = try await model.applyFileRewind(review, selecting: review.defaultSelection)
                XCTFail(reason)
            } catch {
                XCTAssertEqual(error as? FileRewindError, .unavailable, reason)
            }
        }

        let review = try await model.reviewFileRewind(in: session)
        center.turnStarted(taskID: session.id, workspace: workspace)
        await refuses(review, "A turn is running")
        center.cancelTurn(taskID: session.id)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "two\n")
        let outcome = try await model.applyFileRewind(review, selecting: review.defaultSelection)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "one\n")
        XCTAssertEqual(notes(review), ["a.txt": L10n.string("Modified"), "b.txt": L10n.string("Will be deleted"),
                                       "c.txt": L10n.string("Will come back")])

        let reapply = try await model.reviewFileReapply(try XCTUnwrap(outcome.reapplyRecordID), in: session)
        XCTAssertEqual(notes(reapply), ["a.txt": L10n.string("Modified"), "b.txt": L10n.string("Will come back"),
                                        "c.txt": L10n.string("Will be deleted")])
        center.turnStarted(taskID: session.id, workspace: workspace)
        await refuses(reapply, "A turn is running")
        center.cancelTurn(taskID: session.id)
        XCTAssertTrue(model.beginConversationChange(of: session.id))
        await refuses(reapply, "The conversation is changing")
        model.endConversationChange(of: session.id)
        try await model.discardSession(id: session.id)
        await refuses(reapply, "The task is gone")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "one\n")
    }

    private func git(_ arguments: [String], in directory: URL) throws {
        let process = Process()
        process.executableURL = GitExecutableLocator.preferredURL()
        process.arguments = ["-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + arguments
        process.currentDirectoryURL = directory
        process.environment = ProcessInfo.processInfo.environment.merging([
            "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "Fixture", "GIT_AUTHOR_EMAIL": "fixture@example.test",
            "GIT_COMMITTER_NAME": "Fixture", "GIT_COMMITTER_EMAIL": "fixture@example.test"
        ]) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " "))")
    }

    private func makeModel(_ center: FileRewindCenter) throws -> AppModel {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("FileRewindCenter")))
        let model = AppModel(store: SessionStore(repository: InMemorySessionRepository()),
                             runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false,
                                                                      loadsPersistedSelections: false),
                             preferences: defaults, restoresIndexOnLaunch: false)
        addTeardownBlock { await model.shutdown() }
        model.transcriptSnapshots.fileRewind = center
        return model
    }

    func testTheHarnessRouteListsFilesItCannotRewind() {
        XCTAssertFalse(FileRewindCenter.route(harnessRewindsFiles: true).supportsFileSelection)
        XCTAssertTrue(FileRewindCenter.route(harnessRewindsFiles: false).supportsFileSelection)
        let root = folder.resolvingSymlinksInPath()
        let turn = TurnSnapshotRecord(
            id: UUID(), taskID: UUID(), messageID: nil, workspaceRoot: root.nativePath, startedAt: Date(), finishedAt: Date(),
            lastUsedAt: Date(), ineligibility: nil, overlappingTaskIDs: [],
            changes: [TurnFileChange(path: "app/a.txt", before: .absent, after: .absent),
                      TurnFileChange(path: "script-output.txt", before: .absent, after: .absent)],
            skipped: [RewindSkippedFile(path: "link", reason: .symbolicLink)])
        let unsupported = FileRewindCenter.harnessUnsupportedFiles(
            harnessFiles: [root.appending(path: "app/a.txt").nativePath], workspace: root.appending(path: "app"), turns: [turn])
        XCTAssertEqual(unsupported, [RewindSkippedFile(path: "script-output.txt", reason: .harnessUnsupported),
                                     RewindSkippedFile(path: "link", reason: .symbolicLink)])
        XCTAssertEqual(FileRewindCenter.relativePath(of: "a.txt", workspace: root.appending(path: "app"), root: root), "app/a.txt")
    }

    func testStartingATurnReturnsAtOnceAndDeletingTheTaskRemovesItsSnapshots() async throws {
        let center = FileRewindCenter(storageRoot: folder)
        let workspace = folder.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let model = try makeModel(center)
        let session = try await model.store.createSession(
            harness: .codex, workspaceURL: workspace, runtimeExecutableURL: URL(filePath: "/bin/echo"), title: "Rewind",
            titleOrigin: .provisional, providerSessionID: nil, selectsSession: false)
        let clock = ContinuousClock()
        let started = clock.now
        center.turnStarted(taskID: session.id, workspace: workspace)
        XCTAssertLessThan(clock.now - started, .milliseconds(50))
        let record = await center.turnEnded(taskID: session.id)?.value
        XCTAssertEqual(record?.ineligibility, .notGitRepository)
        let store = center.engine.store
        XCTAssertTrue(store.taskIDs().contains(session.id))
        try await model.discardSession(id: session.id)
        try await waitUntil { !store.taskIDs().contains(session.id) }
    }
}
