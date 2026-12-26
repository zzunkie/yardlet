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

    func testWhatFinishedSubagentsHoldInMemory() async throws {
        let count = 20, own = ProcessInfo.processInfo.processIdentifier, table = LiveProcessTable()
        func memory() throws -> Int64 { Int64(try XCTUnwrap(table.usage(of: own)).memoryBytes) }
        let start = try memory()
        var runs: [AgentRun] = []
        for _ in 0..<count { runs.append(finishedRun(try state(commands: 150, output: 8_000))) }
        let held = try memory()
        for run in runs { center.keep(run) }
        try await waitUntil { runs.allSatisfy(\.hasLetGoOfTranscript) }
        let after = try memory()
        print("[memory] one finished subagent, 150 commands of 8 KB: \((held - start) / Int64(count) / 1024) KB before, "
            + "\((after - start) / Int64(count) / 1024) KB after")
        XCTAssertLessThan(after, held)
    }
}
