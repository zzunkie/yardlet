import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsChildPipeTests: XCTestCase {
    private func command(_ line: String) -> Process {
        let process = Process()
        process.executableURL = URL(filePath: #"C:\Windows\System32\cmd.exe"#)
        process.arguments = ["/d", "/c", line]
        process.standardInput = FileHandle.childNullDevice()
        return process
    }

    private func longOne() -> Process {
        let process = command("ping -n 60 127.0.0.1")
        process.standardInput = Pipe.childInput()
        process.standardOutput = Pipe.childOutput()
        process.standardError = Pipe.childOutput()
        return process
    }

    private func answer(of process: Process, through output: Pipe) throws -> String {
        process.standardOutput = output
        try NativeProcessTree.run(process)
        return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func testAnAnswerEndsWithItsOwnProgram() throws {
        let output = Pipe.childOutput(), other = longOne()
        try NativeProcessTree.run(other)
        defer { NativeProcessTree.terminate(process: other) }
        XCTAssertEqual(try answer(of: command("echo done"), through: output), "done")
        XCTAssertTrue(other.isRunning)
    }

    func testAnAnswerEndsWithItsOwnProgramWhenAnotherStartsAtTheSameTime() throws {
        for _ in 0..<4 {
            let other = longOne(), started = expectation(description: "other program")
            Thread.detachNewThread {
                do { try NativeProcessTree.run(other) } catch { XCTFail("\(error)") }
                started.fulfill()
            }
            XCTAssertEqual(try answer(of: command("echo done"), through: .childOutput()), "done")
            wait(for: [started], timeout: 30)
            XCTAssertTrue(other.isRunning)
            NativeProcessTree.terminate(process: other)
        }
    }

    func testAProgramThatDidNotStartLeavesItsPipeToItself() throws {
        let output = Pipe.childOutput(), missing = Process(), other = longOne()
        missing.executableURL = URL(filePath: #"C:\Windows\System32\no-such-program.exe"#)
        missing.standardOutput = output
        XCTAssertThrowsError(try NativeProcessTree.run(missing))
        try NativeProcessTree.run(other)
        defer { NativeProcessTree.terminate(process: other) }
        XCTAssertEqual(try answer(of: command("echo done"), through: output), "done")
        XCTAssertTrue(other.isRunning)
    }

    private struct Left {
        weak var process: Process?
        weak var output: Pipe?
        var isGone: Bool { process == nil && output == nil }
    }

    private func expectGone(_ left: Left) async throws {
        let start = ContinuousClock.now
        while !left.isGone, ContinuousClock.now - start < .seconds(20) { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(left.isGone)
    }

    func testAnEndedProgramLeavesNothingOpen() async throws {
        func run() throws -> Left {
            let process = command("echo done"), output = Pipe.childOutput()
            XCTAssertEqual(try answer(of: process, through: output), "done")
            return Left(process: process, output: output)
        }
        try await expectGone(run())
    }

    func testAnEndedProgramThatWasWaitedForLeavesNothingOpen() async throws {
        func run() async throws -> Left {
            let process = command("echo done"), output = Pipe.childOutput()
            process.standardOutput = output
            let exit = try ProcessExit(running: process)
            let data = await PipeOutput(reading: output.fileHandleForReading).finish(within: .seconds(60))
            XCTAssertEqual(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), "done")
            let hasEnded = await exit.wait(timeout: .seconds(60))
            XCTAssertTrue(hasEnded)
            return Left(process: process, output: output)
        }
        try await expectGone(run())
    }

    private static func handles() -> Int {
        var count: DWORD = 0
        GetProcessHandleCount(GetCurrentProcess(), &count)
        return Int(count)
    }

    func testAnEndedThreadLeavesNoHandle() async throws {
        let before = Self.handles()
        for _ in 0..<300 {
            await withCheckedContinuation { continuation in
                WindowsThread.start("test") { continuation.resume() }
            }
        }
        XCTAssertLessThan(Self.handles() - before, 150)
    }

    func testReadingStopsWhenAnotherProgramKeepsTheOutputOpen() async throws {
        let pipe = Pipe()
        defer { try? pipe.fileHandleForWriting.close() }
        try pipe.fileHandleForWriting.write(contentsOf: Data("kept".utf8))
        let data = await PipeOutput(reading: pipe.fileHandleForReading).finish(within: .seconds(2))
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "kept")
    }

    func testReadingEndsWithTheOutput() async throws {
        let pipe = Pipe()
        try pipe.fileHandleForWriting.write(contentsOf: Data("whole".utf8))
        try pipe.fileHandleForWriting.close()
        let start = ContinuousClock.now
        let data = await PipeOutput(reading: pipe.fileHandleForReading).finish(within: .seconds(60))
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "whole")
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(30))
    }

    private static let shell = URL(filePath: #"C:\Windows\System32\cmd.exe"#)
    private static let leavesAnother = ["/d", "/c", "echo first& start /b ping -n 40 127.0.0.1"]

    private func assertQuick(_ start: ContinuousClock.Instant, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(30), file: file, line: line)
    }

    func testAnAccountCheckEndsWithItsProgram() async throws {
        let start = ContinuousClock.now
        let result = try await AccountCommandRunner.run(executableURL: Self.shell, arguments: Self.leavesAnother)
        XCTAssertTrue(result.output.hasPrefix("first"))
        XCTAssertEqual(result.exitCode, 0)
        assertQuick(start)
    }

    func testACommandEndsWithItsProgram() async {
        let start = ContinuousClock.now
        let result = await CLIProcess.run(CLICommand(executable: Self.shell, arguments: Self.leavesAnother, timeout: .seconds(60)))
        XCTAssertTrue(result.stdout.hasPrefix("first"))
        XCTAssertEqual(result.exitCode, 0)
        assertQuick(start)
    }

    func testAModelListEndsWithItsProgram() async throws {
        let start = ContinuousClock.now
        let output = try await StructuredHeadlessAdapter.runCatalogCommand(
            Self.shell, Self.leavesAnother, workspaceURL: FileManager.default.temporaryDirectory).get()
        XCTAssertTrue(output.stdout.hasPrefix("first"))
        assertQuick(start)
    }

    func testAModelListThatNeverEndsIsGivenUp() {
        let start = ContinuousClock.now
        XCTAssertThrowsError(try StructuredHeadlessAdapter.runCatalogCommandSync(
            Self.shell, ["/d", "/c", "ping -n 60 127.0.0.1"], workspaceURL: FileManager.default.temporaryDirectory,
            limit: .milliseconds(500)))
        assertQuick(start)
    }

    func testChunksEndWithTheirProgram() async throws {
        let process = command("echo first& start /b ping -n 40 127.0.0.1"), pipe = Pipe.childOutput()
        process.standardOutput = pipe
        let start = ContinuousClock.now
        let exit = try ProcessExit(running: process)
        var data = Data()
        for await chunk in pipe.fileHandleForReading.chunks(until: exit) { data.append(chunk) }
        XCTAssertTrue(String(decoding: data, as: UTF8.self).hasPrefix("first"))
        assertQuick(start)
    }

    func testAnAgentThatLeavesAnotherProgramRunningHasEnded() async throws {
        let start = ContinuousClock.now
        let channel = try LineDelimitedProcessChannel(
            .init(executableURL: Self.shell, arguments: ["/d", "/c", "start /b ping -n 40 127.0.0.1& exit 5"]), stderrLimit: 64)
        defer { channel.stop() }
        var last: LineDelimitedProcessChannel.Event?
        for await event in channel.events { last = event }
        XCTAssertEqual(last, .exited(code: 5, stderr: ""))
        XCTAssertFalse(channel.isRunning)
        XCTAssertEqual(channel.exitCode, 5)
        assertQuick(start)
    }

    func testAProgramThatNeverReadsCanStillBeStopped() async throws {
        weak var left: LineDelimitedProcessChannel?
        func run() throws {
            let channel = try LineDelimitedProcessChannel(
                .init(executableURL: Self.shell, arguments: ["/d", "/c", "ping -n 60 127.0.0.1"]), stderrLimit: 64, waitingLimit: 1024)
            left = channel
            let start = ContinuousClock.now
            try channel.write(Data(repeating: 65, count: 1 << 20))
            XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
            XCTAssertThrowsError(try channel.write(Data("too much waits\n".utf8)))
            XCTAssertTrue(channel.isRunning)
            channel.stop()
            XCTAssertLessThan(ContinuousClock.now - start, .seconds(10))
            XCTAssertThrowsError(try channel.write(Data("late\n".utf8)))
            while channel.isRunning, ContinuousClock.now - start < .seconds(20) { Thread.sleep(forTimeInterval: 0.01) }
            XCTAssertFalse(channel.isRunning)
        }
        try run()
        let start = ContinuousClock.now
        while left != nil, ContinuousClock.now - start < .seconds(20) { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertNil(left)
    }

    func testTheInputEndsAfterWhatWasWritten() async throws {
        let channel = try LineDelimitedProcessChannel(
            .init(executableURL: URL(filePath: #"C:\Windows\System32\sort.exe"#)), stderrLimit: 64)
        for index in (0..<2_000).reversed() { try channel.write(Data("\(10_000 + index)\r\n".utf8)) }
        channel.end(after: .seconds(30))
        XCTAssertThrowsError(try channel.write(Data("late\r\n".utf8)))
        var events: [LineDelimitedProcessChannel.Event] = []
        for await event in channel.events { events.append(event) }
        XCTAssertEqual(events, (0..<2_000).map { .line(Data("\(10_000 + $0)".utf8)) } + [.exited(code: 0, stderr: "")])
    }

    func testAVersionThatNeverComesIsGivenUp() throws {
        let search = ExecutableLookup.current.searchPath(in: ProcessInfo.processInfo.environment)
        try XCTSkipIf(ExecutableLookup.current.find("node", inSearchPath: search) == nil, "npm's launcher needs Node.js")
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-version-\(Foundation.UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appending(path: "node_modules/slow/cli.js"), launcher = folder.appending(path: "slow.cmd")
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("console.log('9.9.9'); setInterval(() => {}, 1000);".utf8).write(to: script)
        try Data("@node \"%~dp0\\node_modules\\slow\\cli.js\" %*\r\n".utf8).write(to: launcher)
        let before = Set(NativeProcessTree.contained.keys), start = ContinuousClock.now
        XCTAssertThrowsError(try HarnessRuntimeVersionProbe.output(executableURL: launcher, limit: .seconds(1))) {
            XCTAssertEqual($0 as? HarnessAdapterError, .processExited(code: -1, message: L10n.string("Timed out")))
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(20))
        XCTAssertTrue(Set(NativeProcessTree.contained.keys).isSubset(of: before))
    }

    func testAPersonalAgentsCommandEndsWithItsProgram() async {
        let start = ContinuousClock.now
        let result = await HermesCLIRun.run(Self.shell, arguments: Self.leavesAnother, timeout: .seconds(60))
        XCTAssertTrue(result.stdout.hasPrefix("first"))
        XCTAssertEqual(result.exitCode, 0)
        assertQuick(start)
    }

    func testAPersonalAgentsCommandThatTakesTooLongEndsWithItsChildren() async throws {
        let before = Set(NativeProcessTree.contained.keys), start = ContinuousClock.now
        let run = Task {
            await HermesCLIRun.run(Self.shell, arguments: ["/d", "/c", "ping -n 40 127.0.0.1"], timeout: .seconds(10))
        }
        func own() -> [Int32] { NativeProcessTree.contained.filter { !before.contains($0.key) }.flatMap(\.value) }
        while own().count < 2, ContinuousClock.now - start < .seconds(10) { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertGreaterThanOrEqual(own().count, 2)
        let result = await run.value
        XCTAssertEqual(result.exitCode, -1)
        XCTAssertTrue(own().isEmpty)
        assertQuick(start)
    }

    func testHowAProgramEndedIsKnown() async throws {
        for (code, status, endedItself) in [(0, 0, true), (7, 7, true), (-1, -1, true), (3, 3, false), (-1_073_741_819, -1_073_741_819, false)] {
            let exit = try ProcessExit(running: command("exit \(code)"))
            let hasEnded = await exit.wait(timeout: .seconds(60))
            XCTAssertTrue(hasEnded)
            XCTAssertEqual(exit.status, Int32(status))
            XCTAssertEqual(exit.end?.endedItself, endedItself)
        }
    }

    func testProgramsWhoseOutputWasReadLeaveNoHandle() async throws {
        func run(_ count: Int) async {
            for _ in 0..<count {
                let result = await CLIProcess.run(CLICommand(executable: Self.shell, arguments: ["/d", "/c", "echo done"],
                                                             timeout: .seconds(60)))
                XCTAssertEqual(result.exitCode, 0)
            }
        }
        await run(20)
        try await Task.sleep(for: .seconds(4))
        let before = Self.handles()
        await run(60)
        let start = ContinuousClock.now
        while Self.handles() - before > 30, ContinuousClock.now - start < .seconds(20) { try await Task.sleep(for: .milliseconds(200)) }
        XCTAssertLessThanOrEqual(Self.handles() - before, 30)
    }

    func testAProgramThatWritesOnAfterTheReadingStoppedIsRefusedInsteadOfHanging() async throws {
        let pipe = Pipe()
        try pipe.fileHandleForWriting.write(contentsOf: Data("kept".utf8))
        _ = await PipeOutput(reading: pipe.fileHandleForReading).finish(within: .milliseconds(300))
        let refused = expectation(description: "the writing ended")
        Thread.detachNewThread {
            do {
                for _ in 0..<64 { try pipe.fileHandleForWriting.write(contentsOf: Data(repeating: 65, count: 4096)) }
            } catch { refused.fulfill() }
        }
        await fulfillment(of: [refused], timeout: 30)
    }

    func testALimitEndsTheReading() async throws {
        let pipe = Pipe()
        defer { try? pipe.fileHandleForWriting.close() }
        let output = PipeOutput(reading: pipe.fileHandleForReading, limit: 3)
        try pipe.fileHandleForWriting.write(contentsOf: Data("enough".utf8))
        let data = await output.whole()
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "enough")
    }
}
