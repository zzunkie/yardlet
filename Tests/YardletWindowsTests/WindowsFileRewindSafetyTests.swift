import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsFileRewindSafetyTests: XCTestCase {
    private var place: RewindTestFolder!

    override func setUpWithError() throws { place = try RewindTestFolder(["a.txt": "a0", "b.txt": "b0", "c.txt": "c0"]) }

    override func tearDown() { place?.remove() }

    private func changedTurn(_ engine: TurnSnapshotEngine) async throws -> TurnSnapshotRecord {
        try await Self.changedTurn(engine, in: place)
    }

    private static func changedTurn(_ engine: TurnSnapshotEngine, in place: RewindTestFolder) async throws -> TurnSnapshotRecord {
        try await place.turn(engine) { for name in ["a", "b", "c"] { try place.write(name + "1", name + ".txt") } }
    }

    private func contents() -> [String?] { ["a.txt", "b.txt", "c.txt"].map(place.read) }

    private func refusal(_ engine: TurnSnapshotEngine, _ preview: TurnRewindPreview) async -> FileRewindError? {
        do {
            _ = try await engine.apply(preview, selecting: preview.defaultSelection)
            return nil
        } catch { return error as? FileRewindError }
    }

    func testAHeldFileStopsTheRewindBeforeTheFirstWriteAndIsNamed() async throws {
        let engine = place.engine { _ in XCTFail("nothing may be written") }
        let record = try await changedTurn(engine)
        let preview = try await engine.previewRewind(taskID: place.task, from: record.id)
        place.hold("b.txt", sharing: FILE_SHARE_READ)
        let error = await refusal(engine, preview)
        XCTAssertEqual(error, .writeFailed("b.txt"))
        XCTAssertEqual(error?.localizedDescription, L10n.format(
            "“%@” couldn't be changed, so nothing was changed. Close the program that uses it, then try again.", "b.txt"))
        place.letGo()
        XCTAssertEqual(contents(), ["a1", "b1", "c1"])
        XCTAssertEqual(place.store.reapplyRecords(of: place.task), [])
        XCTAssertEqual(place.store.turns(of: place.task).flatMap(\.changes).count, 3)
    }

    func testAFileHeldInTheMiddleLeavesAllAsTheyWere() async throws {
        let place = place!
        let engine = place.engine { if $0 == "b.txt" { place.hold("b.txt", sharing: FILE_SHARE_READ) } }
        let record = try await changedTurn(engine)
        let preview = try await engine.previewRewind(taskID: place.task, from: record.id)
        let error = await refusal(engine, preview)
        XCTAssertEqual(error, .writeFailed("b.txt"))
        place.letGo()
        XCTAssertEqual(contents(), ["a1", "b1", "c1"])
        XCTAssertEqual(try place.names(), ["a.txt", "b.txt", "c.txt"])
        XCTAssertEqual(place.store.reapplyRecords(of: place.task), [])
    }

    func testFilesAreNotPutBackAgainWithoutTheirRecord() async throws {
        let engine = place.engine()
        let record = try await changedTurn(engine)
        let rewind = try await engine.previewRewind(taskID: place.task, from: record.id)
        let outcome = try await engine.apply(rewind, selecting: rewind.defaultSelection)
        let kept = try XCTUnwrap(outcome.reapplyRecordID)
        let preview = try await engine.previewReapply(taskID: place.task, recordID: kept)
        place.store.removeReapplyRecord(kept, of: place.task)
        let error = await refusal(engine, preview)
        XCTAssertEqual(error, .unavailable)
        XCTAssertEqual(contents(), ["a0", "b0", "c0"])
    }

    func testAFileThatCannotBePutBackIsNamedAndCanBeReapplied() async throws {
        let place = place!
        let engine = place.engine { path in
            if path == "c.txt" { for held in ["a.txt", "c.txt"] { place.hold(held, sharing: FILE_SHARE_READ) } }
        }
        let record = try await changedTurn(engine)
        let preview = try await engine.previewRewind(taskID: place.task, from: record.id)
        let error = await refusal(engine, preview)
        XCTAssertEqual(error, .writeFailed("c.txt", stillChanged: ["a.txt"]))
        XCTAssertEqual(error?.localizedDescription.contains("a.txt"), true)
        place.letGo()
        XCTAssertEqual(contents(), ["a0", "b1", "c1"])
        XCTAssertEqual(place.store.turns(of: place.task).flatMap(\.changes).map(\.path), ["b.txt", "c.txt"])
        let kept = try XCTUnwrap(place.store.reapplyRecords(of: place.task).first)
        let reapply = try await engine.previewReapply(taskID: place.task, recordID: kept.id)
        XCTAssertEqual(reapply.defaultSelection, ["a.txt"])
        _ = try await engine.apply(reapply, selecting: ["a.txt"])
        XCTAssertEqual(contents(), ["a1", "b1", "c1"])
        XCTAssertEqual(place.store.turns(of: place.task).flatMap(\.changes).count, 3)
    }

    @MainActor
    func testACenterThatFailsInTheMiddleLeavesANoticeForWhatStayed() async throws {
        let place = place!
        let engine = place.engine { path in
            if path == "c.txt" { for held in ["a.txt", "c.txt"] { place.hold(held, sharing: FILE_SHARE_READ) } }
        }
        let center = FileRewindCenter(engine: engine)
        let record = try await Self.changedTurn(engine, in: place)
        let reviewing = FileRewindReviewing(.rewind, actions: TaskFileRewindActions(
            taskID: place.task, center: center, isIdle: true,
            review: { FileRewindReview(try await center.previewRewind(taskID: place.task, from: record.id)) },
            reviewReapply: { FileRewindReview(try await center.previewReapply(taskID: place.task, recordID: $0)) },
            apply: { review, selection in
                guard case let .snapshot(preview) = review.source else { throw FileRewindError.unavailable }
                return try await center.apply(preview, selecting: selection)
            })) { true }
        await reviewing.load()
        let isDone = await reviewing.apply()
        XCTAssertFalse(isDone)
        XCTAssertEqual(reviewing.problem, FileRewindError.writeFailed("c.txt", stillChanged: ["a.txt"]).localizedDescription)
        XCTAssertTrue(reviewing.isStale)
        let card = FileRewindCardReading(center.state(of: place.task), isIdle: true)
        XCTAssertEqual(card.files.map(\.path), ["b.txt", "c.txt"])
        XCTAssertEqual(card.notices.map(\.notice), [FileRewindNotice(kind: .reverted, paths: ["a.txt"])])
        XCTAssertNotNil(card.notices.first?.reapplyRecordID)
        XCTAssertEqual(center.nextTurnContext(for: place.task)?.count, 1)
        place.letGo()
        await reviewing.load()
        XCTAssertEqual(reviewing.selection, ["b.txt", "c.txt"])
    }

    @MainActor
    func testKeptCopiesThatAreTooOldGoAfterAStart() async throws {
        let place = place!
        _ = try await Self.changedTurn(place.engine(), in: place)
        var limits = FileRewindLimits.standard
        await FileRewindCenter(engine: TurnSnapshotEngine(store: place.store, limits: limits)).cleanUp(after: .zero).value
        XCTAssertEqual(place.store.turns(of: place.task).count, 1)
        XCTAssertFalse(place.store.blobSizes().isEmpty)
        limits.retention = -60
        await FileRewindCenter(engine: TurnSnapshotEngine(store: place.store, limits: limits)).cleanUp(after: .zero).value
        XCTAssertEqual(place.store.turns(of: place.task), [])
        XCTAssertTrue(place.store.blobSizes().isEmpty)
    }

    func testAFileThatGoesWhileItIsWrittenComesBack() async throws {
        let folder = place.repo, spoiled = place.blob(RewindFileSystem.digest(of: "b0"))
        let engine = place.engine { path in
            guard path == "b.txt" else { return }
            try? FileManager.default.removeItem(at: folder.appending(path: path))
            try? Data("x".utf8).write(to: spoiled)
        }
        let record = try await changedTurn(engine)
        let preview = try await engine.previewRewind(taskID: place.task, from: record.id)
        let error = await refusal(engine, preview)
        XCTAssertEqual(error, .writeFailed("b.txt"))
        XCTAssertEqual(contents(), ["a1", "b1", "c1"])
        XCTAssertEqual(place.store.reapplyRecords(of: place.task), [])
    }

    func testADamagedCopyIsNeverWritten() async throws {
        let engine = place.engine()
        let record = try await changedTurn(engine)
        let preview = try await engine.previewRewind(taskID: place.task, from: record.id)
        let digest = RewindFileSystem.digest(of: "a0")
        try Data(count: 2).write(to: place.blob(digest))
        let error = await refusal(engine, preview)
        XCTAssertEqual(error, .unavailable)
        XCTAssertEqual(contents(), ["a1", "b1", "c1"])
        XCTAssertFalse(place.store.hasBlob(digest))
        let again = try await engine.previewRewind(taskID: place.task, from: record.id)
        XCTAssertEqual(again.skipped, [RewindSkippedFile(path: "a.txt", reason: .unreadable)])
        _ = try await engine.apply(again, selecting: again.defaultSelection)
        XCTAssertEqual(contents(), ["a1", "b0", "c0"])
    }

    func testARewindWhoseRecordCannotBeSavedChangesNothing() async throws {
        let engine = place.engine { _ in XCTFail("nothing may be written") }
        let record = try await changedTurn(engine)
        try Data().write(to: place.store.directory.appending(path: "tasks/\(place.task.uuidString)/reapply"))
        let preview = try await engine.previewRewind(taskID: place.task, from: record.id)
        let error = await refusal(engine, preview)
        XCTAssertEqual(error, .recordNotSaved)
        XCTAssertEqual(contents(), ["a1", "b1", "c1"])
        XCTAssertEqual(place.store.turns(of: place.task).flatMap(\.changes).count, 3)
    }

    func testMarksAndStreamsStayAndAProtectedFileIsRewound() async throws {
        let engine = place.engine()
        let note = URL(filePath: place.url("c.txt").nativePath + ":note", directoryHint: .notDirectory)
        let record = try await place.turn(engine) {
            for name in ["a", "b", "c"] { try place.write(name + "1", name + ".txt") }
            try Data("kept".utf8).write(to: note)
            place.mark("a.txt", FILE_ATTRIBUTE_HIDDEN)
            place.mark("b.txt", FILE_ATTRIBUTE_READONLY)
        }
        let preview = try await engine.previewRewind(taskID: place.task, from: record.id)
        _ = try await engine.apply(preview, selecting: preview.defaultSelection)
        XCTAssertEqual(contents(), ["a0", "b0", "c0"])
        XCTAssertEqual(place.marks("a.txt") & DWORD(FILE_ATTRIBUTE_HIDDEN), DWORD(FILE_ATTRIBUTE_HIDDEN))
        XCTAssertEqual(place.marks("b.txt") & DWORD(FILE_ATTRIBUTE_READONLY), DWORD(FILE_ATTRIBUTE_READONLY))
        XCTAssertEqual(try Data(contentsOf: note), Data("kept".utf8))
        XCTAssertEqual(try place.names(), ["a.txt", "b.txt", "c.txt"])
        place.mark("b.txt", FILE_ATTRIBUTE_NORMAL)
    }

    func testARecordThatIsOnlyHeldIsKeptWithItsCopies() async throws {
        let engine = place.engine()
        let record = try await changedTurn(engine)
        let saved = place.store.directory.appending(path: "tasks/\(place.task.uuidString)/turns/\(record.id.uuidString).json")
        place.hold(saved)
        place.store.evict(limits: .standard)
        place.letGo()
        XCTAssertEqual(place.store.turns(of: place.task).map(\.id), [record.id])
        XCTAssertTrue(place.store.hasBlob(RewindFileSystem.digest(of: "a0")))
        try Data("{".utf8).write(to: saved)
        place.store.evict(limits: .standard)
        XCTAssertEqual(place.store.turns(of: place.task), [])
    }

    func testAnUnfinishedCopyIsReplacedWhenItsContentsAreSeenAgain() throws {
        let kept = try place.store.ingest(place.url("a.txt"))
        try Data("a".utf8).write(to: place.blob(kept.digest))
        XCTAssertEqual(try place.store.ingest(place.url("a.txt")).digest, kept.digest)
        XCTAssertTrue(place.store.hasWholeBlob(kept.digest))
    }
}
