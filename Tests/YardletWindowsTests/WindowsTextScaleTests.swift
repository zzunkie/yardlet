import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsTextScaleTests: XCTestCase {
    func testTheStandardTextSizeChangesNothing() {
        let scale = WindowsTextScale()
        for points in [7.5, 9, 11.5, 12, 13, 15, 20, 28] {
            XCTAssertEqual(scale.size(points), points)
            XCTAssertEqual(scale.ratio(points), 1)
            XCTAssertEqual(scale.height(1, holding: points), 1)
        }
    }

    func testSmallWordsGrowMoreThanLargeOnes() {
        let scale = WindowsTextScale(factor: 2.25)
        XCTAssertEqual(scale.size(12), 26.056, accuracy: 0.001)
        XCTAssertGreaterThan(scale.ratio(11), scale.ratio(15))
        XCTAssertEqual(scale.size(1_000), 1_000)
        XCTAssertEqual(scale.size(0), 0)
    }

    func testADialogIsNeverWiderThanItsWindow() {
        XCTAssertEqual(DesktopDialogWidth.fitting(540, windowWidth: 1_200), 540)
        XCTAssertEqual(DesktopDialogWidth.fitting(540, windowWidth: 480), 384)
        XCTAssertEqual(DesktopDialogWidth.fitting(540, windowWidth: 300), 280)
        XCTAssertEqual(DesktopDialogWidth.fitting(540, windowWidth: 0), 540)
    }

    func testABoxGrowsOnlyWhenItsLineNeedsTheRoom() {
        XCTAssertEqual(WindowsTextScale(factor: 1.1).height(30, holding: 13), 30)
        let height = WindowsTextScale(factor: 2.25).height(30, holding: 13)
        XCTAssertEqual(height, 40)
        XCTAssertLessThan(height, 48)
    }
}
