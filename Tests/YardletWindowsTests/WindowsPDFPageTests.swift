import XCTest
@testable import NativeHarnessClient

final class WindowsPDFPageTests: XCTestCase {
    func testPagesStandUnderEachOtherAtTheirOwnHeight() {
        let places = PDFPagePlaces(aspects: [1.5, 0.5, 1], width: 400)
        XCTAssertEqual(places.heights, [600, 200, 400])
        XCTAssertEqual(places.tops, [16, 628, 840])
    }

    func testOnlyThePagesInViewAndTheirNeighboursAreDrawn() {
        let places = PDFPagePlaces(aspects: Array(repeating: 1, count: 20), width: 400)
        XCTAssertEqual(places.shown(from: 0, height: 700), 0..<3)
        XCTAssertEqual(places.shown(from: 0, height: 300, beside: 0), 0..<1)
        XCTAssertEqual(places.shown(from: 2_100, height: 500), 4..<8)
        XCTAssertEqual(places.shown(from: 2_100, height: 500, beside: 4), 1..<11)
    }

    func testAPageThatCannotBeReadStandsAsHighAsTheOneBeforeIt() {
        XCTAssertEqual(PDFPagePlaces.filled([nil, 1.5, nil, 0.5, nil]), [1.5, 1.5, 1.5, 0.5, 0.5])
        XCTAssertNil(PDFPagePlaces.filled([nil, nil]))
        XCTAssertNil(PDFPagePlaces.filled([]))
    }

    func testAFirstPageFitsInsideItsTile() {
        XCTAssertEqual(PDFPagePlaces.widthInside(width: 312, height: 216, aspect: 1.5), 144)
        XCTAssertEqual(PDFPagePlaces.widthInside(width: 312, height: 216, aspect: 0.5), 312)
        XCTAssertEqual(PDFPagePlaces.widthInside(width: 312, height: 216, aspect: 0), 312)
        XCTAssertEqual(PDFPagePlaces.widthInside(width: 312, height: 216, aspect: 1_000), 1)
    }

    func testAVeryLongPageIsDrawnNarrower() {
        XCTAssertEqual(PDFPagePlaces.drawnWidth(1_500, aspect: 1.414), 1_500)
        XCTAssertEqual(PDFPagePlaces.drawnWidth(4_096, aspect: 1.65), 4_096)
        XCTAssertEqual(PDFPagePlaces.drawnWidth(1_500, aspect: 25), 328)
        XCTAssertEqual(PDFPagePlaces.drawnWidth(1_500, aspect: 100_000), 1)
        XCTAssertEqual(PDFPagePlaces.drawnWidth(800, aspect: 0), 800)
    }

    func testTheEndOfTheDocumentAndBeyondStayInRange() {
        let places = PDFPagePlaces(aspects: Array(repeating: 1, count: 3), width: 100)
        XCTAssertEqual(places.shown(from: 200, height: 500), 0..<3)
        XCTAssertEqual(places.shown(from: 9_000, height: 500, beside: 0), 2..<3)
        XCTAssertEqual(PDFPagePlaces(aspects: [], width: 100).shown(from: 0, height: 500), 0..<0)
    }
}
