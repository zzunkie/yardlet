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

    func testAScaledDialogStaysInItsWindow() {
        func scale(_ scale: Double, _ width: Double, _ height: Double, in room: (Double, Double)) -> Double {
            ScaledLength.dialogScale(scale, width: width, height: height, roomWidth: room.0, roomHeight: room.1)
        }
        XCTAssertEqual(scale(1.5, 400, 300, in: (1_600, 900)), 1.5)
        XCTAssertEqual(scale(0.94, 400, 300, in: (1_600, 900)), 0.94)
        XCTAssertEqual(scale(1.5, 560, 200, in: (760, 900)), 1.3)
        XCTAssertEqual(scale(1.5, 400, 500, in: (1_600, 632)), 1.2)
        XCTAssertEqual(scale(1.5, 740, 600, in: (760, 620)), 1)
        XCTAssertEqual(scale(1.5, 0, 0, in: (760, 620)), 1)
        XCTAssertEqual(scale(.nan, 400, 300, in: (760, 620)), 1)
    }

    func testASignsCellGrowsOnlyWhenTheSignNeedsTheRoom() {
        for (side, points) in [(14.0, 10.0), (14, 11), (16, 12), (18, 13), (18, 9), (20, 11), (9, 8),
                               (12, 11), (13, 11), (15, 11), (16, 11), (18, 12), (20, 14), (20, 15), (22, 13)] {
            XCTAssertEqual(WindowsTextScale().room(side, holding: points), side)
            let scale = WindowsTextScale(factor: 2.25)
            XCTAssertEqual(scale.room(side, holding: points), scale.size(points))
        }
        XCTAssertEqual(WindowsTextScale(factor: 1.25).room(14, holding: 10), 14)
        XCTAssertEqual(WindowsTextScale(factor: 2.25).room(28, holding: 14), 28)
    }

    @MainActor
    func testTheThoughtPreviewHoldsThreeWholeLines() {
        let size = ConversationStyle.captionSize
        XCTAssertEqual(ConversationLiveNotes.previewHeight(WindowsTextScale()), 3 * ConversationStyle.proseLineHeight(size))
        for factor in [1.25, 1.5, 2, 2.25] {
            let scale = WindowsTextScale(factor: factor)
            XCTAssertGreaterThanOrEqual(ConversationLiveNotes.previewHeight(scale), 3 * scale.size(size) * 4 / 3)
        }
    }

    func testAColumnOfWordsGrowsUpToItsLimit() {
        let standard = WindowsTextScale(), large = WindowsTextScale(factor: 2.25)
        for width in [72.0, 96, 110, 130, 165, 190, 230] {
            XCTAssertEqual(standard.width(width, holding: 12), width)
            XCTAssertEqual(standard.width(width, holding: 12, atMost: 180), width)
        }
        XCTAssertEqual(large.width(100, holding: 12), 217)
        XCTAssertEqual(large.width(100, holding: 12, atMost: 180), 180)
        XCTAssertEqual(large.width(190, holding: 12, atMost: 180), 190)
    }

    func testABoxGrowsOnlyWhenItsLineNeedsTheRoom() {
        XCTAssertEqual(WindowsTextScale(factor: 1.1).height(30, holding: 13), 30)
        let height = WindowsTextScale(factor: 2.25).height(30, holding: 13)
        XCTAssertEqual(height, 40)
        XCTAssertLessThan(height, 48)
    }

    func testAFamilyLineTurnsBesideTheMiddleOfItsWords() {
        for (height, points) in [(30.0, 13.0), (42, 13), (28, 12)] {
            XCTAssertEqual(WindowsTextScale().height(height, holding: points, around: 0), height)
            XCTAssertEqual(WindowsTextScale(factor: 1.5).height(height, holding: points, around: 0), height)
        }
        XCTAssertEqual(WindowsTextScale(factor: 2.25).height(30, holding: 13, around: 0), 36)
    }

    func testAStepsCircleHoldsItsNumber() {
        XCTAssertEqual(WindowsTextScale().height(18, holding: 10, around: 2), 18)
        for factor in [1.25, 1.5, 2, 2.25] {
            let scale = WindowsTextScale(factor: factor)
            XCTAssertGreaterThanOrEqual(scale.height(18, holding: 10, around: 2), scale.size(10) * 4 / 3)
        }
    }

    @MainActor
    func testAPickerInSettingsIsAsHighAsTheSegments() {
        XCTAssertEqual(ChoiceSegments.height, 26)
        XCTAssertGreaterThan(ChoiceSegments.height, ComposerParts.controlHeight)
    }

    func testTheAgentsPillAndAHoverCardsLineHoldTheirWords() {
        XCTAssertEqual(WindowsTextScale().height(34, holding: 12, around: 10), 34)
        XCTAssertEqual(WindowsTextScale().height(20, holding: 13, around: 0), 20)
        for factor in [1.5, 2, 2.25] {
            let scale = WindowsTextScale(factor: factor)
            XCTAssertGreaterThanOrEqual(scale.height(34, holding: 12, around: 10), scale.size(12) * 4 / 3 + 10)
            XCTAssertGreaterThanOrEqual(scale.height(20, holding: 13, around: 0), scale.size(13) * 4 / 3)
        }
    }
}
