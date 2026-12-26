import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsLargeFileTests: XCTestCase {
    private func seconds(_ work: () -> Void) -> Double {
        let started = ContinuousClock.now
        work()
        let spent = ContinuousClock.now - started
        return Double(spent.components.seconds) + Double(spent.components.attoseconds) / 1e18
    }

    private func check(_ name: String, _ text: String, open: Double = 60, scroll: Double = 10) {
        let document = WorkspaceFileDocument(path: "a.txt", text: text, highlight: .later(keeping: UUID()))
        var rows = FileRows("", length: 0, lineStarts: [0])
        let opening = seconds { rows = FileRows(document) }
        let scrolling = seconds {
            let last = rows.count
            for _ in 0..<20 { _ = rows.piece(max(0, last - 30)..<last) }
            for step in [FileRows.Step.left, .right, .up, .rowStart] { _ = rows.moved(rows.length - 5, by: step) }
        }
        print("large file, \(name): \(rows.count) rows, opened in \(opening) s, scrolled in \(scrolling) s")
        XCTAssertLessThan(opening, open, name)
        XCTAssertLessThan(scrolling, scroll, name)
    }

    func testALargeKoreanFileOpensAndScrollsLikeAnyOther() {
        let size = 20 * 1024 * 1024
        let korean = "가나다라 마바사 아자차카 타파하\n", latin = String(repeating: "a", count: korean.utf8.count - 1) + "\n"
        check("Latin lines", String(repeating: latin, count: size / latin.utf8.count))
        check("Korean lines", String(repeating: korean, count: size / korean.utf8.count))
    }

    func testALongKoreanLineAndManyShortOnesOpenAndScroll() {
        check("one Korean line", String(repeating: "가", count: 2 * 1024 * 1024 / 3))
        check("one line of loose letters", String(repeating: "한".decomposedStringWithCanonicalMapping, count: 2 * 1024 * 1024 / 9))
        check("short lines", String(repeating: "가\n", count: 200_000))
    }

    func testARowOfALongLineNeverStartsInsideALetter() {
        for letter in ["가", "한".decomposedStringWithCanonicalMapping, "👨‍👩‍👧‍👦", "🇰🇷", "e\u{301}"] {
            for lead in ["", "a", "ab"] {
                let line = lead + String(repeating: letter, count: 9_000 / letter.utf16.count)
                let rows = FileRows(WorkspaceFileDocument(path: "a.txt", text: line + "\r\nnext"))
                let shown = rows.rows(ofLine: 1).map { rows.text(in: rows.range(ofRow: $0)) }
                XCTAssertGreaterThan(shown.count, 3)
                XCTAssertEqual(shown.map(\.count).reduce(0, +), line.count, letter)
                XCTAssertEqual(Array(shown.joined().utf8), Array(line.utf8), letter)
                XCTAssertEqual(rows.shown(row: rows.count - 1), "next")
            }
        }
    }

    func testPlacesAfterLettersOfEveryLengthAreRight() {
        let text = "가a😀\r\n\r\ne\u{301}한\n\u{2029}끝", rows = FileRows(WorkspaceFileDocument(path: "a.txt", text: text))
        let units = Array(text.utf16)
        XCTAssertEqual(rows.length, units.count)
        for low in 0...units.count {
            for high in low...units.count where (low == 0 || !UTF16.isLeadSurrogate(units[low - 1]))
                && (high == 0 || !UTF16.isLeadSurrogate(units[high - 1])) {
                XCTAssertEqual(Array(rows.text(in: low..<high).utf16), Array(units[low..<high]), "\(low)..<\(high)")
            }
        }
        XCTAssertEqual((0..<rows.count).map { rows.text(in: rows.range(ofRow: $0)) }, ["가a😀", "", "e\u{301}한", "\u{2029}끝"])
    }

    func testLinesAndParagraphsStartWhereTheyDid() {
        let text = "가\ra\r\n😀\u{2029}b\n\r\u{2029}끝\r", document = WorkspaceFileDocument(path: "a.txt", text: text)
        XCTAssertEqual(document.utf16Length, text.utf16.count)
        XCTAssertEqual(document.lineStarts, [0, 5, 10])
        XCTAssertEqual(document.paragraphStarts, [0, 2, 5, 8, 10, 11, 12, 14])
    }
}
