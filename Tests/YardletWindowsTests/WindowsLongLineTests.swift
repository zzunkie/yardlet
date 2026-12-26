import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsLongLineTests: XCTestCase {
    private let longest = FileRows.longest

    private func rows(_ text: String) -> FileRows {
        let document = WorkspaceFileDocument(path: "a.txt", text: text)
        return FileRows(document.text, length: document.utf16Length, lineStarts: document.lineStarts)
    }

    private func walk(_ rows: FileRows, from start: Int, by step: FileRows.Step) -> [Int] {
        var places = [start]
        while places.count <= rows.length + 1, let place = places.last {
            let next = rows.moved(place, by: step)
            guard next != place else { break }
            places.append(next)
        }
        return places
    }

    func testTheKeyboardCrossesTheRowsOfOneLongLine() {
        let rows = rows(String(repeating: "a", count: longest * 2 + 10))
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.moved(longest, by: .left), longest - 1)
        XCTAssertEqual(rows.moved(longest * 2, by: .left), longest * 2 - 1)
        XCTAssertEqual(rows.moved(longest - 1, by: .right), longest)
        XCTAssertEqual(walk(rows, from: longest + 3, by: .left), Array((0...longest + 3).reversed()))
        XCTAssertEqual(walk(rows, from: longest - 3, by: .right).last, rows.length)
    }

    func testAnEmojiAtTheEdgeOfARowIsCrossedWhole() {
        let rows = rows(String(repeating: "a", count: longest - 1) + "😀" + String(repeating: "b", count: longest + 1_000))
        XCTAssertEqual((0..<rows.count).map { rows.range(ofRow: $0).lowerBound }, [0, longest + 1, longest * 2 + 1])
        XCTAssertEqual(rows.moved(longest + 1, by: .left), longest - 1)
        XCTAssertEqual(rows.moved(longest - 1, by: .right), longest + 1)
    }

    func testTheEndOfALineIsNeverARowOfItsOwn() {
        let fits = rows(String(repeating: "a", count: longest) + "\r\nb")
        XCTAssertEqual(fits.count, 2)
        XCTAssertEqual(fits.range(ofRow: 0), 0..<longest)
        XCTAssertEqual(fits.moved(longest + 2, by: .left), longest)
        let longer = rows(String(repeating: "a", count: longest + 1) + "\r\nb")
        XCTAssertEqual((0..<longer.count).map { longer.range(ofRow: $0) },
                       [0..<longest, longest..<longest + 1, longest + 3..<longest + 4])
        XCTAssertEqual(longer.piece(0..<3).numbers, "1\n\n2")
    }

    func testAnEmptyFileHasOnePlace() {
        let rows = rows("")
        for step in [FileRows.Step.left, .right, .up, .down, .rowStart, .rowEnd] { XCTAssertEqual(rows.moved(0, by: step), 0) }
        XCTAssertTrue(rows.word(at: 0).isEmpty)
        XCTAssertEqual(rows.line(at: 0), 0..<0)
        XCTAssertEqual(rows.piece(0..<1).numbers, "1")
        XCTAssertEqual(rows.rows(ofLine: -5), 0..<1)
        XCTAssertNil(rows.piece(0..<1).place(0..<0))
    }

    func testAWordEndsAtTheEdgesOfItsLine() {
        let rows = rows("_a1-b\n가나\n👨‍👩‍👧 x")
        XCTAssertEqual(rows.word(at: 0), 0..<3)
        XCTAssertEqual(rows.word(at: 3), 3..<3)
        XCTAssertEqual(rows.word(at: 5), 5..<5, "the end of a line is no word")
        XCTAssertEqual(rows.word(at: 7), 6..<8)
        XCTAssertTrue(rows.word(at: 9).isEmpty)
        XCTAssertEqual(rows.word(at: rows.length - 1), rows.length - 1..<rows.length)
    }

    func testAVeryWideLineIsNotDrawnForever() {
        XCTAssertEqual(rows(String(repeating: "가", count: 5_000)).columns, longest * 2)
        XCTAssertEqual("\t가a".displayColumns, 11)
        XCTAssertEqual(DiffLineRows.columns(of: String(repeating: "\t", count: 5_000)), 5_000)
        XCTAssertEqual(DiffLineRows.columns(of: ""), 0)
    }

    func testCommentsStandOnlyWhereTheirLineIs() {
        typealias Rows = DiffLineRows
        let length = Rows.blockLength
        XCTAssertEqual(Rows.rows(count: length, cardsAfter: [length - 1, length, -2, .max, .min]),
                       [.lines(0..<length), .cards(after: length - 1)])
        XCTAssertEqual(Rows.rows(count: 3, cardsAfter: [1, 0, -1]),
                       [.cards(after: -1), .lines(0..<1), .cards(after: 0), .lines(1..<2), .cards(after: 1), .lines(2..<3)])
        XCTAssertEqual(Rows.rows(count: 0, cardsAfter: []), [])
    }
}
