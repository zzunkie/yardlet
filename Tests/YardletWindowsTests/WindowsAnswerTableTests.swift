import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsAnswerTableTests: XCTestCase {
    func testACopiedTableIsAlsoHTMLWithItsPlacesInBytes() throws {
        let table = "<table><tr><td>표 하나</td></tr></table>"
        let document = ClipboardHTML.document(table)
        let bytes = Array(document.utf8)
        func place(_ name: String) throws -> Int {
            let line = try XCTUnwrap(document.components(separatedBy: "\r\n").first { $0.hasPrefix(name + ":") })
            return try XCTUnwrap(Int(line.dropFirst(name.count + 1)))
        }
        let inside = try bytes[place("StartFragment")..<place("EndFragment")]
        XCTAssertEqual(String(decoding: inside, as: UTF8.self), table)
        let page = try String(decoding: bytes[place("StartHTML")..<place("EndHTML")], as: UTF8.self)
        XCTAssertTrue(page.hasPrefix("<html>"))
        XCTAssertTrue(page.hasSuffix("</html>"))
        XCTAssertEqual(try place("EndHTML"), bytes.count)
    }

    func testCopiedWordsHaveTheLineEndsOfWindows() {
        for (text, copied) in [("a\nb\n", "a\r\nb\r\n"), ("a\r\nb\nc", "a\r\nb\r\nc"), ("\n\n가\t😀", "\r\n\r\n가\t😀"),
                               ("one line", "one line"), ("", "")] {
            XCTAssertEqual(Array(ClipboardWords.windowsLines(text).utf8), Array(copied.utf8), "\(text.debugDescription)")
        }
    }

    @MainActor
    func testAColumnWithoutANameIsCalledByItsNumber() {
        let table = DelimitedFilePreview(headers: ["name", ""], rows: [["a", "b", "c"]])
        XCTAssertEqual((0..<table.columnCount).map { FileTableCells.title(of: table, column: $0) },
                       ["name", L10n.format("Column %d", 2), L10n.format("Column %d", 3)])
    }

    func testAColumnIsMeasuredByItsWidestText() {
        let table = DelimitedFilePreview(headers: ["name"], rows: [["abcde"], ["가나다"], [], ["the longest text"]])
        XCTAssertEqual(FileTableCells.longest(in: table, column: 0, rows: 3), "가나다")
        XCTAssertEqual(FileTableCells.longest(in: table, column: 0, rows: 9), "the longest text")
        XCTAssertEqual(FileTableCells.longest(in: table, column: 1, rows: 9), "")
    }

    func testAPressIsReadAsTheCellItLandedOn() {
        XCTAssertEqual(FileTableCells.index(at: 0, in: [10, 20]), 0)
        XCTAssertEqual(FileTableCells.index(at: 10, in: [10, 20]), 1)
        XCTAssertNil(FileTableCells.index(at: 30, in: [10, 20]))
        XCTAssertNil(FileTableCells.index(at: -1, in: [10, 20]))
    }
}
