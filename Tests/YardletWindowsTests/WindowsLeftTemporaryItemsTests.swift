import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsLeftTemporaryItemsTests: XCTestCase {
    private var root = URL(filePath: "")
    private let files = FileManager.default

    override func setUpWithError() throws {
        root = files.temporaryDirectory.appending(path: "yardlet-left-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? files.removeItem(at: root) }

    private var later: Date { Date() + WindowsLeftTemporaryItems.age + 3600 }

    private var names: Set<String> { Set((try? files.contentsOfDirectory(atPath: root.nativePath)) ?? []) }

    private func folder(_ name: String, files names: [String] = []) throws -> String {
        let folder = root.appending(path: name, directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in names { try Data("a".utf8).write(to: folder.appending(path: name)) }
        return name
    }

    private func file(_ name: String) throws -> String {
        try Data("a".utf8).write(to: root.appending(path: name))
        return name
    }

    func testWhatEndedRunsLeftGoesAfterThreeDays() throws {
        let left = [
            try folder("Yardlet-ClaudeUsage-\(UUID().uuidString)"), try folder("Yardlet-CLICheck-\(UUID().uuidString)"),
            try folder("yardlet-shell-\(UUID().uuidString)", files: ["command"]),
            try file("nhc-diff-\(UUID().uuidString).txt"), try file("nhc-diff-\(UUID().uuidString).err"),
            try file("nhc-worktree-\(UUID().uuidString).out"), try folder("nhc-empty-\(UUID().uuidString)"),
            try folder("yardlet-opencode-usage-\(UUID().uuidString)", files: ["opencode.db", "opencode.db-wal"]),
            try folder("Yardlet browser import \(UUID().uuidString)", files: ["Cookies"]),
            try file("nhc-paths-\(UUID().uuidString).txt"),
            try file("nhc-index-\(UUID().uuidString)"), try file("nhc-index-\(UUID().uuidString).lock")
        ]
        XCTAssertEqual(WindowsLeftTemporaryItems.remove(in: root, startedAt: later), [])
        XCTAssertEqual(names, Set(left))
        XCTAssertEqual(Set(WindowsLeftTemporaryItems.remove(in: root, startedAt: later, now: later)), Set(left))
        XCTAssertEqual(names, [])
    }

    func testWhatThisRunMadeStaysHoweverOldItIs() throws {
        let started = Date() - 60
        let shell = try folder("yardlet-shell-\(UUID().uuidString)", files: ["command"])
        XCTAssertEqual(WindowsLeftTemporaryItems.remove(in: root, startedAt: started, now: later), [])
        XCTAssertEqual(names, [shell])
    }

    func testOtherNamesAndFullFoldersStay() throws {
        let kept = [
            try folder("Yardlet-ClaudeUsage-notes"), try folder("Yardlet Pasted Images", files: ["a.png"]),
            try folder("my-Yardlet-ClaudeUsage-\(UUID().uuidString)"),
            try folder("yardlet-shell-\(UUID().uuidString)", files: ["1", "2", "3", "4", "5"]),
            try folder("nhc-diff-\(UUID().uuidString).txt"), try file("Yardlet-ClaudeUsage-\(UUID().uuidString)"),
            try file("nhc-diff-\(UUID().uuidString)-mine.txt"), try file("nhc-diff-\(UUID().uuidString)"),
            try file("nhc-index-\(UUID().uuidString)-2"), try file("nhc-index-mine")
        ]
        let nested = try folder("Yardlet-CLICheck-\(UUID().uuidString)")
        _ = try folder(nested + "/inner")
        XCTAssertEqual(WindowsLeftTemporaryItems.remove(in: root, startedAt: later, now: later), [])
        XCTAssertEqual(names, Set(kept + [nested]))
    }

    func testAFileForAProgramsOutputIsMadeNewAndMayGoWhileTheProgramHoldsIt() async throws {
        let file = root.appending(path: "nhc-worktree-\(UUID().uuidString).out", directoryHint: .notDirectory)
        let output = try TemporaryItem.makeForOutput(file)
        XCTAssertThrowsError(try TemporaryItem.makeForOutput(file)) {
            XCTAssertEqual(WindowsSystemErrorWords.code($0 as NSError), 80)
        }
        let process = Process(), input = Pipe.childInput()
        process.executableURL = URL(filePath: ProcessInfo.processInfo.environment["ComSpec"] ?? #"C:\Windows\System32\cmd.exe"#)
        process.arguments = ["/d", "/c", "echo ready& set /p answer="]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.childNullDevice()
        let exit = try ProcessExit(running: process)
        try output.close()
        let reader = try FileHandle(forReadingFrom: file)
        for _ in 0..<600 where try reader.seekToEnd() < 7 { try await Task.sleep(for: .milliseconds(100)) }
        try reader.seek(toOffset: 0)
        XCTAssertEqual(try reader.readToEnd(), Data("ready\r\n".utf8))
        try reader.close()
        TemporaryItem.remove(file)
        XCTAssertFalse(files.fileExists(atPath: file.nativePath))
        try input.fileHandleForWriting.close()
        let ended = await exit.wait(timeout: .seconds(60))
        XCTAssertTrue(ended)
    }

    func testAFolderAProgramStillRunsInGoesOnceItHasEnded() async throws {
        let folder = root.appending(path: "Yardlet-ClaudeUsage-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let process = Process(), input = Pipe.childInput(), output = Pipe.childOutput()
        process.executableURL = URL(filePath: ProcessInfo.processInfo.environment["ComSpec"] ?? #"C:\Windows\System32\cmd.exe"#)
        process.arguments = ["/d", "/c", "echo ready& set /p answer="]
        process.currentDirectoryURL = folder
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.childNullDevice()
        let exit = try ProcessExit(running: process)
        XCTAssertFalse(output.fileHandleForReading.availableData.isEmpty)
        TemporaryItem.remove(folder)
        XCTAssertTrue(files.fileExists(atPath: folder.nativePath))
        try input.fileHandleForWriting.close()
        let ended = await exit.wait(timeout: .seconds(60))
        XCTAssertTrue(ended)
        for _ in 0..<600 where files.fileExists(atPath: folder.nativePath) { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertFalse(files.fileExists(atPath: folder.nativePath))
    }
}
