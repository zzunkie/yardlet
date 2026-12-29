import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsListKeysTests: XCTestCase {
    private func row(_ x: Double, _ y: Double, width: Double = 100, height: Double = 32) -> CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    func testAnArrowGoesToTheNextLineAndStaysInItsColumn() {
        let held = row(0, 100)
        XCTAssertEqual(ListKeys.nearest(to: held, among: [row(0, 100), row(0, 134), row(0, 168)], down: true), 1)
        XCTAssertEqual(ListKeys.nearest(to: held, among: [row(0, 32), row(0, 66), row(0, 100)], down: false), 1)
        let cards = [row(0, 140), row(120, 140), row(0, 180), row(120, 180)]
        XCTAssertEqual(ListKeys.nearest(to: row(120, 100), among: cards, down: true), 1)
        XCTAssertEqual(ListKeys.nearest(to: held, among: cards, down: true), 0)
        XCTAssertEqual(ListKeys.nearest(to: held, among: [row(0, 145, height: 20), row(120, 139)], down: true), 0,
                       "a lower control of the same line")
    }

    func testAnArrowStaysInItsColumnOverAWiderGap() {
        let held = CGRect(x: 0, y: 100, width: 400, height: 32), own = CGRect(x: 0, y: 166, width: 380, height: 32)
        let other = CGRect(x: 440, y: 137, width: 400, height: 32), above = CGRect(x: 0, y: 34, width: 380, height: 32)
        XCTAssertEqual(ListKeys.nearestInColumn(to: held, among: [other, own], down: true), 1)
        XCTAssertEqual(ListKeys.nearestInColumn(to: held, among: [other.offsetBy(dx: 0, dy: -72), above], down: false), 1)
        XCTAssertEqual(ListKeys.nearestInColumn(to: held, among: [other], down: true), 0, "nothing more in its own column")
        XCTAssertNil(ListKeys.nearestInColumn(to: held, among: [above], down: true))
    }

    func testAnArrowFindsNothingBesideTheRowOrWithoutASize() {
        let held = row(0, 100)
        XCTAssertNil(ListKeys.nearest(to: held, among: [row(0, 100), row(120, 100)], down: true))
        XCTAssertNil(ListKeys.nearest(to: held, among: [row(0, 60)], down: true))
        XCTAssertNil(ListKeys.nearest(to: held, among: [row(0, 140, height: 0)], down: true))
        XCTAssertNil(ListKeys.nearest(to: held, among: [], down: false))
    }
}
