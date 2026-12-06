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
        for (accepted, hiddenDestination) in [(false, false), (true, false), (true, true)] {
            let task = SessionRecord(harness: .codex, workspaceURL: missing,
                runtimeExecutableURL: URL(filePath: "/usr/bin/true"), title: "Kept task",
                providerSessionID: "existing-thread", environmentScope: .yardlet,
                additionalRoots: [root.appending(path: "old-project-root").path], originWorkspacePath: destination.path, worktreeName: "old", branch: "gone")
            let repository = InMemorySessionRepository(sessions: [task])
            let (model, adapter) = try makeModel(task: task, repository: repository)
            if hiddenDestination {
                let project = model.projects.ensureProject(forRoot: destination)
                model.projects.hide(project.id)
            }
            model.composerDrafts.tasks.draft(for: task.id).text = "Keep my next message"
            let reported = accepted ? destination : missing
            await reportIdleThread(in: reported, for: task, on: adapter)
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
                XCTAssertEqual(saved.isMovedToChats, hiddenDestination)
                XCTAssertNil(saved.projectID)
                XCTAssertTrue(model.projects.isChat(saved), "The recovered task must remain visible in Chats")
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

    func testFailedAttachAfterSavingTheFolderKeepsTheMoveAndClearsTheMissingBanner() async throws {
        let fixture = try WorktreeFixture()
        defer { fixture.remove() }
        let task = SessionRecord(harness: .codex, workspaceURL: fixture.root.appending(path: "removed"),
            runtimeExecutableURL: URL(filePath: "/usr/bin/true"), title: "Move", status: .completed,
            providerSessionID: "existing-thread")
        let repository = RejectReadyStatus(task)
        let (model, adapter) = try makeModel(task: task, repository: repository)
        await reportIdleThread(in: fixture.root, for: task, on: adapter)
        await model.refreshTaskFolder(task.id)
        XCTAssertNotNil(model.missingTaskFolders[task.id])

        let result = await model.continueInAnotherFolder(task.id, to: fixture.root)
        XCTAssertNil(result)
        let saved = await repository.loadSessions()
        XCTAssertEqual(saved.map(\.id), [task.id])
        XCTAssertTrue(Project.isSamePath(try XCTUnwrap(saved.first).workspaceURL, fixture.root))
        XCTAssertNil(model.missingTaskFolders[task.id])
        XCTAssertFalse(model.isAttached(task.id))
        await model.shutdown()
    }

    private func makeModel(task: SessionRecord, repository: any SessionRepository) throws -> (AppModel, FakeHarnessAdapter) {
        let store = SessionStore(sessions: [task], repository: repository)
        let adapter = FakeHarnessAdapter(kind: .codex)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "CodexWorkspaceRecoveryTests.\(UUID())"))
        let model = AppModel(store: store, runtimeSelections: RuntimeSelectionStore(defaults: defaults),
            registry: HarnessRegistry(factory: { _, _ in adapter }, startsHarnessesInTaskFolders: true),
            initialTranscripts: [task.id: [.init(content: .user(text: "Inspect the output file."))]],
            preferences: defaults, restoresIndexOnLaunch: false)
        model.runtimeSelections.select(task.runtimeExecutableURL, for: .codex)
        return (model, adapter)
    }

    private func reportIdleThread(in reported: URL, for task: SessionRecord, on adapter: FakeHarnessAdapter) async {
        let thread = CodexTaskDecoder().thread(from: .object([
            "id": .string("existing-thread"), "cwd": .string(reported.path), "turns": .array([]),
            "status": .object(["type": .string("idle")])
        ]))
        await adapter.emitPresentation(CodexTaskState(thread: thread), for: task.id)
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

/// The folder change succeeds. The subsequent attach cannot record its ready status.
private actor RejectReadyStatus: SessionRepository {
    private var task: SessionRecord
    init(_ task: SessionRecord) { self.task = task }
    func loadSessions() -> [SessionRecord] { [task] }
    func upsert(_ session: SessionRecord) throws {
        if session.status == .ready { throw CocoaError(.fileWriteNoPermission) }
        task = session
    }
    func archive(id: UUID) { XCTFail("A failed attach should keep the task") }
}
