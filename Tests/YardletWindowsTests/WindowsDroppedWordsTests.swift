import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsDroppedWordsTests: XCTestCase {
    private func place(_ x: Double, _ y: Double, in text: String, columns: Int = 6) -> Int {
        let text = text as NSString
        var places: [(column: Int, line: Int)] = []
        var column = 0, line = 0
        for index in 0..<text.length {
            if column == columns { (column, line) = (0, line + 1) }
            places.append((column, line))
            column += 1
            if text.character(at: index) == 13 { (column, line) = (0, line + 1) }
        }
        return DroppedWords.place(at: CGPoint(x: x, y: y), in: text) { index, isEnd in
            guard places.indices.contains(index) else { return nil }
            let isLineEnd = text.character(at: index) == 13, spot = places[index], top = Double(spot.line * 20 + 5)
            return .init(x: Double(spot.column * 10 + 8 + (isEnd && !isLineEnd ? 10 : 0)), top: top, bottom: top + 20)
        }
    }

    func testWordsLandBetweenTheNearestLetters() {
        XCTAssertEqual(place(0, 15, in: "abcd"), 0)
        XCTAssertEqual(place(21, 15, in: "abcd"), 1)
        XCTAssertEqual(place(25, 15, in: "abcd"), 2)
        XCTAssertEqual(place(300, 15, in: "abcd"), 4)
        XCTAssertEqual(place(50, 15, in: ""), 0)
    }

    func testWordsStayInTheLineTheyAreDroppedOn() {
        let text = "ab\rcdef\r\rgh"
        XCTAssertEqual(place(300, 15, in: text), 2)
        XCTAssertEqual(place(0, 35, in: text), 3)
        XCTAssertEqual(place(300, 35, in: text), 7)
        XCTAssertEqual(place(300, 55, in: text), 8)
        XCTAssertEqual(place(0, 75, in: text), 9)
    }

    func testWordsAboveOrBelowTheTextLandInItsNearestLine() {
        XCTAssertEqual(place(20, 0, in: "ab\rcd"), 1)
        XCTAssertEqual(place(20, 300, in: "ab\rcd"), 4)
        XCTAssertEqual(place(300, 300, in: "ab\rcd"), 5)
        XCTAssertEqual(place(20, 300, in: "ab\r"), 3)
        XCTAssertEqual(place(38, 1, in: "abcdef"), 3)
        XCTAssertEqual(place(38, 28, in: "abcdef"), 3)
        XCTAssertEqual(place(0, 300, in: "a"), 0)
    }

    func testALongLineThatWrapsIsReadLineByLine() {
        XCTAssertEqual(place(0, 35, in: "abcdefghij"), 6)
        XCTAssertEqual(place(31, 35, in: "abcdefghij"), 8)
        XCTAssertEqual(place(300, 15, in: "abcdefghij"), 6)
    }

    func testALetterOfTwoUnitsIsNotCut() {
        XCTAssertEqual(place(17, 15, in: "😀b"), 0)
        XCTAssertEqual(place(20, 15, in: "😀b"), 2)
        XCTAssertEqual(place(41, 15, in: "a😀b"), 3)
        XCTAssertEqual(place(300, 15, in: "a😀"), 3)
        XCTAssertEqual(place(300, 300, in: "a\r😀"), 4)
    }
}
