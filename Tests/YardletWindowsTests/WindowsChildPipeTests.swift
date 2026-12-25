import Foundation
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
        let process = command("ping -n 9 127.0.0.1")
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
            wait(for: [started], timeout: 10)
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

    func testReadingStopsWhenAnotherProgramKeepsTheOutputOpen() async throws {
        let pipe = Pipe()
        defer { try? pipe.fileHandleForWriting.close() }
        try pipe.fileHandleForWriting.write(contentsOf: Data("kept".utf8))
        let data = await PipeOutput(reading: pipe.fileHandleForReading).finish(within: .milliseconds(500))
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
}
