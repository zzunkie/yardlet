import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsTrayMarkTests: XCTestCase {
    /// A dark tile with a light square in the middle and a transparent margin, as Yardlet's icon is laid out.
    private func icon(side: Int, tile: ClosedRange<Int>, mark: ClosedRange<Int>) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let index = (y * side + x) * 4
                if mark.contains(x), mark.contains(y) {
                    bytes[index] = 0xF0; bytes[index + 1] = 0xF0; bytes[index + 2] = 0xF0; bytes[index + 3] = 0xFF
                } else if tile.contains(x), tile.contains(y) {
                    bytes[index] = 0x40; bytes[index + 1] = 0x20; bytes[index + 2] = 0x10; bytes[index + 3] = 0xFF
                }
            }
        }
        return bytes
    }

    func testTheLightPartFillsTheSlotLessItsMargin() throws {
        let pixels = icon(side: 64, tile: 4...59, mark: 16...47)
        let mask = try XCTUnwrap(WindowsTrayMark.coverage(bgra: pixels, side: 64, target: 18))
        XCTAssertEqual(mask.count, 18 * 18)
        XCTAssertEqual(mask[0], 0, "the margin stays clear")
        XCTAssertEqual(mask[17 * 18 + 17], 0)
        XCTAssertEqual(mask[9 * 18 + 9], 255, "the mark is solid")
        XCTAssertEqual(mask[1 * 18 + 9], 255, "the mark reaches the margin, not the tile's edge")
    }

    func testTheDarkTileIsLeftOut() throws {
        let pixels = icon(side: 64, tile: 0...63, mark: 24...39)
        let mask = try XCTUnwrap(WindowsTrayMark.coverage(bgra: pixels, side: 64, target: 16))
        let solid = mask.filter { $0 == 255 }.count
        XCTAssertGreaterThan(solid, 12 * 12, "the small mark is scaled up to fill the slot")
    }

    func testAnIconWithNothingLightHasNoMark() {
        let pixels = icon(side: 32, tile: 0...31, mark: 40...41)
        XCTAssertNil(WindowsTrayMark.coverage(bgra: pixels, side: 32, target: 16))
        XCTAssertNil(WindowsTrayMark.coverage(bgra: [], side: 32, target: 16))
    }
}
