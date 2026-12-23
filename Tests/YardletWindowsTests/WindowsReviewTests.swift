import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsReviewTests: XCTestCase {
    private var root = FileManager.default.temporaryDirectory
    private let service = GitDiffService()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-검토-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try git("init", "-q", "-b", "main")
        try write("하나\n둘\n셋\n", to: "글 하나.txt")
        try write("one\n", to: "Sources/one.txt")
        try git("add", "--all")
        try git("commit", "-q", "-m", "첫 커밋")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func testStagingAndUnstagingWhatWasReviewed() async throws {
        try write("하나\n2\n셋\n", to: "글 하나.txt")
        try write("새 글\n", to: "새 파일.txt")
        let unstaged = try await read(.unstaged)
        XCTAssertEqual(unstaged.snapshot.files.map(\.path), ["글 하나.txt", "새 파일.txt"])
        XCTAssertEqual(unstaged.snapshot.countsTitle, L10n.format("%d files · +%d −%d", 2, 2, 1))
        XCTAssertEqual(unstaged.root?.nativePath, root.resolvingSymlinksInPath().nativePath)

        try await service.mutate(.stage, workspaceURL: root, expected: unstaged.snapshot)
        let staged = try await read(.staged)
        XCTAssertEqual(staged.snapshot.files.map(\.path).sorted(), ["글 하나.txt", "새 파일.txt"])
        let rest = try await read(.unstaged)
        XCTAssertTrue(rest.snapshot.isEmpty)

        try await service.mutate(.unstage, workspaceURL: root, expected: staged.snapshot)
        let again = try await read(.unstaged)
        XCTAssertEqual(again.snapshot, unstaged.snapshot)
    }

    func testDiscardingPutsFilesBackAndRemovesNewOnes() async throws {
        try write("하나\n", to: "글 하나.txt")
        try write("new\n", to: "Sources/new.txt")
        let seen = try await read(.unstaged)
        try write("later\n", to: "Sources/later.txt")
        do {
            try await service.mutate(.discard, workspaceURL: root, expected: seen.snapshot)
            XCTFail("changes nobody reviewed were discarded")
        } catch {
            XCTAssertEqual(error as? GitDiffServiceError, .changedSinceReview)
        }
        let fresh = try await read(.unstaged)
        try await service.mutate(.discard, workspaceURL: root, expected: fresh.snapshot)
        XCTAssertEqual(try text(of: "글 하나.txt"), "하나\n둘\n셋\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "Sources/new.txt").nativePath))
        let rest = try await read(.unstaged)
        XCTAssertTrue(rest.snapshot.isEmpty)
    }

    func testManyLongPathsAreChangedInOneGo() async throws {
        let service = GitDiffService(argumentLimit: 60)
        try write("하나\n2\n셋\n", to: "글 하나.txt")
        let paths = (1...8).map { "Sources/[\($0)] 긴 이름의 새 파일.txt" }
        for path in paths { try write("new\n", to: path) }
        let unstaged = try await read(.unstaged)
        XCTAssertEqual(unstaged.snapshot.files.count, 9)
        try await service.mutate(.stage, workspaceURL: root, expected: unstaged.snapshot)
        let staged = try await read(.staged)
        XCTAssertEqual(Set(staged.snapshot.files.map(\.path)), Set(paths + ["글 하나.txt"]))
        try await service.mutate(.unstage, workspaceURL: root, expected: staged.snapshot)
        let again = try await read(.unstaged)
        XCTAssertEqual(again.snapshot, unstaged.snapshot)

        try await service.mutate(.discard, workspaceURL: root, expected: again.snapshot)
        XCTAssertEqual(try text(of: "글 하나.txt"), "하나\n둘\n셋\n")
        let rest = try await read(.unstaged)
        XCTAssertTrue(rest.snapshot.isEmpty)
    }

    @MainActor
    func testTheCommitsAreListedEvenWhenTheChosenOneCannotBeRead() async throws {
        let commit = GitCommitSummary(id: "0123", shortID: "01", subject: "첫 커밋", date: Date(timeIntervalSince1970: 0))
        let seen = Seen()
        do {
            _ = try await DiffReviewReading.read(DiffReviewPreferences(scope: .commit), in: root,
                                                 using: UnreadableCommits(commits: [commit])) { seen.commits = $0 }
            XCTFail("a commit that can't be read was shown")
        } catch {
            XCTAssertEqual(error as? GitDiffServiceError, .timedOut)
        }
        XCTAssertEqual(seen.commits, [commit])
    }

    @MainActor
    private final class Seen {
        var commits: [GitCommitSummary] = []
    }

    private struct UnreadableCommits: GitDiffReading {
        let commits: [GitCommitSummary]
        let isRemote = false
        let mutationUnavailableReason: String? = nil

        func repositories(containing roots: [URL]) async throws -> [URL] { roots }
        func load(workspaceURL: URL, target: GitDiffTarget) async throws -> DiffSnapshot { throw GitDiffServiceError.timedOut }
        func recentCommits(workspaceURL: URL, limit: Int) async throws -> [GitCommitSummary] { commits }
        func baseBranch(workspaceURL: URL) async throws -> GitBaseBranch { .missing }
        func repositoryRoot(workspaceURL: URL) async throws -> URL { workspaceURL }
        func fileText(workspaceURL: URL, revision: String, path: String) async throws -> String? { nil }
        func workingText(_ url: URL) async throws -> String? { nil }
        func mutate(_ action: GitMutation, workspaceURL: URL, expected: DiffSnapshot) async throws {}
    }

    func testCommitsAndTheBranch() async throws {
        let onBase = try await read(.branch)
        XCTAssertEqual(onBase.emptyTitle, L10n.string("On the base branch"))
        try git("switch", "-q", "-c", "work")
        try write("one\ntwo\n", to: "Sources/one.txt")
        try git("commit", "-q", "-a", "-m", "Add two")
        let branch = try await read(.branch)
        XCTAssertEqual(branch.snapshot.files.map(\.path), ["Sources/one.txt"])

        let latest = try await read(.commit)
        XCTAssertEqual(latest.commits?.map(\.subject), ["Add two", "첫 커밋"])
        XCTAssertEqual(latest.snapshot.files.map(\.path), ["Sources/one.txt"])
        XCTAssertNil(latest.commit)
        let first = try await read(.commit, commit: latest.commits?.last?.id)
        XCTAssertEqual(first.snapshot.files.map(\.status), [L10n.string("Added"), L10n.string("Added")])
        XCTAssertEqual(first.commit, latest.commits?.last?.id)
        let gone = try await read(.commit, commit: "0123")
        XCTAssertNil(gone.commit)
        XCTAssertEqual(gone.snapshot, latest.snapshot)
    }

    func testTheLastTurn() async {
        let none = await DiffReviewReading.lastTurn(nil)
        XCTAssertEqual(none.emptyTitle, L10n.string("No turns yet"))
        let text = "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-a\n+b\n"
        let read = await DiffReviewReading.lastTurn(CodexLastTurnDiff(turnID: "1", text: text, isRunning: false))
        XCTAssertNil(read.emptyTitle)
        XCTAssertEqual(read.snapshot.files.map(\.path), ["a.txt"])
        XCTAssertFalse(read.snapshot.isTruncated)
    }

    private func read(_ scope: GitDiffScope, commit: String? = nil) async throws -> DiffReviewReading {
        var review = DiffReviewPreferences(scope: scope)
        review.commit = commit
        return try await DiffReviewReading.read(review, in: root, using: service)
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
