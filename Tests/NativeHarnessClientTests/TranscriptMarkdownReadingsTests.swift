import Foundation
import XCTest
@testable import NativeHarnessClient

final class TranscriptMarkdownReadingsTests: XCTestCase {
    func testShortBlocksCountForMoreThanTheirLettersAndTheNewestStay() {
        var readings = RecentReadings<Int>(limit: 100 * (RecentReadings<Int>.share + 4))
        for index in 0..<1_000 { readings.keep(index, for: NSString(string: String(format: "%04d", index))) }
        XCTAssertLessThanOrEqual(readings.count, 101)
        XCTAssertNil(readings.value(for: "0000"))
        for index in 950..<1_000 {
            XCTAssertEqual(readings.value(for: NSString(string: String(format: "%04d", index))), index)
        }
    }

    func testAReadingThatIsUsedStaysWhileOthersPass() {
        var readings = RecentReadings<Int>(limit: 100 * (RecentReadings<Int>.share + 4))
        readings.keep(-1, for: "used")
        for index in 0..<1_000 {
            readings.keep(index, for: NSString(string: String(format: "%04d", index)))
            XCTAssertEqual(readings.value(for: "used"), -1)
        }
    }

    func testALongAnswerIsReadOnce() {
        let readings = TranscriptMarkdownReadings()
        let source = (0..<3_000).map { "- Item \($0)" }.joined(separator: "\n") + "\n\n"
            + (0..<3_000).map { "Paragraph \($0)" }.joined(separator: "\n\n")
        func lists(_ source: String) -> [TranscriptMarkdownListItem] {
            guard case let .unorderedList(items, _)? = TranscriptMarkdownDocument(source, readings: readings).blocks.first
            else { return [] }
            return items
        }
        let first = lists(source), again = lists("- Item new\n" + source)
        XCTAssertEqual(first.count, 3_000)
        XCTAssertEqual(again.count, 3_001)
        XCTAssertTrue(zip(first, again.dropFirst()).allSatisfy { $0.blocks.sharesStorage(with: $1.blocks) })
    }
}
