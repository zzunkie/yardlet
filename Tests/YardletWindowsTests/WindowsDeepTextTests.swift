import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsDeepTextTests: XCTestCase {
    func testTextThatNestsVeryDeeplyIsReadOnASmallStackToo() async {
        let quotes = String(repeating: ">", count: 3_000) + " x"
        let lists = String(repeating: "- ", count: 2_000) + "x"
        let emphasis = String(repeating: "*a ", count: 3_000) + String(repeating: "b* ", count: 3_000)
        let endless = String(repeating: ">", count: 200_000)
        XCTAssertEqual([quotes, lists, emphasis, endless].map { TranscriptMarkdownDocument($0).blocks.count }, [1, 1, 1, 1])
        XCTAssertTrue(TranscriptInlineContent(line: emphasis).plainText.hasPrefix("a a a"))
        let started = ContinuousClock.now
        for _ in 0..<20 { _ = TranscriptMarkdownDocument(quotes) }
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(10))
    }

    func testMarksThatNestWithoutEndAreShownAsWritten() {
        let marks = String(repeating: "*a ", count: 120_000) + String(repeating: "b* ", count: 120_000)
        XCTAssertEqual(TranscriptMarkdownDocument(marks).blocks.count, 1)
        XCTAssertEqual(TranscriptInlineContent(line: marks).plainText.count, marks.count)
    }

    func testAPictureThatLeadsToAVeryDeepPlaceIsRead() {
        let place = "a>" + String(repeating: "![", count: 3_000) + "x" + String(repeating: "](y)", count: 3_000)
        let picture = TranscriptMarkdownPicture(source: "picture.png", alt: "", title: nil, link: place)
        XCTAssertNotEqual(picture.target(in: nil)?.absoluteString, place)
        let plain = TranscriptMarkdownPicture(source: "picture.png", alt: "", title: nil, link: "https://example.com/a")
        XCTAssertEqual(plain.target(in: nil)?.absoluteString, "https://example.com/a")
    }

    func testAThreadGetsTheStackItAskedFor() {
        let isDone = expectation(description: "deep")
        WindowsThread.start("deep", stackSize: 64 << 20) {
            @inline(never) func descend(_ depth: Int, _ numbers: (Int, Int, Int, Int)) -> Int {
                depth == 0 ? numbers.0 : descend(depth - 1, (numbers.1, numbers.2, numbers.3, depth)) &+ numbers.0
            }
            XCTAssertNotEqual(descend(60_000, (1, 2, 3, 4)), 0)
            isDone.fulfill()
        }
        wait(for: [isDone], timeout: 20)
    }
}
