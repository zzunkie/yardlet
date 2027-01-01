import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsFileRewindReviewTests: XCTestCase {
    private let task = UUID()
    private let center = FileRewindCenter(storageRoot: FileManager.default.temporaryDirectory
        .appending(path: "yardlet-review-\(UUID().uuidString)", directoryHint: .isDirectory))
    private var isIdle = true
    private var reviews = 0
    private var written: [Set<String>] = []

    private func change(_ path: String) -> TurnFileChange { TurnFileChange(path: path, before: .absent, after: .absent) }

    private func state(_ paths: [String], notices: [FileRewindTimelineEntry] = []) -> FileRewindTaskState {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let turn = TurnSnapshotRecord(
            id: UUID(), taskID: task, messageID: nil, workspaceRoot: "C:\\work\\shop", startedAt: now, finishedAt: now,
            lastUsedAt: now, ineligibility: nil, overlappingTaskIDs: [], changes: paths.map(change), skipped: [])
        return FileRewindTaskState(turn: turn, lineCounts: ["src/a.txt": RewindLineCounts(additions: 2, deletions: 1)], entries: notices)
    }

    private func notice(_ kind: FileRewindNotice.Kind, record: UUID? = nil) -> FileRewindTimelineEntry {
        FileRewindTimelineEntry(id: UUID(), date: Date(timeIntervalSince1970: 1_800_000_000),
                                notice: FileRewindNotice(kind: kind, paths: ["src/a.txt"]), reapplyRecordID: record)
    }

    private func review(_ files: [(String, RewindUnselectedReason?)]) -> FileRewindReview {
        FileRewindReview(TurnRewindPreview(
            id: UUID(), taskID: task, kind: .rewind(turnIDs: []), workspaceRoot: URL(filePath: "C:/work/shop"),
            files: files.map {
                TurnRewindFile(path: $0.0, action: .restore, target: .absent, fingerprint: .missing,
                               isSelectedByDefault: $0.1 == nil, unselectedReason: $0.1)
            }, skipped: [], route: .snapshot))
    }

    private func makeReviewing(_ files: [(String, RewindUnselectedReason?)] = [("a.txt", nil), ("b.txt", nil)],
                               refusing refusal: (any Error)? = nil, readingFails: FileRewindError? = nil) -> FileRewindReviewing {
        let actions = TaskFileRewindActions(
            taskID: task, center: center, isIdle: true,
            review: {
                self.reviews += 1
                if let readingFails { throw readingFails }
                return self.review(files)
            },
            reviewReapply: { _ in self.review(files) },
            apply: { _, selection in
                self.written.append(selection)
                if let refusal { throw refusal }
                let paths = selection.sorted()
                return FileRewindOutcome(reapplyRecordID: nil, paths: paths, notice: FileRewindNotice(kind: .reverted, paths: paths))
            })
        return FileRewindReviewing(.rewind, actions: actions) { self.isIdle }
    }

    func testTheCardNamesFourFilesAndCountsTheRest() {
        let card = FileRewindCardReading(state(["src/a.txt", "b.txt", "c.txt", "d.txt", "e.txt", "f.txt"]), isIdle: true)
        XCTAssertEqual(card.files.map(\.name), ["a.txt", "b.txt", "c.txt", "d.txt"])
        XCTAssertEqual(card.files.map(\.counts), [RewindLineCounts(additions: 2, deletions: 1), nil, nil, nil])
        XCTAssertEqual(card.title, L10n.format("Changed %lld files", Int64(6)))
        XCTAssertEqual(card.more, L10n.format("%lld more files", Int64(2)))
        let one = FileRewindCardReading(state(["b.txt"]), isIdle: true)
        XCTAssertEqual(one.title, L10n.string("Changed 1 file"))
        XCTAssertNil(one.more)
    }

    func testTheCardIsGoneWhileTheTaskWorksOrSomethingElseStandsThere() {
        let full = state(["a.txt"], notices: [notice(.reverted, record: UUID())])
        XCTAssertFalse(FileRewindCardReading(full, isIdle: true).isEmpty)
        XCTAssertTrue(FileRewindCardReading(full, isIdle: false).isEmpty)
        XCTAssertTrue(FileRewindCardReading(full, isIdle: true, isCovered: true).isEmpty)
        XCTAssertTrue(FileRewindCardReading(.empty, isIdle: true).isEmpty)
    }

    func testTheNoticesStayWhenEveryFileWasRewound() {
        let record = UUID()
        let card = FileRewindCardReading(state([], notices: [notice(.reverted, record: record), notice(.reapplied)]), isIdle: true)
        XCTAssertFalse(card.offersRewind)
        XCTAssertFalse(card.isEmpty)
        XCTAssertEqual(card.notices.map(\.reapplyRecordID), [record, nil])
        XCTAssertEqual(Set(card.notices.map { FileRewindCardReading.sign(of: $0.notice) }).count, 2)
    }

    func testTheFilesGiveWayWhereThereIsNoRoom() {
        let card = FileRewindCardReading(state(["a.txt", "b.txt", "c.txt", "d.txt", "e.txt"]), isIdle: true)
        XCTAssertTrue(card.showsFiles(in: 900))
        XCTAssertFalse(card.showsFiles(in: 400))
        XCTAssertFalse(card.showsFiles(in: 900, textRatio: 2))
    }

    func testOnlyFilesNobodyElseChangedAreChosenBeforehand() async {
        let reviewing = makeReviewing([("a.txt", nil), ("b.txt", .changedAfterward), ("c.txt", .anotherTaskRanAlongside)])
        XCTAssertFalse(reviewing.canApply)
        await reviewing.load()
        XCTAssertEqual(reviewing.selection, ["a.txt"])
        reviewing.choose("b.txt", true)
        reviewing.choose("a.txt", false)
        XCTAssertEqual(reviewing.selection, ["b.txt"])
        XCTAssertEqual(written, [])
        let isDone = await reviewing.apply()
        XCTAssertTrue(isDone)
        XCTAssertEqual(written, [["b.txt"]])
    }

    func testNothingIsWrittenWithoutAChoiceOrWhileTheTaskWorks() async {
        let reviewing = makeReviewing()
        var isDone = await reviewing.apply()
        XCTAssertFalse(isDone)
        await reviewing.load()
        isIdle = false
        isDone = await reviewing.apply()
        XCTAssertFalse(isDone)
        isIdle = true
        for path in ["a.txt", "b.txt"] { reviewing.choose(path, false) }
        isDone = await reviewing.apply()
        XCTAssertFalse(isDone)
        XCTAssertEqual(written, [])
    }

    func testASecondPressWhileItWritesDoesNothing() async {
        let reviewing = makeReviewing()
        await reviewing.load()
        var seen: [Bool] = []
        let isDone = await reviewing.apply {
            seen = [reviewing.canApply, reviewing.work == .writing]
            reviewing.choose("a.txt", false)
        }
        XCTAssertTrue(isDone)
        XCTAssertEqual(seen, [false, true])
        XCTAssertEqual(written, [["a.txt", "b.txt"]])
    }

    func testEveryRefusalStandsInTheDialogAndAsksForANewReview() async {
        let refusals: [FileRewindError] = [.writeFailed("a.txt"), .writeFailed("b.txt", stillChanged: ["a.txt"]), .recordNotSaved,
                                           .unavailable, .unknownPreview]
        for refusal in refusals {
            let reviewing = makeReviewing(refusing: refusal)
            await reviewing.load()
            let isDone = await reviewing.apply()
            XCTAssertFalse(isDone)
            XCTAssertEqual(reviewing.problem, refusal.localizedDescription)
            XCTAssertEqual(reviewing.spoken, refusal.localizedDescription)
            XCTAssertTrue(reviewing.isStale)
            XCTAssertFalse(reviewing.canApply)
            let count = reviews
            await reviewing.load()
            XCTAssertEqual(reviews, count + 1)
            XCTAssertNil(reviewing.problem)
            XCTAssertTrue(reviewing.canApply)
        }
    }

    func testFilesThatChangedSinceTheListAreNamed() async {
        let reviewing = makeReviewing(refusing: FileRewindError.changedSincePreview(["b.txt"]))
        await reviewing.load()
        let isDone = await reviewing.apply()
        XCTAssertFalse(isDone)
        XCTAssertEqual(reviewing.conflict, ["b.txt"])
        XCTAssertNil(reviewing.problem)
        XCTAssertEqual(reviewing.spoken, FileRewindReviewing.conflictTitle + "\nb.txt")
        XCTAssertFalse(reviewing.canApply)
        await reviewing.load()
        XCTAssertEqual(reviewing.conflict, [])
        XCTAssertTrue(reviewing.canApply)
    }

    func testAReviewThatCannotBeMadeSaysWhy() async {
        let reviewing = makeReviewing(readingFails: .unavailable)
        await reviewing.load()
        XCTAssertNil(reviewing.review)
        XCTAssertEqual(reviewing.problem, L10n.string("File restore is unavailable."))
        XCTAssertTrue(reviewing.isStale)
        XCTAssertFalse(reviewing.canApply)
    }

    func testARefusalOfClaudeCodeKeepsItsReason() {
        XCTAssertEqual(HarnessFileRewindResult.refusal("No file checkpoint found for this message."),
                       L10n.format("Claude Code couldn't rewind the files: %@", "No file checkpoint found for this message."))
        for missing in [nil, ""] {
            XCTAssertEqual(HarnessFileRewindResult.refusal(missing), L10n.string("File restore is unavailable."))
        }
        let korean = L10n.string("Claude Code couldn't rewind the files: %@", languageCode: "ko")
        XCTAssertEqual(korean, "Claude Code가 파일을 되돌리지 못했습니다: %@")
    }

    func testTheListLeavesRoomForTheButtons() {
        XCTAssertEqual(FileRewindDialog.listHeight(window: 1_000, textRatio: 1), 420)
        XCTAssertEqual(FileRewindDialog.listHeight(window: 600, textRatio: 1), 280)
        XCTAssertEqual(FileRewindDialog.listHeight(window: 400, textRatio: 2), 136)
    }
}
