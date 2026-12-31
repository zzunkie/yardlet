import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsFilePreviewTests: XCTestCase {
    func testAFilmIsNeverShownLargerThanItIs() {
        let small = FilePreviews.playerSize(of: ImagePixelSize(width: 320, height: 240), in: (900, 700))
        XCTAssertEqual(small.width, 320)
        XCTAssertEqual(small.height, 240)
    }

    func testAFilmShrinksIntoThePageWithItsShape() {
        let wide = FilePreviews.playerSize(of: ImagePixelSize(width: 1920, height: 1080), in: (512, 900))
        XCTAssertEqual(wide.width, 480, accuracy: 0.001)
        XCTAssertEqual(wide.height, 270, accuracy: 0.001)
        let tall = FilePreviews.playerSize(of: ImagePixelSize(width: 1080, height: 1920), in: (900, 512))
        XCTAssertEqual(tall.width, 270, accuracy: 0.001)
        XCTAssertEqual(tall.height, 480, accuracy: 0.001)
    }

    func testSoundHasOneLowPlayer() {
        let broad = FilePreviews.playerSize(of: nil, in: (900, 700))
        XCTAssertEqual(broad.width, 640)
        XCTAssertEqual(broad.height, 160)
        XCTAssertEqual(FilePreviews.playerSize(of: nil, in: (332, 700)).width, 300)
    }

    func testEachRowOfALongTableHasOnePlaceInASmallPart() {
        for (columns, size) in [(1, 100), (5, 24), (40, 3), (128, 1), (300, 1)] {
            XCTAssertEqual(FileTable.rowsInPart(columns: columns), size)
            let places = (0..<250).map { FileTable.place(of: $0, inPart: size) }
            XCTAssertEqual(places.enumerated().filter { $1.part * size + $1.row != $0 }.count, 0)
            XCTAssertEqual(places.map(\.part).max(), 249 / size)
            XCTAssertEqual(places.map(\.row).max(), size - 1)
        }
    }

    func testALongTableIsMadeAFewCellsAtATimeAndAShortOneAtOnce() {
        for columns in [1, 5, 20, 40, 128] {
            let rows = FileTable.rowSteps(columns: columns)
            XCTAssertLessThanOrEqual(rows.atOnce * columns, 300)
            XCTAssertGreaterThanOrEqual(rows.atOnce, 1)
            var steps = ConnectorRowSteps(step: rows.step, atOnce: rows.atOnce), made = [steps.shown(of: 5_000)]
            while steps.isGrowing(to: 5_000) {
                steps.grow()
                made.append(steps.shown(of: 5_000))
            }
            XCTAssertEqual(made.last, rows.step)
            XCTAssertTrue(zip(made, made.dropFirst()).allSatisfy { $1 - $0 <= rows.atOnce })
            XCTAssertEqual(steps.next(of: 5_000), rows.step)
            XCTAssertEqual(steps.next(of: rows.step + 3), 3)
            XCTAssertEqual(steps.next(of: rows.step), 0)
        }
        let everyday = ConnectorRowSteps(step: FileTable.rowSteps(columns: 5).step, atOnce: FileTable.rowSteps(columns: 5).atOnce)
        XCTAssertEqual(everyday.shown(of: 40), 40)
        XCTAssertFalse(everyday.isGrowing(to: 40))
    }
}
