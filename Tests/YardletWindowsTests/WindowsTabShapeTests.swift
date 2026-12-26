import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsTabShapeTests: XCTestCase {
    func testTheSelectedTabStandsOnTwoFeetBesideItsOwnWidth() throws {
        let points = WindowTabShape.points(width: 200)
        let first = try XCTUnwrap(points.first), last = try XCTUnwrap(points.last)
        XCTAssertEqual(first, CGPoint(x: 0.5, y: WindowTabShape.height))
        XCTAssertEqual(last, CGPoint(x: 200 + 2 * WindowTabShape.footRadius - 0.5, y: WindowTabShape.height))
        let sides = points.filter { $0.y < WindowTabShape.height - WindowTabShape.footRadius - 0.5 }
        XCTAssertEqual(sides.map(\.x).min() ?? 0, WindowTabShape.footRadius + 0.5, accuracy: 0.001)
        XCTAssertEqual(sides.map(\.x).max() ?? 0, WindowTabShape.footRadius + 199.5, accuracy: 0.001)
        XCTAssertEqual(points.map(\.y).min() ?? 0, 0.5, accuracy: 0.001)
    }

    func testATallerTabKeepsItsFeetOnTheLine() {
        let points = WindowTabShape.points(width: 200, height: 40)
        XCTAssertEqual(points.first?.y, 40)
        XCTAssertEqual(points.last?.y, 40)
        XCTAssertEqual(points.map(\.y).min() ?? 0, 0.5, accuracy: 0.001)
    }

    func testTheOutlineRunsFromLeftToRight() {
        for width in [WindowTabWidths.pinned, WindowTabWidths.shownFloor, WindowTabWidths.most, 4] {
            let across = WindowTabShape.points(width: width).map(\.x)
            XCTAssertTrue(across.allSatisfy(\.isFinite))
            XCTAssertEqual(zip(across, across.dropFirst()).filter { $1 < $0 - 0.001 }.count, 0, "\(width)")
        }
    }
}
