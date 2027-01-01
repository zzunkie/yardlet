import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsDiscardTests: XCTestCase {
    private var root = FileManager.default.temporaryDirectory
    private let service = GitDiffService()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-버리기-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try git("init", "-q", "-b", "main")
        try write("one\n", to: "Readme.md")
        try write("two\n", to: "src/a.txt")
        try write("three\n", to: "École.txt")
        try git("add", "--all")
        try git("commit", "-q", "-m", "Seed")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func testAFileRenamedOnlyInCaseIsNeverDeleted() async throws {
        try git("config", "core.ignorecase", "false")
        try rename("Readme.md", to: "README.md")
        try await assertRefused("README.md", trackedAs: "Readme.md", keeping: "one\n")
        try write("mine\n", to: "README.md")
        try write("new\n", to: "new.txt")
        try await assertRefused("README.md", trackedAs: "Readme.md", keeping: "mine\n")
        XCTAssertEqual(try text(of: "new.txt"), "new\n")
    }

    func testAHalfStagedRenameInCaseIsNotDeleted() async throws {
        try git("config", "core.ignorecase", "false")
        try rename("Readme.md", to: "README.md")
        try git("rm", "-q", "--cached", "Readme.md")
        try await assertRefused("README.md", trackedAs: "Readme.md", keeping: "one\n")
        try git("reset", "-q")
        try git("add", "--intent-to-add", "README.md")
        try await assertRefused("README.md", trackedAs: "Readme.md", keeping: "one\n")
    }

    func testAStagedRenameInCaseIsATrackedFile() async throws {
        for ignoresCase in ["true", "false", nil] {
            if let ignoresCase { try git("config", "core.ignorecase", ignoresCase) } else {
                try git("config", "--unset", "core.ignorecase")
            }
            try rename("Readme.md", to: "README.md")
            try git("rm", "-q", "--cached", "Readme.md")
            try git("add", "README.md")
            try write("mine\n", to: "README.md")
            try write("new\n", to: "new.txt")
            let seen = try await service.load(workspaceURL: root)
            XCTAssertEqual(Set(seen.files.map(\.path)), ["README.md", "new.txt"])
            try await service.mutate(.discard, workspaceURL: root, expected: seen)
            XCTAssertEqual(try text(of: "README.md"), "one\n")
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "new.txt").nativePath))
            try rename("README.md", to: "Readme.md")
            try git("reset", "-q", "--hard")
        }
    }

    func testAFolderRenamedOnlyInCaseKeepsItsFiles() async throws {
        try git("config", "core.ignorecase", "false")
        try rename("src", to: "Src")
        try await assertRefused("Src/a.txt", trackedAs: "src/a.txt", keeping: "two\n")
    }

    func testLettersGitDoesNotFoldAreFoldedByTheDisk() async throws {
        try git("config", "core.ignorecase", "true")
        try rename("École.txt", to: "école.txt")
        try await assertRefused("école.txt", trackedAs: "École.txt", keeping: "three\n")
    }

    func testANewFileOfAnotherNameIsStillRemoved() async throws {
        try git("config", "core.ignorecase", "false")
        try rename("Readme.md", to: "Lies mich.md")
        let seen = try await service.load(workspaceURL: root)
        try await service.mutate(.discard, workspaceURL: root, expected: seen)
        XCTAssertEqual(try text(of: "Readme.md"), "one\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "Lies mich.md").nativePath))
    }

    func testANewFileWithALongPathIsRemovedAndAChangedOnePutBack() async throws {
        let folder = (1...3).map { _ in String(repeating: "d", count: 90) }.joined(separator: "/")
        try write("old\n", to: folder + "/kept.txt")
        try git("-c", "core.longpaths=true", "add", "--all")
        try git("-c", "core.longpaths=true", "commit", "-q", "-m", "Deep")
        try write("changed\n", to: folder + "/kept.txt")
        try write("new\n", to: folder + "/new.txt")
        XCTAssertGreaterThan(root.appending(path: folder).nativePath.utf16.count, 260)
        let seen = try await service.load(workspaceURL: root)
        XCTAssertEqual(Set(seen.files.map(\.path)), [folder + "/kept.txt", folder + "/new.txt"])
        try await service.mutate(.discard, workspaceURL: root, expected: seen)
        XCTAssertEqual(try text(of: folder + "/kept.txt"), "old\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: folder + "/new.txt").nativePath))
    }

    func testANewFileWhoseLettersAreComposedAnotherWayIsRemovedAlone() async throws {
        let decomposed = "École.txt".decomposedStringWithCanonicalMapping
        try write("mine\n", to: decomposed)
        try write("changed\n", to: "École.txt")
        let seen = try await service.load(workspaceURL: root)
        try await service.mutate(.discard, workspaceURL: root, expected: seen)
        XCTAssertEqual(try text(of: "École.txt"), "three\n")
        let left = try FileManager.default.contentsOfDirectory(atPath: root.nativePath).map { Array($0.utf8) }
        XCTAssertTrue(left.contains(Array("École.txt".utf8)))
        XCTAssertFalse(left.contains(Array(decomposed.utf8)))
    }

    func testAFileFarDownRenamedOnlyInCaseIsNeverDeleted() async throws {
        try git("config", "core.longpaths", "true")
        try git("config", "core.ignorecase", "false")
        let folder = (1...4).map { String(repeating: "folder-\($0)-", count: 8) }.joined(separator: "/")
        try write("deep\n", to: folder + "/Readme.md")
        try git("add", "--all")
        try git("commit", "-q", "-m", "Far down")
        try rename(folder + "/Readme.md", to: folder + "/README.md")
        try await assertRefused(folder + "/README.md", trackedAs: folder + "/Readme.md", keeping: "deep\n")
    }

    private func assertRefused(_ path: String, trackedAs name: String, keeping content: String,
                               line: UInt = #line) async throws {
        let seen = try await service.load(workspaceURL: root)
        XCTAssertTrue(seen.files.contains { $0.path == path }, line: line)
        do {
            try await service.mutate(.discard, workspaceURL: root, expected: seen)
            XCTFail("a file Git tracks was discarded", line: line)
        } catch {
            XCTAssertEqual(error as? GitDiffServiceError, .trackedAs(path, name: name), line: line)
        }
        XCTAssertEqual(try text(of: path), content, line: line)
        let after = try await service.load(workspaceURL: root)
        XCTAssertEqual(after, seen, line: line)
    }

    private func rename(_ path: String, to name: String) throws {
        let between = root.appending(path: "between-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: root.appending(path: path), to: between)
        try FileManager.default.moveItem(at: between, to: root.appending(path: name))
    }

    private func write(_ text: String, to path: String) throws {
        let file = root.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func text(of path: String) throws -> String {
        String(decoding: try Data(contentsOf: root.appending(path: path)), as: UTF8.self)
            .replacingOccurrences(of: "\r\n", with: "\n")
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
