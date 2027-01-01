import Foundation
import XCTest
@testable import NativeHarnessClient

final class TurnSnapshotEngineTests: XCTestCase {
    private var folder: URL!
    private var repo: URL!
    private var engine: TurnSnapshotEngine!
    private let task = UUID()

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "rewind-\(UUID().uuidString)", directoryHint: .isDirectory)
        repo = folder.appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        repo = repo.resolvingSymlinksInPath()
        try git(["init", "-q"], in: repo)
        try git(["config", "maintenance.auto", "false"], in: repo)
        try git(["config", "gc.auto", "0"], in: repo)
        try write("one\n", "a.txt")
        try write("two\n", "src/b.txt")
        try write("ignored.log\n", ".gitignore")
        try git(["add", "-A"], in: repo)
        try git(["commit", "-q", "-m", "start"], in: repo)
        engine = makeEngine()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeEngine(_ limits: FileRewindLimits = .standard) -> TurnSnapshotEngine {
        TurnSnapshotEngine(store: RewindSnapshotStore(directory: folder.appending(path: "store", directoryHint: .isDirectory)),
                           limits: limits)
    }

    func testRewindRestoresModifiedDeletedAndNewFilesWithoutTouchingGit() async throws {
        let gitBefore = try gitState()
        let record = try await turn {
            try write("one changed\n", "a.txt")
            try FileManager.default.removeItem(at: repo.appending(path: "src/b.txt"))
            try write("new\n", "new/dir/c.txt")
            try write("noise\n", "ignored.log")
        }
        XCTAssertTrue(record.isEligible)
        XCTAssertEqual(record.changes.map(\.path), ["a.txt", "new/dir/c.txt", "src/b.txt"])
        XCTAssertEqual(try gitState(), gitBefore)

        let preview = try await engine.previewRewind(taskID: task, from: record.id)
        XCTAssertEqual(preview.files.map(\.action), [.restore, .remove, .recreate])
        XCTAssertTrue(preview.files.allSatisfy(\.isSelectedByDefault))
        XCTAssertTrue(preview.supportsFileSelection)
        let outcome = try await engine.apply(preview, selecting: preview.defaultSelection)

        XCTAssertEqual(try read("a.txt"), "one\n")
        XCTAssertEqual(try read("src/b.txt"), "two\n")
        XCTAssertFalse(exists("new/dir/c.txt"))
        XCTAssertFalse(exists("new"))
        XCTAssertEqual(try read("ignored.log"), "noise\n")
        XCTAssertEqual(outcome.notice, FileRewindNotice(kind: .reverted, paths: ["a.txt", "new/dir/c.txt", "src/b.txt"]))
        XCTAssertEqual(try gitState(), gitBefore)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: repo.appending(path: ".git").path)
            .contains { $0.contains("rewind") || $0.hasSuffix(".lock") })

        let reapply = try await engine.previewReapply(taskID: task, recordID: try XCTUnwrap(outcome.reapplyRecordID))
        try write("edited after rewind\n", "a.txt")
        do {
            _ = try await engine.apply(reapply, selecting: reapply.defaultSelection)
            XCTFail("A file changed after the preview")
        } catch let FileRewindError.changedSincePreview(paths) {
            XCTAssertEqual(paths, ["a.txt"])
        }
        XCTAssertFalse(exists("new/dir/c.txt"))
        try write("one\n", "a.txt")
        let fresh = try await engine.previewReapply(taskID: task, recordID: try XCTUnwrap(outcome.reapplyRecordID))
        let reapplied = try await engine.apply(fresh, selecting: fresh.defaultSelection)
        XCTAssertEqual(reapplied.notice.kind, .reapplied)
        XCTAssertEqual(try read("a.txt"), "one changed\n")
        XCTAssertEqual(try read("new/dir/c.txt"), "new\n")
        XCTAssertFalse(exists("src/b.txt"))
        XCTAssertEqual(try gitState(), gitBefore)
    }

    func testAHarnessRewindKeepsAReapplyRecordAndReturnsTheChangesOnReapply() async throws {
        let record = try await turn {
            try write("one changed\nmore\n", "a.txt")
            try write("new\n", "c.txt")
        }
        XCTAssertEqual(engine.lineCounts(of: record.changes)["a.txt"], RewindLineCounts(additions: 2, deletions: 1))
        XCTAssertEqual(engine.lineCounts(of: record.changes)["c.txt"], RewindLineCounts(additions: 1, deletions: 0))
        let before = try await engine.currentStates(of: ["a.txt", "c.txt"], root: record.workspaceRoot)
        try write("one\n", "a.txt")
        try FileManager.default.removeItem(at: repo.appending(path: "c.txt"))
        let outcome = try await engine.recordHarnessRewind(taskID: task, turnIDs: [record.id], root: record.workspaceRoot,
                                                           before: before)
        XCTAssertEqual(outcome.notice, FileRewindNotice(kind: .reverted, paths: ["a.txt", "c.txt"]))
        let rewound = await engine.rewindPoints(of: task)
        XCTAssertEqual(rewound.last?.changes, [])
        let records = await engine.reapplyRecords(of: task)
        XCTAssertEqual(records.map(\.id), [try XCTUnwrap(outcome.reapplyRecordID)])

        let reapply = try await engine.previewReapply(taskID: task, recordID: try XCTUnwrap(outcome.reapplyRecordID))
        _ = try await engine.apply(reapply, selecting: reapply.defaultSelection)
        XCTAssertEqual(try read("a.txt"), "one changed\nmore\n")
        XCTAssertEqual(try read("c.txt"), "new\n")
        let restored = await engine.rewindPoints(of: task)
        XCTAssertEqual(restored.last?.changes.map(\.path), ["a.txt", "c.txt"])
        let left = await engine.reapplyRecords(of: task)
        XCTAssertEqual(left, [])
    }

    func testAChangeAfterThePreviewStopsTheRewindBeforeAnyWrite() async throws {
        let record = try await turn {
            try write("one changed\n", "a.txt")
            try write("two changed\n", "src/b.txt")
        }
        let preview = try await engine.previewRewind(taskID: task, from: record.id)
        try write("person edit\n", "src/b.txt")
        do {
            _ = try await engine.apply(preview, selecting: preview.defaultSelection)
            XCTFail("The preview is stale")
        } catch let FileRewindError.changedSincePreview(paths) {
            XCTAssertEqual(paths, ["src/b.txt"])
        }
        XCTAssertEqual(try read("a.txt"), "one changed\n")
        XCTAssertEqual(try read("src/b.txt"), "person edit\n")
        do {
            _ = try await engine.apply(preview, selecting: preview.defaultSelection)
            XCTFail("A refused preview cannot be used again")
        } catch {
            XCTAssertEqual(error as? FileRewindError, .unknownPreview)
        }
    }

    func testFilesChangedAfterTheTurnStartUnselected() async throws {
        let record = try await turn {
            try write("one changed\n", "a.txt")
            try write("two changed\n", "src/b.txt")
        }
        try write("person edit\n", "a.txt")
        let preview = try await engine.previewRewind(taskID: task, from: record.id)
        let file = try XCTUnwrap(preview.files.first { $0.path == "a.txt" })
        XCTAssertFalse(file.isSelectedByDefault)
        XCTAssertEqual(file.unselectedReason, .changedAfterward)
        XCTAssertEqual(preview.defaultSelection, ["src/b.txt"])
    }

    func testRewindToAnEarlierTurnCoversTheLaterTurnsAndNoticesEditsBetweenThem() async throws {
        let first = try await turn {
            try write("first\n", "a.txt")
            try write("first\n", "c.txt")
        }
        try write("person between turns\n", "src/b.txt")
        try write("person edit of c\n", "c.txt")
        _ = try await turn { try write("second\n", "a.txt") }
        _ = try await turn {
            try write("third\n", "src/b.txt")
            try write("third\n", "c.txt")
        }
        let preview = try await engine.previewRewind(taskID: task, from: first.id)
        XCTAssertEqual(preview.files.map(\.path), ["a.txt", "c.txt", "src/b.txt"])
        XCTAssertEqual(preview.defaultSelection, ["a.txt", "src/b.txt"])
        XCTAssertEqual(preview.files.first { $0.path == "c.txt" }?.unselectedReason, .changedAfterward)
        _ = try await engine.apply(preview, selecting: ["a.txt", "src/b.txt"])
        XCTAssertEqual(try read("a.txt"), "one\n")
        XCTAssertEqual(try read("src/b.txt"), "person between turns\n")
        XCTAssertEqual(try read("c.txt"), "third\n")
    }

    func testRewindingALaterTurnLeavesTheEarlierOneUnflagged() async throws {
        let first = try await turn { try write("v1\n", "a.txt") }
        let second = try await turn { try write("v2\n", "a.txt") }
        let later = try await engine.previewRewind(taskID: task, from: second.id)
        let outcome = try await engine.apply(later, selecting: later.defaultSelection)
        XCTAssertEqual(try read("a.txt"), "v1\n")
        let earlier = try await engine.previewRewind(taskID: task, from: first.id)
        XCTAssertEqual(earlier.defaultSelection, ["a.txt"])

        let reapply = try await engine.previewReapply(taskID: task, recordID: try XCTUnwrap(outcome.reapplyRecordID))
        _ = try await engine.apply(reapply, selecting: reapply.defaultSelection)
        XCTAssertEqual(try read("a.txt"), "v2\n")
        let again = try await engine.previewRewind(taskID: task, from: first.id)
        XCTAssertEqual(again.defaultSelection, ["a.txt"])
    }

    func testAnExecutableBitChangeIsRewoundAndCheckedBeforeWriting() async throws {
        let path = repo.appending(path: "a.txt").path
        let record = try await turn { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
        XCTAssertEqual(record.changes.map(\.path), ["a.txt"])
        let preview = try await engine.previewRewind(taskID: task, from: record.id)
        XCTAssertEqual(preview.files.first?.fingerprint.executable, true)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        do {
            _ = try await engine.apply(preview, selecting: preview.defaultSelection)
            XCTFail("The mode changed after the preview")
        } catch let FileRewindError.changedSincePreview(paths) {
            XCTAssertEqual(paths, ["a.txt"])
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        let fresh = try await engine.previewRewind(taskID: task, from: record.id)
        _ = try await engine.apply(fresh, selecting: fresh.defaultSelection)
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber).intValue
        XCTAssertEqual(mode & 0o111, 0)
    }

    func testARewindWhoseRecordCannotBeSavedChangesNothing() async throws {
        let record = try await turn { try write("one changed\n", "a.txt") }
        try Data().write(to: folder.appending(path: "store/tasks/\(task.uuidString)/reapply"))
        let preview = try await engine.previewRewind(taskID: task, from: record.id)
        do {
            _ = try await engine.apply(preview, selecting: preview.defaultSelection)
            XCTFail("Nothing could be reapplied")
        } catch {
            XCTAssertEqual(error as? FileRewindError, .recordNotSaved)
        }
        XCTAssertEqual(try read("a.txt"), "one changed\n")
        let points = await engine.rewindPoints(of: task)
        XCTAssertEqual(points.last?.changes.map(\.path), ["a.txt"])
    }

    func testADamagedCopyIsListedAsSkipped() async throws {
        let record = try await turn { try write("one changed\n", "a.txt") }
        let digest = RewindFileSystem.digest(of: "one\n")
        try Data(count: 4).write(to: folder.appending(path: "store/blobs/\(digest.prefix(2))/\(digest)"))
        let preview = try await engine.previewRewind(taskID: task, from: record.id)
        XCTAssertEqual(preview.files, [])
        XCTAssertEqual(preview.skipped, [RewindSkippedFile(path: "a.txt", reason: .unreadable)])
        XCTAssertFalse(engine.store.hasBlob(digest))
    }

    func testANameChangedOnlyInLetterCaseIsNeverRemoved() async throws {
        let isOneName = FileManager.default.fileExists(atPath: repo.appending(path: "A.TXT").path)
        try XCTSkipUnless(isOneName, "This disk tells letter case apart")
        let record = try await turn {
            try git(["mv", "-f", "a.txt", "A.txt"], in: repo)
            try write("one changed\n", "A.txt")
        }
        XCTAssertEqual(record.changes.map(\.path), ["a.txt"])
        let preview = try await engine.previewRewind(taskID: task, from: record.id)
        _ = try await engine.apply(preview, selecting: preview.defaultSelection)
        XCTAssertEqual(try read("a.txt"), "one\n")
    }

    func testAFileDeletedWhileTheCaptureRunsMakesTheTurnIneligible() throws {
        let store = RewindSnapshotStore(directory: folder.appending(path: "scan", directoryHint: .isDirectory))
        let scan = RewindWorkspaceScan(fileSystem: RewindFileSystem(root: repo), store: store, limits: .standard)
        var cache = RewindWorkspaceCache(root: repo.path, savedAt: .distantPast, lastUsedAt: Date(), entries: [:])
        let deadline = ContinuousClock.now + .seconds(10)
        XCTAssertEqual(try scan.capture(["gone-before.txt": true], cache: &cache, notChangedAfter: Date(), deadline: deadline),
                       ["gone-before.txt": .absent])
        let start = Date()
        Thread.sleep(forTimeInterval: 0.02)
        XCTAssertThrowsError(try scan.capture(["untracked.txt": false], cache: &cache, notChangedAfter: start,
                                              deadline: deadline))
        try FileManager.default.removeItem(at: repo.appending(path: "src/b.txt"))
        XCTAssertThrowsError(try scan.capture(["src/b.txt": true], cache: &cache, notChangedAfter: start, deadline: deadline)) {
            XCTAssertEqual($0 as? RewindWorkspaceScan.Failure, .changedDuringCapture)
        }
    }

    func testWindowsAliasesOfGitAndDeviceNamesAreRefused() {
        for path in [".git./index", ".git /index", "GIT~1/index", "src/con", "src/b.txt.", "C:/x", ".GIT/config"] {
            XCTAssertFalse(RewindFileSystem.isSafeRelativePath(path, rules: .windows), path)
        }
        XCTAssertTrue(RewindFileSystem.isSafeRelativePath("src/b.txt", rules: .windows))
        XCTAssertTrue(RewindFileSystem.isSafeRelativePath("notes/git.md", rules: .windows))
        XCTAssertTrue(RewindFileSystem.isSafeRelativePath("a:b.txt", rules: .posix))
    }

    func testACancelledTurnSavesNoRecordAndKeepsEarlierPoints() async throws {
        let first = try await turn { try write("first\n", "a.txt") }
        let cancelled = UUID()
        await engine.begin(turnID: cancelled, taskID: task, workspace: repo, messageID: nil, startedAt: Date())
        await engine.cancel(turnID: cancelled)
        let record = await engine.finish(turnID: cancelled)
        XCTAssertNil(record)
        let points = await engine.rewindPoints(of: task)
        XCTAssertEqual(points.map(\.id), [first.id])
    }

    func testSiblingFoldersOfOneRepositoryCountAsTheSameFolder() async throws {
        try write("x\n", "left/x.txt")
        try write("y\n", "right/y.txt")
        let other = UUID()
        let mine = UUID(), theirs = UUID()
        await engine.begin(turnID: mine, taskID: task, workspace: repo.appending(path: "left"), messageID: nil, startedAt: Date())
        await engine.begin(turnID: theirs, taskID: other, workspace: repo.appending(path: "right"), messageID: nil,
                           startedAt: Date())
        try await waitForCaptures([mine, theirs])
        let finished = await engine.finish(turnID: mine)
        let otherFinished = await engine.finish(turnID: theirs)
        XCTAssertEqual(finished?.overlappingTaskIDs, [other])
        XCTAssertEqual(otherFinished?.overlappingTaskIDs, [task])
    }

    func testEvictionKeepsTheLatestTurnsOfATaskAndPreviewedContent() throws {
        let store = RewindSnapshotStore(directory: folder.appending(path: "evict", directoryHint: .isDirectory))
        let now = Date()
        func record(_ index: Int, usedAt: Date) throws -> TurnSnapshotRecord {
            let file = folder.appending(path: "content-\(index)")
            try Data(repeating: UInt8(index), count: 1000).write(to: file)
            let blob = try store.ingest(file)
            let change = TurnFileChange(path: "a.txt", before: .absent, after: .file(digest: blob.digest, size: blob.size,
                                                                                   executable: false))
            let record = TurnSnapshotRecord(id: UUID(), taskID: task, messageID: nil, workspaceRoot: repo.path,
                                            startedAt: now.addingTimeInterval(Double(index)), finishedAt: now,
                                            lastUsedAt: usedAt, ineligibility: nil, overlappingTaskIDs: [],
                                            changes: [change], skipped: [])
            try store.save(record)
            return record
        }
        let first = try record(1, usedAt: now), second = try record(2, usedAt: now.addingTimeInterval(-60))
        let third = try record(3, usedAt: now)
        var limits = FileRewindLimits.standard
        limits.storageCap = 2500
        store.evict(limits: limits, now: now)
        XCTAssertEqual(store.turns(of: task).map(\.id), [third.id])
        XCTAssertNotEqual(first.id, second.id)

        let pinned = try XCTUnwrap(third.changes.first?.after.digest)
        limits.storageCap = 1
        store.evict(limits: limits, now: now, keeping: [pinned])
        XCTAssertTrue(store.turns(of: task).isEmpty)
        XCTAssertTrue(store.hasBlob(pinned))
        XCTAssertEqual(store.blobSizes().count, 1)
    }

    func testLargeNewFilesAndSymbolicLinksAreListedAsSkipped() async throws {
        let record = try await turn {
            try Data(count: 2 * 1024 * 1024 + 1).write(to: repo.appending(path: "big.bin"))
            try FileManager.default.createSymbolicLink(at: repo.appending(path: "link"), withDestinationURL: folder)
            try write("one changed\n", "a.txt")
        }
        XCTAssertEqual(record.changes.map(\.path), ["a.txt"])
        XCTAssertEqual(Set(record.skipped), [RewindSkippedFile(path: "big.bin", reason: .tooLargeNewFile),
                                             RewindSkippedFile(path: "link", reason: .symbolicLink)])
        let preview = try await engine.previewRewind(taskID: task, from: record.id)
        XCTAssertEqual(Set(preview.skipped.map(\.path)), ["big.bin", "link"])
        _ = try await engine.apply(preview, selecting: preview.defaultSelection)
        XCTAssertTrue(exists("big.bin"))
        XCTAssertTrue(exists("link"))
    }

    func testAParentFolderSwappedForALinkIsRefusedAndTheOutsideIsLeftAlone() async throws {
        let record = try await turn { try write("two changed\n", "src/b.txt") }
        let preview = try await engine.previewRewind(taskID: task, from: record.id)
        let outside = folder.appending(path: "outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try "outside\n".write(to: outside.appending(path: "b.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.moveItem(at: repo.appending(path: "src"), to: folder.appending(path: "moved-src"))
        try FileManager.default.createSymbolicLink(at: repo.appending(path: "src"), withDestinationURL: outside)
        XCTAssertEqual(RewindFileSystem(root: repo).containmentProblem(of: "src/b.txt"), .symbolicLink)
        XCTAssertEqual(RewindFileSystem(root: repo).containmentProblem(of: "../outside/b.txt"), .outsideWorkspace)
        XCTAssertEqual(RewindFileSystem(root: repo).containmentProblem(of: ".git/index"), .outsideWorkspace)
        do {
            _ = try await engine.apply(preview, selecting: preview.defaultSelection)
            XCTFail("A link in the path must stop the rewind")
        } catch let FileRewindError.changedSincePreview(paths) {
            XCTAssertEqual(paths, ["src/b.txt"])
        }
        XCTAssertEqual(try String(contentsOf: outside.appending(path: "b.txt"), encoding: .utf8), "outside\n")
    }

    func testAFolderOutsideGitHasNoRewindPoint() async throws {
        let plain = folder.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let turnID = UUID()
        await engine.begin(turnID: turnID, taskID: task, workspace: plain, messageID: nil, startedAt: Date())
        let record = await engine.finish(turnID: turnID)
        XCTAssertEqual(record?.ineligibility, .notGitRepository)
        let points = await engine.rewindPoints(of: task)
        XCTAssertTrue(points.isEmpty)
    }

    func testACaptureThatLosesTheRaceMarksTheTurnIneligible() async throws {
        let start = Date()
        try await Task.sleep(for: .milliseconds(20))
        try write("edited before the capture read it\n", "a.txt")
        let late = UUID()
        await engine.begin(turnID: late, taskID: task, workspace: repo, messageID: nil, startedAt: start)
        let lateRecord = await engine.finish(turnID: late)
        XCTAssertEqual(lateRecord?.ineligibility, .changedDuringCapture)

        let early = UUID()
        await engine.begin(turnID: early, taskID: task, workspace: repo, messageID: nil, startedAt: Date())
        await engine.noteFileActivity(turnID: early)
        let earlyRecord = await engine.finish(turnID: early)
        XCTAssertEqual(earlyRecord?.ineligibility, .unfinished)

        let points = await engine.rewindPoints(of: task)
        XCTAssertTrue(points.isEmpty)
    }

    func testAnotherTaskInTheSameFolderLeavesItsFilesUnselected() async throws {
        let other = UUID()
        let mine = UUID(), theirs = UUID()
        await engine.begin(turnID: mine, taskID: task, workspace: repo, messageID: nil, startedAt: Date())
        await engine.begin(turnID: theirs, taskID: other, workspace: repo.appending(path: "src"), messageID: nil,
                           startedAt: Date())
        try await waitForCaptures([mine, theirs])
        try write("one changed\n", "a.txt")
        let finished = await engine.finish(turnID: mine)
        let otherFinished = await engine.finish(turnID: theirs)
        let record = try XCTUnwrap(finished)
        let otherRecord = try XCTUnwrap(otherFinished)
        XCTAssertEqual(record.overlappingTaskIDs, [other])
        XCTAssertEqual(otherRecord.overlappingTaskIDs, [task])
        let preview = try await engine.previewRewind(taskID: task, from: record.id)
        XCTAssertEqual(preview.files.first?.unselectedReason, .anotherTaskRanAlongside)
        XCTAssertTrue(preview.defaultSelection.isEmpty)
    }

    func testOldAndOversizedSnapshotsAreEvictedAndTaskDeletionRemovesItsFiles() async throws {
        _ = try await turn { try write(String(repeating: "x", count: 4096), "a.txt") }
        let store = engine.store
        XCTAssertFalse(store.blobSizes().isEmpty)
        var limits = FileRewindLimits.standard
        limits.storageCap = 1
        store.evict(limits: limits)
        XCTAssertTrue(store.turns(of: task).isEmpty)
        XCTAssertTrue(store.blobSizes().isEmpty)

        _ = try await turn { try write("again\n", "a.txt") }
        XCTAssertFalse(store.turns(of: task).isEmpty)
        limits = .standard
        store.evict(limits: limits, now: Date().addingTimeInterval(limits.retention + 60))
        XCTAssertTrue(store.turns(of: task).isEmpty)
        XCTAssertTrue(store.blobSizes().isEmpty)

        _ = try await turn { try write("third\n", "a.txt") }
        await engine.deleteTask(task)
        XCTAssertTrue(store.turns(of: task).isEmpty)
        XCTAssertFalse(store.taskIDs().contains(task))
        XCTAssertTrue(store.blobSizes().isEmpty)
        let workspaces = store.directory.appending(path: "workspaces").path
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: workspaces)) ?? [], [])
    }

    private func turn(_ change: () throws -> Void) async throws -> TurnSnapshotRecord {
        let turnID = UUID()
        await engine.begin(turnID: turnID, taskID: task, workspace: repo, messageID: nil, startedAt: Date())
        try await waitForCaptures([turnID])
        try change()
        let record = await engine.finish(turnID: turnID)
        return try XCTUnwrap(record)
    }

    private func waitForCaptures(_ turnIDs: [UUID]) async throws {
        let engine = engine!
        for turnID in turnIDs {
            try await waitUntil(timeout: .seconds(20)) { await engine.isCaptureReady(turnID: turnID) }
        }
    }

    private func write(_ text: String, _ path: String) throws {
        let url = repo.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ path: String) throws -> String {
        try String(contentsOf: repo.appending(path: path), encoding: .utf8)
    }

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: repo.appending(path: path).path)
    }

    private func gitState() throws -> [String: String] {
        var state: [String: String] = [:]
        let gitFolder = repo.appending(path: ".git", directoryHint: .isDirectory)
        for path in try FileManager.default.subpathsOfDirectory(atPath: gitFolder.path) {
            let file = gitFolder.appending(path: path)
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { continue }
            let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            state[path] = try RewindFileSystem.digest(of: file) + "@\(modified)"
        }
        XCTAssertNotNil(state["index"])
        XCTAssertNotNil(state["HEAD"])
        return state
    }

    private func git(_ arguments: [String], in directory: URL) throws {
        let process = Process()
        process.executableURL = GitExecutableLocator.preferredURL()
        process.arguments = ["-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + arguments
        process.currentDirectoryURL = directory
        process.environment = ProcessInfo.processInfo.environment.merging([
            "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "Fixture", "GIT_AUTHOR_EMAIL": "fixture@example.test",
            "GIT_COMMITTER_NAME": "Fixture", "GIT_COMMITTER_EMAIL": "fixture@example.test"
        ]) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " "))")
    }
}
