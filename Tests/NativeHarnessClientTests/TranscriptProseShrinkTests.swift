import AppKit
import XCTest
@testable import NativeHarnessClient

@MainActor
final class TranscriptProseShrinkTests: XCTestCase {
    func testAProseContainerShrinksWhenItsBlockDoes() {
        let view = TranscriptProseContainerView()
        let style = TranscriptProseStyle()
        let width: CGFloat = 400

        let longText = String(repeating: "This sentence is long enough that it wraps. ", count: 60)
        let long = TranscriptProseBlock(block: .paragraph(TranscriptInlineContent(plainText: longText)), path: [0])
        _ = view.update(blocks: [long], style: style)
        let longHeight = view.size(forWidth: width).height
        XCTAssertGreaterThan(longHeight, 200, "The long block must lay out tall enough to seed the high-water mark")
        XCTAssertEqual(view.laidOutHeight, longHeight, accuracy: 1,
                       "The debug laidOutHeight tracks the current layout, not the measurement cache")

        let short = TranscriptProseBlock(block: .paragraph(TranscriptInlineContent(plainText: "Short. Two words.")), path: [0])
        _ = view.update(blocks: [short], style: style)
        let shortHeight = view.size(forWidth: width).height
        XCTAssertLessThan(shortHeight, longHeight / 2,
                          "After shrinking, the laid-out height must match the shorter text, not the old high-water mark")
        XCTAssertLessThan(view.laidOutHeight, longHeight / 2,
                          "The debug laidOutHeight must also report the shorter height")
    }

    func testAStreamingShrinkInANonFitsWidthMessageReusesTheLaidOutWidth() {
        let view = TranscriptProseContainerView()
        XCTAssertFalse(view.fitsWidth)
        let style = TranscriptProseStyle()
        let width: CGFloat = 400

        let long = TranscriptProseBlock(
            block: .paragraph(TranscriptInlineContent(plainText: String(repeating: "word ", count: 200))), path: [0]
        )
        _ = view.update(blocks: [long], style: style)
        _ = view.size(forWidth: width)
        XCTAssertEqual(view.newWidthLayouts, 1, "The first measurement sets the container width once")

        let short = TranscriptProseBlock(
            block: .paragraph(TranscriptInlineContent(plainText: "word word word")), path: [0]
        )
        _ = view.update(blocks: [short], style: style)
        _ = view.size(forWidth: width)
        XCTAssertEqual(view.newWidthLayouts, 1,
                       "A shrink in a non-fits-width message must not restart the layout")
    }

    func testAFitsWidthShrinkStillReturnsTheShortWidthAndHeight() {
        let view = TranscriptProseContainerView()
        view.fitsWidth = true
        let style = TranscriptProseStyle()
        let width: CGFloat = 400

        let long = TranscriptProseBlock(
            block: .paragraph(TranscriptInlineContent(plainText: String(repeating: "This sentence is wide enough. ", count: 20))),
            path: [0]
        )
        _ = view.update(blocks: [long], style: style)
        let longSize = view.size(forWidth: width)
        XCTAssertGreaterThan(longSize.height, 100)

        let short = TranscriptProseBlock(block: .paragraph(TranscriptInlineContent(plainText: "Short.")), path: [0])
        _ = view.update(blocks: [short], style: style)
        let shortSize = view.size(forWidth: width)
        XCTAssertLessThan(shortSize.width, longSize.width,
                          "A fits-width shrink must report the shorter line, not the old maximum width")
        XCTAssertLessThan(shortSize.height, longSize.height / 2)
    }

    func testASentTextIsLaidOutOnceForTheWidthItTakes() {
        let view = TranscriptProseContainerView()
        view.fitsWidth = true
        let words = (1...8).map { String(repeating: "incomprehensibilities ", count: $0) }
        view.update(blocks: [TranscriptProseBlock(
            block: .paragraph(TranscriptInlineContent(plainText: words.joined(separator: "\n"))), path: [0]
        )], style: TranscriptProseStyle())
        let size = view.size(forWidth: 448)
        XCTAssertLessThan(size.width, 448)
        view.frame = CGRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.newWidthLayouts, 1, "The lines fit the width the text takes, so they stay as measured")
        XCTAssertEqual(view.laidOutHeight, size.height)
        XCTAssertEqual(view.size(forWidth: size.width).height, size.height, "Laid out anew at that width, the text is as tall")

        view.frame.size = CGSize(width: size.width - 60, height: size.height)
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(view.laidOutHeight, size.height, "A narrower width wraps the lines again")
    }

    func testAShrinkWithActiveFindDoesNotLayOutAtZeroWidth() {
        let view = TranscriptProseContainerView()
        XCTAssertFalse(view.fitsWidth)
        let style = TranscriptProseStyle()
        let width: CGFloat = 400

        let long = TranscriptProseBlock(
            block: .paragraph(TranscriptInlineContent(plainText: String(repeating: "This is a sentence. ", count: 40))),
            path: [0]
        )
        _ = view.update(blocks: [long], style: style)
        let longHeight = view.size(forWidth: width).height
        XCTAssertGreaterThan(longHeight, 100)

        var find = TranscriptProseFind()
        find.query = "sentence"
        view.update(find: find, contentChanged: true)

        let short = TranscriptProseBlock(
            block: .paragraph(TranscriptInlineContent(plainText: "Short sentence inside.")), path: [0]
        )
        let changed = view.update(blocks: [short], style: style)
        view.update(find: find, contentChanged: changed)
        let shortSize = view.size(forWidth: width)
        XCTAssertEqual(shortSize.width, width,
                       "A non-fits-width message reports the proposed width, not whatever the container held")
        XCTAssertLessThan(shortSize.height, longHeight / 2,
                          "The shrink still reports the shorter height even while find is active")
    }
}
