import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsFileLinesTests: XCTestCase {
    private func rows(_ text: String) -> FileRows {
        let document = WorkspaceFileDocument(path: "a.txt", text: text)
        return FileRows(document.text, length: document.utf16Length, lineStarts: document.lineStarts)
    }

    func testEveryLineIsARow() {
        for text in ["one\ntwo\n\nfour", "one\r\ntwo\r\n\r\nfour"] {
            let rows = rows(text)
            XCTAssertEqual(rows.count, 4)
            XCTAssertEqual((0..<4).map { rows.shown(row: $0) }, ["one", "two", "", "four"])
            XCTAssertEqual((0..<4).map(rows.line(ofRow:)), [1, 2, 3, 4])
        }
        XCTAssertEqual(rows("").count, 1)
        XCTAssertEqual(rows("a\n").count, 2)
        XCTAssertEqual(rows("a\tb\n가나다라\n").columns, 10)
    }

    func testALateLineOfALongFileIsFound() {
        let rows = rows((1...20_000).map { "line \($0)" }.joined(separator: "\n"))
        XCTAssertEqual(rows.count, 20_000)
        XCTAssertEqual(rows.rows(ofLine: 19_000), 18_999..<19_000)
        XCTAssertEqual(rows.shown(row: 18_999), "line 19000")
        XCTAssertEqual(rows.rows(ofLine: 90_000), 19_999..<20_000)
        XCTAssertEqual(rows.row(at: rows.range(ofRow: 12_345).lowerBound + 3), 12_345)
        let piece = rows.piece(19_970..<20_000)
        XCTAssertTrue(piece.text.hasSuffix("\nline 20000"))
        XCTAssertTrue(piece.numbers.hasPrefix("19971\n"))
    }

    func testAVeryLongLineGoesOnInTheRowsBelow() {
        let long = String(repeating: "a", count: FileRows.longest - 1) + "😀" + String(repeating: "b", count: 3_000)
        let rows = rows("one\n" + long + "\r\ntwo")
        XCTAssertEqual(rows.count, 5)
        XCTAssertEqual((0..<5).map(rows.line(ofRow:)), [1, 2, 2, 2, 3])
        XCTAssertEqual(rows.rows(ofLine: 2), 1..<4)
        XCTAssertEqual((1..<4).map { rows.shown(row: $0) }.joined(), long)
        XCTAssertEqual(rows.piece(0..<5).numbers, "1\n2\n\n\n3")
        XCTAssertEqual(rows.shown(row: 4), "two")
    }

    func testAPlaceInTheFileIsFoundInItsPiece() throws {
        let text = "zero\r\nfirst\r\nsecond\r\nthird", rows = rows(text), piece = rows.piece(1..<3)
        XCTAssertEqual(piece.text, "first\nsecond")
        let word = (text as NSString).range(of: "second")
        let place = try XCTUnwrap(piece.place(word.location..<NSMaxRange(word)))
        XCTAssertEqual((piece.text as NSString).substring(with: NSRange(place)), "second")
        XCTAssertEqual(piece.place(0..<rows.length), 0..<piece.text.utf16.count)
        XCTAssertNil(piece.place(0..<6))
        XCTAssertEqual(piece.place(11..<13), 5..<6)
    }

    func testColorsComeWithTheirPiece() {
        let text = "let a = 1\r\n/* one\r\ntwo */\r\nlet b = 2", rows = rows(text)
        let tokens = TranscriptCodeSyntax.tokens(in: text, language: "swift"), piece = rows.piece(2..<4)
        let found = piece.tokens(from: tokens, most: 10)
        XCTAssertEqual(found.map { (piece.text as NSString).substring(with: $0.range) }, ["two */", "let", "2"])
        XCTAssertEqual(found.map(\.kind), [.comment, .keyword, .number])
        XCTAssertEqual(piece.tokens(from: tokens, most: 2), [])
        XCTAssertEqual(rows.piece(0..<1).tokens(from: tokens, most: 10).count, 2)
    }

    func testBreaksInsideALineTakeOnePlace() {
        let rows = rows("a\rb\u{0C}c\nd")
        XCTAssertEqual(rows.shown(row: 0), "a↵b↵c")
        XCTAssertEqual(rows.text(in: 0..<5), "a\rb\u{0C}c")
    }

    func testASelectionGrowsFromWhereItBegan() {
        let rows = rows("let some_name = 가나 + 1\r\nnext line")
        XCTAssertEqual(rows.text(in: rows.word(at: 6)), "some_name")
        XCTAssertEqual(rows.text(in: rows.word(at: 17)), "가나")
        XCTAssertTrue(rows.word(at: 14).isEmpty)
        XCTAssertEqual(rows.text(in: rows.line(at: 3)), "let some_name = 가나 + 1\r\n")
        XCTAssertEqual(rows.text(in: rows.line(at: rows.length)), "next line")
        var selection = FileSelection(rows.word(at: 6))
        selection.extend(to: rows.word(at: 17))
        XCTAssertEqual(rows.text(in: selection.range), "some_name = 가나")
        XCTAssertEqual(selection.end, 18)
        selection.extend(to: 0..<0)
        XCTAssertEqual(rows.text(in: selection.range), "let some_name")
        XCTAssertEqual(selection.end, 0)
    }

    func testTheKeyboardMovesOverLineEndsAndWholeCharacters() {
        let rows = rows("a😀\r\nbcdef\ng")
        XCTAssertEqual(rows.moved(1, by: .right), 3)
        XCTAssertEqual(rows.moved(3, by: .left), 1)
        XCTAssertEqual(rows.moved(3, by: .right), 5)
        XCTAssertEqual(rows.moved(5, by: .left), 3)
        XCTAssertEqual(rows.moved(9, by: .down), 12)
        XCTAssertEqual(rows.moved(9, by: .up), 3)
        XCTAssertEqual(rows.moved(7, by: .up), 1)
        XCTAssertEqual(rows.moved(7, by: .rowStart), 5)
        XCTAssertEqual(rows.moved(7, by: .rowEnd), 10)
        XCTAssertEqual(rows.moved(2, by: .up), 0)
        XCTAssertEqual(rows.moved(12, by: .down), 12)
    }

    func testOnlyLongFilesAreCalledLong() {
        let lines = String(repeating: "\n", count: EditableFileText.lineLimit)
        XCTAssertTrue(EditableFileText.isTooLong(WorkspaceFileDocument(path: "a.txt", text: lines)))
        XCTAssertFalse(EditableFileText.isTooLong(WorkspaceFileDocument(path: "a.txt", text: String(lines.dropLast()))))
        let wide = String(repeating: "a", count: EditableFileText.characterLimit + 1)
        XCTAssertTrue(EditableFileText.isTooLong(WorkspaceFileDocument(path: "a.txt", text: wide)))
    }

    func testWordsAreFoundInAFile() {
        let text = "One one\r\nONEone 가나 Éé 가나"
        XCTAssertEqual(FileMatches(of: "one", in: text).starts, [0, 4, 9, 12])
        XCTAssertEqual(FileMatches(of: "one", in: text, matchCase: true).starts, [4, 12])
        XCTAssertEqual(FileMatches(of: "가나", in: text).starts, [16, 22])
        XCTAssertEqual(FileMatches(of: "éÉ", in: text).starts, [19])
        XCTAssertEqual(FileMatches(of: "aa", in: "aaaaa").starts, [0, 2])
        for nothing in ["", "none", String(repeating: "one", count: 20)] {
            XCTAssertEqual(FileMatches(of: nothing, in: text).starts, [])
        }
        XCTAssertNil(FileMatches(of: "none", in: text).index(from: 0))
        XCTAssertNil(FileMatches(of: "none", in: text).index(beside: 0..<0, backward: true))
    }

    func testTheNextMatchGoesAroundTheEnds() {
        let matches = FileMatches(of: "a", in: "a--a--a--")
        XCTAssertEqual(matches.starts, [0, 3, 6])
        XCTAssertEqual(matches.index(from: 0), 0)
        XCTAssertEqual(matches.index(from: 1), 1)
        XCTAssertEqual(matches.index(from: 7), 0)
        XCTAssertEqual(matches.index(beside: 0..<1, backward: false), 1)
        XCTAssertEqual(matches.index(beside: 3..<3, backward: false), 1)
        XCTAssertEqual(matches.index(beside: 6..<7, backward: false), 0)
        XCTAssertEqual(matches.index(beside: 6..<7, backward: true), 1)
        XCTAssertEqual(matches.index(beside: 0..<1, backward: true), 2)
        XCTAssertEqual(matches.indices(in: 3..<7), 1..<3)
        XCTAssertEqual(matches.indices(in: 1..<3), 1..<1)
        XCTAssertEqual(matches.range(2), 6..<7)
    }
}
