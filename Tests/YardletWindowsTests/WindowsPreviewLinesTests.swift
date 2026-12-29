import XCTest
@testable import NativeHarnessClient

final class WindowsPreviewLinesTests: XCTestCase {
    private let lineHeight = 18.0
    private var viewport: Double { 14 * lineHeight }

    func testAFileOfAThousandLinesMakesFortyAtFirst() {
        let blocks = PreviewLineBlocks(count: 1_000)
        XCTAssertEqual(blocks.blocks, 50)
        XCTAssertEqual((0..<blocks.blocks).flatMap(blocks.lines), Array(0..<1_000))
        let first = blocks.near(0, viewport: viewport, lineHeight: lineHeight)
        XCTAssertEqual(first.flatMap(blocks.lines).count, 40)
    }

    func testEveryLineInViewIsMadeWhereverThePageStands() {
        let blocks = PreviewLineBlocks(count: 995)
        let end = 995 * lineHeight - viewport
        for offset in stride(from: 0, through: end, by: 37) {
            let made = Set(blocks.near(offset, viewport: viewport, lineHeight: lineHeight).flatMap(blocks.lines))
            let top = Int(offset / lineHeight), bottom = min(994, Int((offset + viewport - 1) / lineHeight))
            XCTAssertTrue(made.isSuperset(of: top...bottom), "\(offset)")
            XCTAssertLessThanOrEqual(made.count, 80)
        }
    }

    func testAShortPreviewIsMadeWhole() {
        for count in [1, 14, 33, 40] {
            let blocks = PreviewLineBlocks(count: count)
            XCTAssertEqual(blocks.near(0, viewport: viewport, lineHeight: lineHeight).flatMap(blocks.lines).count, count)
        }
        XCTAssertTrue(PreviewLineBlocks(count: 0).near(0, viewport: viewport, lineHeight: lineHeight).isEmpty)
    }

    func testAChangeOfManyFilesShowsTheFirstOnes() {
        XCTAssertEqual(PreviewLineBlocks.files(from: 0, of: 5) { _ in 1_000 }, 1)
        XCTAssertEqual(PreviewLineBlocks.files(from: 1, of: 5) { _ in 1_000 }, 2)
        XCTAssertEqual(PreviewLineBlocks.files(from: 0, of: 3) { _ in 10 }, 3)
        XCTAssertEqual(PreviewLineBlocks.files(from: 0, of: 30) { _ in 10 }, 6)
        XCTAssertEqual(PreviewLineBlocks.files(from: 0, of: 0) { _ in 10 }, 0)
    }
}
