import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsFinishedAgentRunTests: XCTestCase {
    private let host = UUID()
    private var directory = FileManager.default.temporaryDirectory
    private var suite = ""
    private var center: SessionToolCenter!

    override func setUp() async throws {
        suite = "WindowsFinishedAgentRunTests-\(UUID().uuidString)"
        directory = FileManager.default.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        center = SessionToolCenter(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        center.runDirectory = directory
        center.letsGoOfFinishedRuns = true
    }

    override func tearDown() async throws {
        center.forget(host)
        try? FileManager.default.removeItem(at: directory)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    private func item(_ id: String, _ type: String, _ fields: [String: JSONValue]) -> JSONValue {
        .object(["id": .string(id), "type": .string(type)].merging(fields) { _, new in new })
    }

    private func state(commands: Int, output: Int) throws -> CodexTaskState {
        var items = [item("asked", "userMessage", ["content": .array([
            .object(["type": .string("text"), "text": .string("코드를 살펴봐 줘")])
        ])])]
        for index in 0..<commands {
            items.append(item("command-\(index)", "commandExecution", [
                "command": .string("rg part-\(index)"), "cwd": .string("C:\\work"), "status": .string("completed"),
                "exitCode": .integer(0),
                "aggregatedOutput": .string("part-\(index) " + String(repeating: "x", count: output))
            ]))
        }
        items.append(item("changed", "fileChange", ["status": .string("completed"), "changes": .array([
            .object(["path": .string("a.txt"), "kind": .string("update"), "diff": .string("+one")])
        ])]))
        items.append(item("answer", "agentMessage", ["text": .string("다 봤어요."), "phase": .string("final_answer")]))
        var state = CodexTaskState.empty
        XCTAssertTrue(CodexTaskReducer().applySnapshot(.object([
            "id": .string("thread"), "preview": .string(""), "status": .object(["type": .string("idle")]),
            "turns": .array([.object(["id": .string("turn"), "status": .string("completed"), "items": .array(items)])])
        ]), to: &state))
        return state
    }

    func testALongConversationIsReadInPagesFromItsEnd() async throws {
        let run = finishedRun(try state(commands: 40, output: 10))
        center.keep(run)
        try await waitUntil { run.hasLetGoOfTranscript }
        let kept = await center.readKeptRun(run.id, hostTaskID: host)
        let presentation = try XCTUnwrap(kept?.presentation())
        func read(_ cursor: String?, limit: Int) -> SessionToolText.Conversation? {
            SessionToolText.longConversation(presentation, workspaceURL: nil, turns: 4, cursor: cursor, limit: limit)
        }
        let whole = try XCTUnwrap(read(nil, limit: 100_000))
        XCTAssertNil(whole.cursor)
        XCTAssertTrue(whole.text.contains("다 봤어요."))

        var page = try XCTUnwrap(read(nil, limit: 300))
        XCTAssertTrue(page.text.contains("다 봤어요."), "The answer comes first")
        var joined = page.text
        while let cursor = page.cursor {
            page = try XCTUnwrap(read(cursor, limit: 300))
            joined = page.text + joined
        }
        XCTAssertEqual(joined, whole.text)
        XCTAssertNil(read("before:nothing#20", limit: 300))
        XCTAssertNil(read("before:nothing", limit: 300))
    }

    func testTheRunsOfAnArchivedTaskLeaveMemoryOnceTheirFileIsWritten() async throws {
        let run = finishedRun(try state(commands: 1, output: 10))
        let other = AgentRun(callerID: host, hostTaskID: UUID(), harness: .codex, prompt: "Other",
                             workspaceURL: URL(filePath: "C:\\work", directoryHint: .isDirectory), depth: 1)
        other.state = .completed
        center.add(other)
        center.keep(run)
        center.letGoOfRuns(hostedBy: host)
        for _ in 0..<200 where center.run(run.id) != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(center.run(run.id))
        XCTAssertNotNil(center.run(other.id))
        XCTAssertEqual(center.keptRun(run.id, hostTaskID: host)?.answer, "다 봤어요.")
    }

    func testEachQuestionOfTheSubagentsOfATaskIsNewOnce() {
        XCTAssertEqual(center.newRequests(among: ["second"], in: host), ["second"])
        XCTAssertEqual(center.newRequests(among: ["first", "second"], in: host), ["first"])
        XCTAssertEqual(center.newRequests(among: ["first", "second"], in: host), [])
        XCTAssertEqual(center.newRequests(among: ["first"], in: UUID()), ["first"])
        XCTAssertEqual(center.newRequests(among: ["first"], in: host), [])
        XCTAssertEqual(center.newRequests(among: [], in: host), [])
        XCTAssertEqual(center.newRequests(among: ["first"], in: host), ["first"], "Asked again after an answer")
    }

    func testTheNewestQuestionOfATaskIsTheOneThatCameLast() {
        XCTAssertEqual(center.newestRequest(among: ["first", "second"], in: host), "second")
        _ = center.newRequests(among: ["second"], in: host)
        XCTAssertEqual(center.newestRequest(among: ["first", "second"], in: host), "first", "Not noted yet, so it is new")
        _ = center.newRequests(among: ["first", "second"], in: host)
        XCTAssertEqual(center.newestRequest(among: ["first", "second"], in: host), "first")
        _ = center.newRequests(among: ["first", "second", "third"], in: host)
        XCTAssertEqual(center.newestRequest(among: ["first", "second", "third"], in: host), "third")
        XCTAssertEqual(center.newestRequest(among: ["first", "second"], in: host), "first")
        XCTAssertEqual(center.newestRequest(among: ["second"], in: host), "second")
        XCTAssertNil(center.newestRequest(among: [], in: host))
    }

    func testAQueuedChildKeepsTheTaskItsSubagentWorkedForOverARestart() throws {
        let child = UUID(), caller = UUID()
        center.enqueue(SessionToolCenter.QueuedStart(id: child, callerID: caller, hostTaskID: host, firstMessage: "하나 더",
                                                     laterMessages: ["문서도"]) { _ in })
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertEqual(SessionToolCenter(defaults: defaults).keptQueuedChildren(), [
            .init(id: child, callerID: caller, hostTaskID: host, firstMessage: "하나 더", laterMessages: ["문서도"])
        ])
        center.dequeue(child)
        XCTAssertTrue(SessionToolCenter(defaults: defaults).keptQueuedChildren().isEmpty)

        defaults.set([["id": child.uuidString, "caller": caller.uuidString, "first": "하나 더"]],
                     forKey: "Yardlet.sessionTools.queued")
        let earlier = try XCTUnwrap(SessionToolCenter(defaults: defaults).keptQueuedChildren().first)
        XCTAssertEqual(earlier.id, child)
        XCTAssertNil(earlier.hostTaskID)
        defaults.removeObject(forKey: "Yardlet.sessionTools.queued")
    }

    func testARunThatStillWorksStaysWhenItsTaskLetsGo() {
        let run = AgentRun(callerID: host, hostTaskID: host, harness: .codex, prompt: "Go on",
                           workspaceURL: URL(filePath: "C:\\work", directoryHint: .isDirectory), depth: 1)
        run.state = .running
        center.add(run)
        center.letGoOfRuns(hostedBy: host)
        XCTAssertNotNil(center.run(run.id))
    }

    private func finishedRun(_ state: CodexTaskState) -> AgentRun {
        let run = AgentRun(callerID: host, hostTaskID: host, harness: .codex, prompt: "코드를 살펴봐 줘",
                           workspaceURL: URL(filePath: "C:\\work", directoryHint: .isDirectory), depth: 1)
        run.codexState = state
        run.state = .completed
        run.answer = run.latestAnswer
        run.finishTranscript(run.entries)
        center.add(run)
        return run
    }

    private func waitUntil(_ isTrue: () -> Bool) async throws {
        for _ in 0..<500 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isTrue())
    }

    private func lines(_ presentation: ConversationPresentation?) -> [[String]] {
        presentation?.turns.map { ($0.work + $0.answers).map(\.id) } ?? []
    }

    func testAFinishedSubagentIsReadFromItsCopyWithEveryStep() async throws {
        let state = try state(commands: 3, output: 50)
        let run = finishedRun(state)
        let before = run.presentation()
        center.keep(run)
        try await waitUntil { run.hasLetGoOfTranscript }

        XCTAssertNil(run.codexState)
        XCTAssertTrue(run.entries.isEmpty)
        XCTAssertEqual(run.answer, "다 봤어요.")
        XCTAssertEqual(run.answerLine, "다 봤어요.")
        XCTAssertTrue(center.run(run.id) === run)
        let read = await center.readKeptRun(run.id, hostTaskID: host)
        let kept = try XCTUnwrap(read)
        XCTAssertEqual(kept.codexState?.thread?.turns.first?.items.map(\.content), state.thread?.turns.first?.items.map(\.content))

        let page = AgentRunPage(run.id, hostTaskID: host, center: center)
        XCTAssertNil(page.presentation())
        try await waitUntil { page.presentation() != nil }
        XCTAssertFalse(lines(before).isEmpty)
        XCTAssertEqual(lines(page.presentation()), lines(before))
        XCTAssertFalse(page.isMissing)
    }

    func testAnOpenPageKeepsWhatItShows() async throws {
        let run = finishedRun(try state(commands: 2, output: 50))
        let page = AgentRunPage(run.id, hostTaskID: host, center: center)
        let shown = page.presentation()
        center.keep(run)
        try await waitUntil { run.hasLetGoOfTranscript }
        XCTAssertNotNil(shown)
        XCTAssertEqual(page.presentation(), shown)
    }

    func testASubagentThatCanGoOnKeepsItsConversation() async throws {
        let run = finishedRun(try state(commands: 1, output: 50))
        run.idleSince = .now
        center.keep(run)
        await center.keptRunWriter.flushed()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(run.hasLetGoOfTranscript)
        XCTAssertNotNil(run.codexState)
        run.idleSince = nil
        center.letGo(of: run)
        XCTAssertTrue(run.hasLetGoOfTranscript)
    }

    func testASubagentWithoutACopyOnDiskKeepsItsConversation() async throws {
        try Data("in the way".utf8).write(to: directory)
        let run = finishedRun(try state(commands: 1, output: 50))
        center.keep(run)
        await center.keptRunWriter.flushed()
        try await Task.sleep(for: .milliseconds(100))
        center.letGo(of: run)
        XCTAssertFalse(run.hasLetGoOfTranscript)
        XCTAssertNotNil(run.codexState)
    }

    func testARestoredSubagentIsWrittenDownAsCutOffWithItsEarlierSteps() async throws {
        let turns = try XCTUnwrap(try state(commands: 2, output: 50).thread).turns.map(KeptCodexTurn.init)
        let run = AgentRun(callerID: host, hostTaskID: host, harness: .codex, prompt: "코드를 살펴봐 줘",
                           workspaceURL: URL(filePath: "C:\\work", directoryHint: .isDirectory), depth: 1)
        run.state = .interrupted
        run.finishTranscript([])
        center.add(run)
        center.keep(run, codexTurns: turns)
        try await waitUntil { run.hasLetGoOfTranscript }
        let kept = try XCTUnwrap(center.keptRun(run.id, hostTaskID: host))
        XCTAssertEqual(kept.state, AgentRun.State.interrupted.word)
        XCTAssertEqual(kept.codexTurns, turns)
        let page = AgentRunPage(run.id, hostTaskID: host, center: center)
        try await waitUntil { page.presentation() != nil }
    }

    func testAPageOfALostCopySaysSo() async throws {
        let page = AgentRunPage(UUID(), hostTaskID: host, center: center)
        XCTAssertNil(page.presentation())
        try await waitUntil { page.isMissing }
    }
}
