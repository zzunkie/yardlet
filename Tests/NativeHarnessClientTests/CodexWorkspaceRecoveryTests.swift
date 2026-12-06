import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class CodexWorkspaceRecoveryTests: XCTestCase {
    func testRelocationRequiresTheResumedThreadToReportTheChosenFolder() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let missing = root.appending(path: "old"), destination = root.appending(path: "repo")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for accepted in [false, true] {
            let task = SessionRecord(harness: .codex, workspaceURL: missing,
                runtimeExecutableURL: URL(filePath: "/usr/bin/true"), title: "Kept task",
                providerSessionID: "existing-thread", environmentScope: .yardlet,
                additionalRoots: [root.appending(path: "old-project-root").path], originWorkspacePath: destination.path, worktreeName: "old", branch: "gone")
            let repository = InMemorySessionRepository(sessions: [task])
            let store = SessionStore(sessions: [task], repository: repository)
            let adapter = FakeHarnessAdapter(kind: .codex)
            let defaults = try XCTUnwrap(UserDefaults(suiteName: "CodexWorkspaceRecoveryTests.\(UUID())"))
            let model = AppModel(store: store, runtimeSelections: RuntimeSelectionStore(defaults: defaults),
                registry: HarnessRegistry(factory: { _, _ in adapter }, startsHarnessesInTaskFolders: true),
                initialTranscripts: [task.id: [.init(content: .user(text: "Inspect the output file."))]],
                preferences: defaults, restoresIndexOnLaunch: false)
            model.runtimeSelections.select(task.runtimeExecutableURL, for: .codex)
            model.composerDrafts.tasks.draft(for: task.id).text = "Keep my next message"
            let reported = accepted ? destination : missing
            let thread = CodexTaskDecoder().thread(from: .object([
                "id": .string("existing-thread"), "cwd": .string(reported.path), "turns": .array([]),
                "status": .object(["type": .string("idle")])
            ]))
            await adapter.emitPresentation(CodexTaskState(thread: thread), for: task.id)
            let result = await model.continueInAnotherFolder(task.id, to: destination)
            let savedRows = try await repository.loadSessions()
            let saved = try XCTUnwrap(savedRows.first { $0.id == task.id })
            XCTAssertEqual(savedRows.count, accepted ? 1 : 2)
            XCTAssertEqual(saved.id, task.id)
            XCTAssertEqual(saved.providerSessionID, task.providerSessionID)
            XCTAssertEqual(saved.environmentScope, .yardlet)
            XCTAssertEqual(model.composerDrafts.tasks.draft(for: task.id).text, "Keep my next message")
            let sent = await adapter.sentPrompts
            XCTAssertTrue(sent.isEmpty)
            if accepted {
                XCTAssertEqual(result?.id, task.id)
                XCTAssertTrue(Project.isSamePath(saved.workspaceURL, destination))
                XCTAssertNil(saved.originWorkspacePath)
                XCTAssertNil(saved.worktreeName)
                XCTAssertNil(saved.branch)
                XCTAssertTrue(saved.additionalRoots.isEmpty)
                XCTAssertNil(model.sendRefusal(for: saved))
                let handle = try XCTUnwrap(model.attachedRuntime(for: saved.id)?.handle)
                XCTAssertEqual(handle.providerSessionID, task.providerSessionID)
                XCTAssertTrue(Project.isSamePath(handle.workspaceURL, destination))
                await model.detachRuntime(of: task.id, reason: .workspaceRecovery)?.value
            } else {
                let child = try XCTUnwrap(result)
                XCTAssertEqual(child.parentTaskID, task.id)
                XCTAssertNil(child.providerSessionID)
                XCTAssertEqual(child.inheritedContext?.messages.first?.text, "Inspect the output file.")
                XCTAssertTrue(Project.isSamePath(child.workspaceURL, destination))
                XCTAssertTrue(Project.isSamePath(saved.workspaceURL, missing))
                XCTAssertEqual(saved.worktreeName, "old")
                XCTAssertNil(model.attachedRuntime(for: saved.id))
            }
            await model.shutdown()
        }
    }

    func testCodexRefusesAReportedResumeCwdDifferentFromTheProposedFolder() async throws {
        let transport = FakeCodexTransport(responses: [
            "initialize": [.object(["platformOs": .string("macos")])],
            "thread/resume": [.object(["cwd": .string("/old"),
                "thread": .object(["id": .string("existing"), "cwd": .string("/new")])])],
            "thread/unsubscribe": [.object(["status": .string("unsubscribed")])]
        ])
        let adapter = CodexAdapter(executableURL: URL(filePath: "/usr/bin/true"), transport: transport)
        let id = UUID()
        await adapter.requireWorkspaceConfirmation(onNextResumeOf: id)
        do {
            _ = try await adapter.resumeSession(providerSessionID: "existing", localSessionID: id,
                                                workspaceURL: URL(filePath: "/new"))
            XCTFail("The provider kept the thread at its old cwd")
        } catch is CancellationError {}
        let methods = await transport.requestMethods
        XCTAssertTrue(methods.contains("thread/unsubscribe"))
        XCTAssertFalse(methods.contains("turn/start"))
    }
}
