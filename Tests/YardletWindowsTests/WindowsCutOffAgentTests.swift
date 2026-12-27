import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsCutOffAgentTests: XCTestCase {
    private let suite = "WindowsCutOffAgentTests-\(UUID().uuidString)"
    private let folder = FileManager.default.temporaryDirectory
        .appending(path: "yardlet 하위 \(UUID().uuidString)", directoryHint: .isDirectory)

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    func testARunningSubagentIsKnownAfterACrashOnce() throws {
        let host = UUID()
        let before = try makeCenter()
        let running = run(host), finished = run(host), judge = run(host)
        judge.isEvaluationJudge = true
        running.notifiesCaller = true
        for run in [running, finished, judge] {
            before.add(run)
            before.noteRunning(run)
        }
        finished.state = .completed
        before.noteEnded(finished.id)
        before.keep(finished)
        before.keptRunWriter.flush()

        let after = try makeCenter()
        let cut = after.takeInterrupted()
        XCTAssertEqual(cut.map(\.id), [running.id])
        XCTAssertEqual(cut.first?.hostTaskID, host)
        XCTAssertEqual(cut.first?.tellsCaller, true)
        XCTAssertEqual(after.keptRun(running.id, hostTaskID: host)?.prompt, "Count the files")
        XCTAssertEqual(after.keptRun(running.id, hostTaskID: host)?.wasCutOff, true)
        XCTAssertEqual(after.keptRun(finished.id, hostTaskID: host)?.wasCutOff, false)
        XCTAssertNil(after.keptRun(judge.id, hostTaskID: host))
        XCTAssertTrue(after.takeInterrupted().isEmpty)
    }

    func testAQuitAndTheNoteOfARunningSubagentCountOnce() throws {
        let center = try makeCenter()
        let cut = run(UUID())
        center.add(cut)
        center.noteRunning(cut)
        center.noteInterrupted([.init(id: cut.id, hostTaskID: cut.hostTaskID, interruptedAt: Date(), tellsCaller: false)])
        XCTAssertEqual(center.takeInterrupted().map(\.tellsCaller), [false])
        XCTAssertTrue(center.takeInterrupted().isEmpty)
    }

    func testACutOffSubagentIsKnownUntilItsTaskIsTold() throws {
        let first = SessionToolCenter.InterruptedRun(id: UUID(), hostTaskID: UUID(), interruptedAt: Date(), tellsCaller: true)
        let second = SessionToolCenter.InterruptedRun(id: UUID(), hostTaskID: UUID(), interruptedAt: Date(), tellsCaller: true)
        try makeCenter().noteInterrupted([first])
        let center = try makeCenter()
        center.noteInterrupted(center.takeInterrupted())
        center.noteInterrupted([second])
        XCTAssertEqual(Set(try makeCenter().takeInterrupted().map(\.id)), [first.id, second.id])
        center.noteInterrupted([first, second])
        center.forgetInterrupted(first.id)
        XCTAssertEqual(try makeCenter().takeInterrupted(), [second])
        center.noteInterrupted([second])
        center.forgetInterrupted(second.id)
        XCTAssertTrue(try makeCenter().takeInterrupted().isEmpty)
    }

    func testADeletedTaskLeavesNoSubagentBehind() throws {
        let host = UUID()
        let center = try makeCenter()
        let gone = run(host), other = run(UUID())
        for run in [gone, other] {
            center.add(run)
            center.noteRunning(run)
        }
        center.forget(host)
        XCTAssertNil(center.keptRun(gone.id, hostTaskID: host))
        XCTAssertEqual(center.takeInterrupted().map(\.id), [other.id])
    }

    private func makeCenter() throws -> SessionToolCenter {
        let center = SessionToolCenter(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        center.runDirectory = folder
        return center
    }

    private func run(_ host: UUID) -> AgentRun {
        let run = AgentRun(callerID: host, hostTaskID: host, harness: .claudeCode, prompt: "Count the files",
                           workspaceURL: URL(filePath: "C:/work", directoryHint: .isDirectory), depth: 1)
        run.state = .running
        return run
    }
}
