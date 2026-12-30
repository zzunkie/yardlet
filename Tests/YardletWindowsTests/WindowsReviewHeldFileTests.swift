import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsReviewHeldFileTests: XCTestCase {
    private var root = FileManager.default.temporaryDirectory
    private var held: [HANDLE] = []
    private let service = GitDiffService()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-잠긴 검토-\(Foundation.UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try git("init", "-q", "-b", "main")
        try git("config", "core.autocrlf", "false")
        for path in ["글 [1].txt", "one.txt"] { try write("하나\n", to: path) }
        try git("add", "--all")
        try git("commit", "-q", "-m", "첫 커밋")
    }

    override func tearDown() {
        letGo()
        try? FileManager.default.removeItem(at: root)
    }

    func testAFileAnotherProgramHoldsIsNamedAndTheRestIsShown() async throws {
        for path in ["글 [1].txt", "one.txt"] { try write("하나\n둘\n", to: path) }
        for path in ["~$보고서.docx", "free.txt"] { try write("new\n", to: path) }
        try hold("글 [1].txt")
        try hold("~$보고서.docx")
        let seen = try await service.load(workspaceURL: root)
        XCTAssertFalse(seen.isTruncated)
        XCTAssertEqual(seen.files.map(\.path), ["one.txt", "글 [1].txt", "free.txt", "~$보고서.docx"])
        XCTAssertEqual(seen.files.map(\.isUnreadable), [false, true, false, true])
        XCTAssertEqual(seen.files.map(\.status), ["Modified", "Modified", "Added", "Added"].map { L10n.string($0) })
        XCTAssertEqual(seen.files.map(\.additionCount), [1, 0, 1, 0])
        XCTAssertEqual(seen.files.last?.shownLines.map(\.text),
                       [L10n.string("This file can't be read now. Another program may have it open.")])
        let summary = try await service.changeSummary(workspaceURL: root)
        XCTAssertEqual([summary.fileCount, summary.additions, summary.deletions], [4, 1, 0])

        try await service.mutate(.stage, workspaceURL: root, expected: seen)
        let staged = try await service.load(workspaceURL: root, target: .staged)
        XCTAssertEqual(staged.files.map(\.path), ["free.txt", "one.txt"])
        let rest = try await service.load(workspaceURL: root)
        XCTAssertEqual(rest.files.map(\.path), ["글 [1].txt", "~$보고서.docx"])
        XCTAssertTrue(rest.changeableFiles.isEmpty)

        letGo()
        let free = try await service.load(workspaceURL: root)
        XCTAssertEqual(free.files.map(\.additionCount), [1, 1])
        XCTAssertEqual(free.changeableFiles.count, 2)
    }

    func testAFileHeldInPartIsNamedToo() async throws {
        for path in ["data.db", "free.txt"] { try write("new\n", to: path) }
        try hold("data.db", sharing: FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)
        XCTAssertTrue(LockFile(try XCTUnwrap(held.last), 0, 0, 2, 0))
        let seen = try await service.load(workspaceURL: root)
        XCTAssertEqual(seen.files.map(\.path), ["free.txt", "data.db"])
        XCTAssertEqual(seen.files.map(\.isUnreadable), [false, true])
    }

    func testAHeldFileShowsWhatWasStaged() async throws {
        try write("하나\n둘\n", to: "one.txt")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)],
                                              ofItemAtPath: root.appending(path: "one.txt").nativePath)
        try git("add", "--all")
        let before = try await service.load(workspaceURL: root, target: .staged)
        XCTAssertEqual([before.additionCount, before.deletionCount], [1, 0])
        try hold("one.txt")
        let during = try await service.load(workspaceURL: root, target: .staged)
        XCTAssertEqual(during, before)
    }

    func testDiscardingBesideAHeldFileNamesItAndPutsTheRestBack() async throws {
        try write("하나\n", to: "two.txt")
        try git("add", "--all")
        try git("commit", "-q", "-m", "둘")
        let paths = ["one.txt", "two.txt", "글 [1].txt"]
        for path in paths { try write("하나\n둘\n", to: path) }
        let seen = try await service.load(workspaceURL: root)
        XCTAssertEqual(seen.files.map(\.path), paths)
        try hold("two.txt", sharing: FILE_SHARE_READ)
        do {
            try await service.mutate(.discard, workspaceURL: root, expected: seen)
            XCTFail("A held file can't be put back")
        } catch let GitDiffServiceError.commandFailed(code, message) {
            XCTAssertTrue(message.contains("two.txt"), message)
            XCTAssertEqual(GitDiffServiceError.commandFailed(code: code, message: message).errorDescription,
                           L10n.format("Git may not read or change a file here, or another program has it open: %@", message))
        }
        let left = try await service.load(workspaceURL: root)
        XCTAssertEqual(left.files.map(\.path), ["two.txt"])
        XCTAssertEqual(try Data(contentsOf: root.appending(path: "two.txt")), Data("하나\n둘\n".utf8))
    }

    private func hold(_ path: String, sharing: Int32 = 0) throws {
        let handle = root.appending(path: path).nativePath.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(sharing), nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        let made = try XCTUnwrap(handle)
        XCTAssertNotEqual(made, INVALID_HANDLE_VALUE)
        held.append(made)
    }

    private func letGo() {
        for handle in held { CloseHandle(handle) }
        held = []
    }

    private func write(_ text: String, to path: String) throws {
        try Data(text.utf8).write(to: root.appending(path: path))
    }

    private func git(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = GitExecutableLocator.preferredURL()
        process.arguments = ["-c", "commit.gpgsign=false"] + arguments
        process.currentDirectoryURL = root
        process.environment = ProcessInfo.processInfo.environment.merging([
            "GIT_AUTHOR_NAME": "Fixture", "GIT_AUTHOR_EMAIL": "fixture@example.test",
            "GIT_COMMITTER_NAME": "Fixture", "GIT_COMMITTER_EMAIL": "fixture@example.test",
        ]) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, arguments.joined(separator: " "))
    }
}
