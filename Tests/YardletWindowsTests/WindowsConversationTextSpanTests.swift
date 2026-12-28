import Foundation
import WindowsFoundation
import XCTest
@testable import NativeHarnessClient

final class WindowsConversationTextSpanTests: XCTestCase {
    private static let lengths = [10, 0, 5, 8]

    private func ranges(_ from: (Int, Int), _ to: (Int, Int)) -> [[Int]] {
        ConversationTextSpan.ranges(from: .init(piece: from.0, index: from.1), to: .init(piece: to.0, index: to.1)) {
            Self.lengths[$0]
        }.map { [$0.piece, $0.range.location, $0.range.length] }
    }

    func testAPressBesideTheWordsBecomesADragAfterFourPoints() {
        let start = Point(x: 100, y: 50)
        for (x, y, isDrag) in [(100, 50, false), (104, 50, false), (103, 53, true), (100, 45, true), (95, 50, true)] {
            XCTAssertEqual(ConversationTextSelection.isDrag(from: start, to: Point(x: Float(x), y: Float(y))), isDrag, "\(x), \(y)")
        }
    }

    func testADragTakesTheRestOfTheFirstTextAndTheStartOfTheLast() {
        XCTAssertEqual(ranges((0, 4), (3, 3)), [[0, 4, 6], [2, 0, 5], [3, 0, 3]])
        XCTAssertEqual(ranges((3, 3), (0, 4)), [[0, 4, 6], [2, 0, 5], [3, 0, 3]])
        XCTAssertEqual(ranges((0, 10), (2, 2)), [[2, 0, 2]])
        XCTAssertEqual(ranges((2, 4), (2, 1)), [[2, 1, 3]])
        XCTAssertEqual(ranges((0, 2), (0, 99)), [[0, 2, 8]])
        XCTAssertTrue(ranges((2, 3), (2, 3)).isEmpty)
    }

    private func part(_ message: Int, _ key: ConversationFindSegmentKey, _ text: String, marker: String = "",
                      from: Int = 0, length: Int? = nil) -> ConversationTextPart {
        ConversationTextPart(message: message, key: key, text: text, marker: marker,
                             range: NSRange(location: from, length: length ?? text.utf16.count - from))
    }

    func testCopyingAcrossBlocksGivesTheTextAsItReads() {
        let copied = ConversationTextSpan.joined([
            part(0, .text, "What changed in the parser?", from: 16),
            part(1, .block([0]), "What changed"),
            part(1, .block([1, 0, 0]), "The lexer ends with .end.", marker: "• "),
            part(1, .block([1, 1, 0]), "The tests cover:", marker: "• "),
            part(1, .block([1, 1, 1, 0, 0]), "no characters", marker: "  1. "),
            part(1, .block([1, 1, 1, 1, 0]), "let empty = \"\"", marker: "  2. \n"),
            part(1, .block([2]), "func parse() {\n}"),
            part(1, .cell([3], row: nil, column: 0), "Case"),
            part(1, .cell([3], row: nil, column: 1), "Time"),
            part(2, .block([0]), "Nothing else changed.", length: 12)
        ])
        XCTAssertEqual(copied, """
        the parser?

        What changed

        • The lexer ends with .end.
        • The tests cover:
          1. no characters
          2.\(" ")
        let empty = ""

        func parse() {
        }

        Case

        Time

        Nothing else
        """)
    }

    func testAMarkerComesAlongOnlyWithTheStartOfItsText() {
        let first = part(0, .block([0, 0, 0]), "One thing", marker: "• ", from: 4)
        let second = part(0, .block([0, 1, 0]), "Another", marker: "• ")
        XCTAssertEqual(ConversationTextSpan.joined([first, second]), "thing\n• Another")
        XCTAssertEqual(ConversationTextSpan.joined([second]), "Another")
        XCTAssertTrue(ConversationTextSpan.joined([]).isEmpty)
    }

    func testASelectionReachingPastATextThatGotShorterTakesWhatIsThere() {
        XCTAssertEqual(ConversationTextSpan.joined([part(0, .text, "Short", length: 40)]), "Short")
        XCTAssertEqual(ConversationTextSpan.joined([part(0, .text, "Short", from: 9, length: 4), part(1, .text, "Next")]), "Next")
    }

    func testAPlaceInsideACharacterMovesToItsStart() {
        let text = "a\u{1F600}b"
        XCTAssertEqual(ConversationTextSpan.whole(1, in: text), 1)
        XCTAssertEqual(ConversationTextSpan.whole(2, in: text), 1)
        XCTAssertEqual(ConversationTextSpan.whole(text.utf16.count - 1, in: text), text.utf16.count - 1)
        XCTAssertEqual(ConversationTextSpan.whole(99, in: text), text.utf16.count)
    }

    func testTextsComeInTheOrderTheyAreRead() {
        let keys: [ConversationFindSegmentKey] = [
            .block([2]), .cell([1], row: 0, column: 1), .cell([1], row: nil, column: 1), .block([0, 1, 0]),
            .cell([1], row: 0, column: 0), .block([10]), .cell([1], row: nil, column: 0), .block([0, 0, 0])
        ]
        XCTAssertEqual(keys.sorted { $0.order.lexicographicallyPrecedes($1.order) }, [
            .block([0, 0, 0]), .block([0, 1, 0]), .cell([1], row: nil, column: 0), .cell([1], row: nil, column: 1),
            .cell([1], row: 0, column: 0), .cell([1], row: 0, column: 1), .block([2]), .block([10])
        ])
    }

    func testAPlaceKnowsWhatIsDrawnUnderAGrowingListOrTable() {
        XCTAssertTrue(ConversationFindSegmentKey.block([3]).isInside([], from: 3))
        XCTAssertFalse(ConversationFindSegmentKey.block([2, 9]).isInside([], from: 3))
        XCTAssertTrue(ConversationFindSegmentKey.block([2, 9, 0]).isInside([2], from: 9))
        XCTAssertFalse(ConversationFindSegmentKey.block([2, 8, 9]).isInside([2], from: 9))
        XCTAssertFalse(ConversationFindSegmentKey.block([2]).isInside([2], from: 0))
        XCTAssertFalse(ConversationFindSegmentKey.block([4, 9]).isInside([2], from: 0))
        XCTAssertTrue(ConversationFindSegmentKey.cell([2], row: nil, column: 1).isInside([2], from: 0))
        XCTAssertFalse(ConversationFindSegmentKey.cell([2], row: nil, column: 1).isInside([2], from: 1))
        XCTAssertTrue(ConversationFindSegmentKey.cell([2], row: 0, column: 0).isInside([2], from: 1))
        XCTAssertFalse(ConversationFindSegmentKey.text.isInside([], from: 0))
    }
}
