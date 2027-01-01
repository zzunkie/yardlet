import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsDesignNoteSearchTests: XCTestCase {
    private typealias Frame = NoteSearchRules.Frame

    private func wrapped(at letters: Int) -> (Range<Int>) -> Frame? {
        { range in
            let first = range.lowerBound / letters, last = (range.upperBound - 1) / letters
            let isOneLine = first == last
            return Frame(x: isOneLine ? Double(range.lowerBound % letters) * 10 : 0, y: Double(first) * 20,
                         width: isOneLine ? Double(range.count) * 10 : Double(letters) * 10, height: Double(last - first + 1) * 20)
        }
    }

    func testTheChosenWordsAreLookedForWhenTheyStandOnOneLine() {
        let text = "Plan\n오늘 할 일\nend"
        XCTAssertEqual(NoteSearchRules.wordsToFind(at: NSRange(location: 5, length: 2), in: text), "오늘")
        XCTAssertNil(NoteSearchRules.wordsToFind(at: NSRange(location: 5, length: 0), in: text))
        XCTAssertNil(NoteSearchRules.wordsToFind(at: NSRange(location: 2, length: 5), in: text))
        XCTAssertNil(NoteSearchRules.wordsToFind(at: NSRange(location: 4, length: 1), in: text))
        XCTAssertNil(NoteSearchRules.wordsToFind(at: NSRange(location: 0, length: 99), in: text))
    }

    func testEscapeClosesTheFinderBeforeItAnswersASuggestion() {
        let failed = NoteBook.Asking.failed("why")
        XCTAssertEqual(NoteEscape.next(isFinding: true, hasSuggestion: true, asking: failed), .find)
        XCTAssertEqual(NoteEscape.next(isFinding: false, hasSuggestion: true, asking: failed), .suggestion)
        XCTAssertEqual(NoteEscape.next(isFinding: false, hasSuggestion: false, asking: failed), .failure)
        XCTAssertNil(NoteEscape.next(isFinding: false, hasSuggestion: false, asking: .idle))
    }

    func testTheNextMatchIsCountedFromTheCaretAlsoAfterAnEdit() {
        let before = FileMatches(of: "milk", in: "Milk\nbread\nmilk")
        XCTAssertEqual(before.index(from: 5), 1)
        let after = FileMatches(of: "milk", in: "Milk\nmore milk\nbread\nmilk")
        XCTAssertEqual(after.starts.count, 3)
        XCTAssertEqual(after.index(from: 14), 2)
        XCTAssertEqual(after.index(beside: 14..<14, backward: true), 1)
        XCTAssertEqual(after.index(beside: after.range(2), backward: false), 0)
    }

    func testKoreanLettersInPartsAreFoundWhereTheyStand() {
        let parts = "한글".decomposedStringWithCanonicalMapping
        let matches = FileMatches(of: "한글", in: "a\n\(parts) 한글")
        XCTAssertEqual(matches.starts.count, 2)
        XCTAssertEqual(matches.range(0), 2..<2 + parts.utf16.count)
    }

    func testAMatchOverTheEndOfALineIsMarkedOnBothLines() {
        let frame = wrapped(at: 10)
        XCTAssertEqual(NoteSearchRules.pieces(of: 2..<5, frame: frame), [Frame(x: 20, y: 0, width: 30, height: 20)])
        XCTAssertEqual(NoteSearchRules.pieces(of: 8..<12, frame: frame),
                       [Frame(x: 80, y: 0, width: 20, height: 20), Frame(x: 0, y: 20, width: 20, height: 20)])
        XCTAssertEqual(NoteSearchRules.pieces(of: 8..<31, frame: frame).map(\.width), [20, 100, 100, 10])
        XCTAssertEqual(NoteSearchRules.pieces(of: 3..<3, frame: frame), [])
    }

    func testOnlyMatchesNearTheShownLinesAreMarked() {
        let matches = FileMatches(of: "a", in: String(repeating: "a---------", count: 100))
        let frame = wrapped(at: 10)
        XCTAssertEqual(NoteSearchRules.shown(matches, from: 200, to: 300, frame: frame), 10..<15)
        XCTAssertEqual(NoteSearchRules.shown(matches, from: 0, to: 30, frame: frame), 0..<2)
        XCTAssertEqual(NoteSearchRules.shown(matches, from: 9_000, to: 9_100, frame: frame), 100..<100)
        XCTAssertEqual(NoteSearchRules.shown(FileMatches(of: "x", in: "a"), from: 0, to: 30, frame: frame), 0..<0)
    }
}
