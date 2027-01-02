import XCTest
@testable import NativeHarnessClient

final class FileThreeWayMergeTests: XCTestCase {
    func testNonOverlappingChangesAutoMergeCleanly() {
        let base = """
            line 1
            line 2
            line 3
            line 4
            line 5
            """
        let mine = """
            line 1 edited by me
            line 2
            line 3
            line 4
            line 5
            """
        let disk = """
            line 1
            line 2
            line 3
            line 4
            line 5 edited by agent
            """
        let result = FileThreeWayMerge.merge(base: base, mine: mine, disk: disk)
        XCTAssertFalse(result.hasConflicts)
        XCTAssertEqual(result.autoMergedCount, 2)
        XCTAssertEqual(result.resolvedText(), """
            line 1 edited by me
            line 2
            line 3
            line 4
            line 5 edited by agent
            """)
    }

    func testOverlappingConflictSupportsMineDiskAndBothChoices() {
        let base = "# Summary\n\nFirst item\nSecond item\nThird item\n"
        let mine = "# Summary\n\nFirst item\nSecond item edited by me\nThird item\n"
        let disk = "# Summary\n\nFirst item\nSecond item edited by Codex\nThird item\n"
        let result = FileThreeWayMerge.merge(base: base, mine: mine, disk: disk)
        XCTAssertTrue(result.hasConflicts)
        XCTAssertEqual(result.conflicts.count, 1)
        let hunk = result.conflicts[0]
        XCTAssertEqual(hunk.contextHeading, "Summary")
        XCTAssertEqual(hunk.mineText, "Second item edited by me")
        XCTAssertEqual(hunk.diskText, "Second item edited by Codex")

        XCTAssertEqual(result.resolvedText(choices: [hunk.id: .mine]), mine)
        XCTAssertEqual(result.resolvedText(choices: [hunk.id: .disk]), disk)
        XCTAssertEqual(
            result.resolvedText(choices: [hunk.id: .both]),
            "# Summary\n\nFirst item\nSecond item edited by me\nSecond item edited by Codex\nThird item\n"
        )
    }

    func testMixedNonOverlappingAndOverlappingReportsAutoMergedCount() {
        let base = "a\nb\nc\nd\ne\nf\n"
        let mine = "a-mine\nb\nc-mine\nd\ne\nf\n"
        let disk = "a\nb\nc-disk\nd\ne-disk\nf-disk\n"
        let result = FileThreeWayMerge.merge(base: base, mine: mine, disk: disk)
        XCTAssertEqual(result.conflicts.count, 1)
        XCTAssertEqual(result.autoMergedCount, 2)
        let id = result.conflicts[0].id
        XCTAssertEqual(result.resolvedText(choices: [id: .mine]), "a-mine\nb\nc-mine\nd\ne-disk\nf-disk\n")
        XCTAssertEqual(result.resolvedText(choices: [id: .disk]), "a-mine\nb\nc-disk\nd\ne-disk\nf-disk\n")
    }

    func testCRLFLineEndingsArePreservedAcrossMergeAndConflictResolution() {
        let base = "alpha\r\nbeta\r\ngamma\r\ndelta\r\n"
        let mine = "alpha-me\r\nbeta\r\ngamma\r\ndelta\r\n"
        let disk = "alpha\r\nbeta\r\ngamma\r\ndelta-agent\r\n"
        let clean = FileThreeWayMerge.merge(base: base, mine: mine, disk: disk)
        XCTAssertFalse(clean.hasConflicts)
        XCTAssertEqual(clean.lineEnding, .crlf)
        XCTAssertEqual(clean.resolvedText(), "alpha-me\r\nbeta\r\ngamma\r\ndelta-agent\r\n")

        let mineConflict = "alpha\r\nbeta-me\r\ngamma\r\ndelta\r\n"
        let diskConflict = "alpha\r\nbeta-disk\r\ngamma\r\ndelta\r\n"
        let conflicted = FileThreeWayMerge.merge(base: base, mine: mineConflict, disk: diskConflict)
        XCTAssertEqual(conflicted.lineEnding, .crlf)
        XCTAssertEqual(conflicted.conflicts.count, 1)
        XCTAssertEqual(
            conflicted.resolvedText(choices: [0: .both]),
            "alpha\r\nbeta-me\r\nbeta-disk\r\ngamma\r\ndelta\r\n"
        )
    }

    func testIdenticalConcurrentEditsMergeWithoutConflict() {
        let base = "one\ntwo\nthree\n"
        let edited = "one\ntwo-updated\nthree\n"
        let result = FileThreeWayMerge.merge(base: base, mine: edited, disk: edited)
        XCTAssertFalse(result.hasConflicts)
        XCTAssertEqual(result.resolvedText(), edited)
    }

    func testInsertionsAtSamePositionConflictWhenDifferent() {
        let base = "top\nbottom\n"
        let mine = "top\nmiddle-me\nbottom\n"
        let disk = "top\nmiddle-disk\nbottom\n"
        let result = FileThreeWayMerge.merge(base: base, mine: mine, disk: disk)
        XCTAssertTrue(result.hasConflicts)
        XCTAssertEqual(result.conflicts.count, 1)
        XCTAssertEqual(result.resolvedText(choices: [0: .both]), "top\nmiddle-me\nmiddle-disk\nbottom\n")
    }

    func testEmptySideConflictPreservesNonEmptyTrailingNewline() {
        let mineEmpty = FileThreeWayMerge.merge(base: "old\n", mine: "", disk: "new\n")
        XCTAssertTrue(mineEmpty.hasConflicts)
        XCTAssertEqual(mineEmpty.resolvedText(choices: [0: .mine]), "")
        XCTAssertEqual(mineEmpty.resolvedText(choices: [0: .disk]), "new\n")
        XCTAssertEqual(mineEmpty.resolvedText(choices: [0: .both]), "new\n")

        let diskEmpty = FileThreeWayMerge.merge(base: "old\n", mine: "new\n", disk: "")
        XCTAssertTrue(diskEmpty.hasConflicts)
        XCTAssertEqual(diskEmpty.resolvedText(choices: [0: .mine]), "new\n")
        XCTAssertEqual(diskEmpty.resolvedText(choices: [0: .disk]), "")
        XCTAssertEqual(diskEmpty.resolvedText(choices: [0: .both]), "new\n")

        let crlfMineEmpty = FileThreeWayMerge.merge(base: "old\r\n", mine: "", disk: "new\r\n")
        XCTAssertEqual(crlfMineEmpty.resolvedText(choices: [0: .disk]), "new\r\n")
    }

    func testCleanDeletionOfAllLinesReturnsEmptyStringWhileSingleBlankLineIsPreserved() {
        let allDeleted = FileThreeWayMerge.merge(base: "first\nsecond\n", mine: "second\n", disk: "first\n")
        XCTAssertFalse(allDeleted.hasConflicts)
        XCTAssertEqual(allDeleted.resolvedText(), "")

        let singleBlankLine = FileThreeWayMerge.merge(base: "first\n\n", mine: "\n", disk: "first\n\n")
        XCTAssertFalse(singleBlankLine.hasConflicts)
        XCTAssertEqual(singleBlankLine.resolvedText(), "\n")
    }
}
