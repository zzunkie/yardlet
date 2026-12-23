import XCTest
@testable import NativeHarnessClient

final class TranscriptTableWidthsTests: XCTestCase {
    func testColumnsKeepTheirWidthWhenTheTableFits() {
        XCTAssertEqual(TranscriptTableWidths.fitting(content: [40, 200], words: [40, 60], available: 300), [40, 200])
    }

    func testAWideColumnWrapsIntoTheRoomLeft() {
        let widths = TranscriptTableWidths.fitting(content: [50, 900], words: [50, 80], available: 600)
        XCTAssertEqual(widths[0], 50, accuracy: 0.01)
        XCTAssertEqual(widths[1], 550, accuracy: 0.01)
        XCTAssertTrue(TranscriptTableWidths.fits(content: [50, 900], available: 600))
    }

    func testATableOfManyColumnsScrollsWithLimitedColumns() {
        let content = Array(repeating: CGFloat(400), count: 7)
        XCTAssertFalse(TranscriptTableWidths.fits(content: content, available: 600))
        XCTAssertEqual(TranscriptTableWidths.scrolling(content: content, words: content.map { _ in 90 }), content.map { _ in 280 })
        XCTAssertEqual(TranscriptTableWidths.scrolling(content: [400], words: [320]), [320])
    }
}
