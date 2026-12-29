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

    private func units(_ unit: ConversationTextUnit, _ text: String, _ places: [Int]) -> [String] {
        places.map { (text as NSString).substring(with: unit.range(at: $0, in: text)) }
    }

    func testClicksChooseHowASelectionGoesOn() {
        XCTAssertEqual([1, 2, 3, 4].map(ConversationTextUnit.init(clicks:)), [.character, .word, .paragraph, .paragraph])
        XCTAssertEqual(units(.character, "one two", [0, 5, 99]), ["", "", ""])
    }

    func testWordsAreTakenWhole() {
        XCTAssertEqual(units(.word, "It's a_b, 3rd.", [0, 3, 4, 6, 8, 10, 13, 14]),
                       ["It's", "It's", "It's", "a_b", "a_b", "3rd", "3rd", "3rd"])
        XCTAssertEqual(units(.word, "\u{AC80}\u{C0AC}\u{B97C} \u{D588}\u{B2E4}", [1, 5, 6]),
                       ["\u{AC80}\u{C0AC}\u{B97C}", "\u{D588}\u{B2E4}", "\u{D588}\u{B2E4}"])
        XCTAssertEqual(units(.word, "\u{6771}\u{4EAC}\u{306B}\u{30D0}\u{30B9}", [0, 2, 3]),
                       ["\u{6771}\u{4EAC}", "\u{306B}", "\u{30D0}\u{30B9}"])
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        XCTAssertEqual(units(.word, "- " + family, [2, 5]), [family, family])
        XCTAssertEqual(units(.word, "", [0]), [""])
    }

    func testParagraphsEndAtTheirLines() {
        XCTAssertEqual(units(.paragraph, "one two\nthree\r\n\nfour", [0, 7, 8, 13, 15, 16, 20]),
                       ["one two", "one two", "three", "three", "", "four", "four"])
    }

    func testBothEndsAreWholeInEitherDirection() {
        let first = NSRange(location: 4, length: 6), second = NSRange(location: 0, length: 8)
        for (anchor, focus) in [((0, first), (2, second)), ((2, second), (0, first))] {
            let ends = ConversationTextSpan.ends(anchor, focus)
            XCTAssertEqual(ends.start, .init(piece: 0, index: 4))
            XCTAssertEqual(ends.end, .init(piece: 2, index: 8))
        }
    }

    func testASelectionStaysOnItsWordsWhenTheTextAroundThemChanges() throws {
        let cases: [(old: String, words: String, new: String, now: String)] = [
            ("Some words", "words", "Some words and more", "words"),
            ("Some **bold", "bold", "Some bold", "bold"),
            ("Some **bold", "Some", "Some bold text", "Some"),
            ("Some **bold", "me **bo", "Some bold", "me bo"),
            ("A [page](https://a.b", "page", "A page and", "page"),
            ("one `two` three", "three", "one two three", "three"),
            ("a bold word", "word", "a *bold* word", "word")
        ]
        for (old, words, new, now) in cases {
            let range = (old as NSString).range(of: words)
            let moved = ConversationTextSpan.moved(range, from: old, to: new)
            XCTAssertEqual((new as NSString).substring(with: moved), now, old)
        }
        let gone = ConversationTextSpan.moved(NSRange(location: 2, length: 3), from: "a bcd", to: "a")
        XCTAssertEqual(gone, NSRange(location: 1, length: 0))
    }
}
