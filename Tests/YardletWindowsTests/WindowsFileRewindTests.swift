import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsFileRewindTests: XCTestCase {
    private var place: RewindTestFolder!

    override func tearDown() { place?.remove() }

    private func rewind(_ engine: TurnSnapshotEngine, _ record: TurnSnapshotRecord) async throws -> FileRewindOutcome {
        let preview = try await engine.previewRewind(taskID: place.task, from: record.id)
        return try await engine.apply(preview, selecting: preview.defaultSelection)
    }

    func testFilesWithKoreanNamesAreRewoundAndReapplied() async throws {
        place = try RewindTestFolder(["글.txt": "하나\r\n", "폴더/지움.txt": "둘\n"])
        let engine = place.engine()
        let record = try await place.turn(engine) {
            try place.write("바뀜\r\n", "글.txt")
            try FileManager.default.removeItem(at: place.url("폴더/지움.txt"))
            try place.write("새 글\n", "새 폴더/새 글.txt")
        }
        let outcome = try await rewind(engine, record)
        XCTAssertEqual(place.read("글.txt"), "하나\r\n")
        XCTAssertEqual(place.read("폴더/지움.txt"), "둘\n")
        XCTAssertEqual(try place.names(), ["글.txt", "폴더"])
        let reapply = try await engine.previewReapply(taskID: place.task, recordID: try XCTUnwrap(outcome.reapplyRecordID))
        _ = try await engine.apply(reapply, selecting: reapply.defaultSelection)
        XCTAssertEqual(place.read("글.txt"), "바뀜\r\n")
        XCTAssertNil(place.read("폴더/지움.txt"))
        XCTAssertEqual(place.read("새 폴더/새 글.txt"), "새 글\n")
    }

    func testAFileHeldWhileTheTurnStartsOrEndsIsNeverTakenForDeleted() async throws {
        place = try RewindTestFolder(["a.txt": "a", "b.txt": "b", "c.txt": "c"])
        let engine = place.engine()
        place.hold("a.txt")
        XCTAssertNotEqual(RewindFileSystem(root: place.repo).kind(of: "a.txt"), .missing)
        place.letGo()
        XCTAssertEqual(RewindFileSystem(root: place.repo).kind(of: "gone/a.txt"), .missing)
        let first = try await place.turn(engine, whileStarting: { place.hold("a.txt") }) { try place.write("b2", "b.txt") }
        XCTAssertEqual(first.changes.map(\.path), ["b.txt"])
        _ = try await rewind(engine, first)
        XCTAssertEqual(place.read("a.txt"), "a")
        XCTAssertEqual(place.read("b.txt"), "b")
    }

    func testAChangedFileThatWasHeldIsNamedAsNotKept() async throws {
        place = try RewindTestFolder(["a.txt": "a", "c.txt": "c"])
        let engine = place.engine()
        let record = try await place.turn(engine, whileStarting: { place.hold("a.txt") }) {
            try place.write("a changed", "a.txt")
            try place.write("c changed", "c.txt")
            place.hold("c.txt")
        }
        place.letGo()
        XCTAssertEqual(record.changes, [])
        XCTAssertEqual(record.skipped, [RewindSkippedFile(path: "a.txt", reason: .outOfReach),
                                        RewindSkippedFile(path: "c.txt", reason: .outOfReach)])
    }

    func testAReasonALaterYardletWroteDoesNotLoseTheRecord() throws {
        let kept = Data(#"[{"path":"a.txt","reason":"outOfReach"},{"path":"b.txt","reason":"lentToTheMoon"}]"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode([RewindSkippedFile].self, from: kept),
                       [RewindSkippedFile(path: "a.txt", reason: .outOfReach), RewindSkippedFile(path: "b.txt", reason: .unreadable)])
        let written = try JSONEncoder().encode([RewindSkippedFile(path: "a.txt", reason: .outOfReach)])
        XCTAssertTrue(String(decoding: written, as: UTF8.self).contains(#""outOfReach""#))
    }

    func testANameChangedOnlyInLetterCaseIsOneFile() async throws {
        for (before, after) in [("Readme.md", "readme.md"), ("docs/가.md", "Docs/가.md")] {
            place = try RewindTestFolder([before: "old", "other.txt": "x"])
            let engine = place.engine()
            let record = try await place.turn(engine) {
                try place.git("rm", "-q", "--cached", before)
                try FileManager.default.moveItem(at: place.url(before), to: place.url("moving"))
                if before.contains("/") { try FileManager.default.removeItem(at: place.repo.appending(path: "docs")) }
                try place.write("new", after)
                try FileManager.default.removeItem(at: place.url("moving"))
                try place.git("add", "--all")
            }
            XCTAssertEqual(record.changes.map(\.path), [before])
            _ = try await rewind(engine, record)
            XCTAssertEqual(place.read(before), "old")
            place.remove()
        }
    }

    func testAnEarlierRecordWithBothNamesOfOneFileRemovesNeither() async throws {
        place = try RewindTestFolder(["readme.md": "old"])
        let engine = place.engine()
        let old = try place.store.ingest(place.url("readme.md"))
        try place.write("new", "readme.md")
        let new = try place.store.ingest(place.url("readme.md"))
        let before = RewindFileState.file(digest: old.digest, size: old.size, executable: false)
        let after = RewindFileState.file(digest: new.digest, size: new.size, executable: false)
        let record = TurnSnapshotRecord(
            id: Foundation.UUID(), taskID: place.task, messageID: nil, workspaceRoot: place.repo.nativePath, startedAt: Date(),
            finishedAt: Date(), lastUsedAt: Date(), ineligibility: nil, overlappingTaskIDs: [],
            changes: [TurnFileChange(path: "Readme.md", before: before, after: after),
                      TurnFileChange(path: "readme.md", before: .absent, after: after)], skipped: [])
        try place.store.save(record)
        let outcome = try await rewind(engine, record)
        XCTAssertEqual(outcome.paths, ["Readme.md"])
        XCTAssertEqual(place.read("readme.md"), "old")
        XCTAssertEqual(place.store.turns(of: place.task).flatMap(\.changes), [])
    }

    func testAFileWithALongPathIsRewound() async throws {
        let folder = (0..<6).map { "폴더 \($0) " + String(repeating: "x", count: 45) }.joined(separator: "/")
        place = try RewindTestFolder(["a.txt": "a", folder + "/글.txt": "old"])
        let engine = place.engine()
        XCTAssertGreaterThan(place.url(folder + "/글.txt").nativePath.utf16.count, 300)
        let record = try await place.turn(engine) {
            try place.write("new", folder + "/글.txt")
            try place.write("made", "새 것/" + folder + "/글.txt")
        }
        XCTAssertEqual(Set(record.changes.map(\.path)), [folder + "/글.txt", "새 것/" + folder + "/글.txt"])
        _ = try await rewind(engine, record)
        XCTAssertEqual(place.read(folder + "/글.txt"), "old")
        XCTAssertEqual(try place.names().count, 2)
    }

    func testAFileCopiedWithItsOldTimeIsRecordedAndAMovedOneIsNamed() async throws {
        place = try RewindTestFolder(["a.txt": "a", "m.txt": "m"])
        let engine = place.engine()
        let past = Date(timeIntervalSinceNow: -3_600)
        for path in ["a.txt", "m.txt"] {
            try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: place.url(path).nativePath)
        }
        let record = try await place.turn(engine) {
            place.copyKeepingTime("a.txt", to: "copy.txt")
            try FileManager.default.moveItem(at: place.url("m.txt"), to: place.url("moved.txt"))
        }
        XCTAssertTrue(record.changes.map(\.path).contains("copy.txt"))
        let named = record.changes.map(\.path) + record.skipped.map(\.path)
        XCTAssertEqual(named.sorted(), ["copy.txt", "m.txt", "moved.txt"])
        _ = try await rewind(engine, record)
        XCTAssertNil(place.read("copy.txt"))
        XCTAssertEqual(place.read("m.txt"), "m")
    }

    func testAFileThatIsOnlyOnlineIsNotRead() async throws {
        place = try RewindTestFolder(["a.txt": "a", "online.txt": "far away"])
        let engine = place.engine()
        place.mark("online.txt", FILE_ATTRIBUTE_OFFLINE)
        let first = try await place.turn(engine) { try place.write("a2", "a.txt") }
        XCTAssertEqual(first.changes.map(\.path), ["a.txt"])
        XCTAssertFalse(place.store.hasBlob(RewindFileSystem.digest(of: "far away")))
        let second = try await place.turn(engine) { place.mark("online.txt", FILE_ATTRIBUTE_NORMAL) }
        XCTAssertEqual(second.changes, [])
        XCTAssertEqual(first.skipped + second.skipped, [])
    }
}
