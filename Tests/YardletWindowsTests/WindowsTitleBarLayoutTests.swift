import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsTitleBarLayoutTests: XCTestCase {
    func testTheRightInsetIsReadInViewPixels() {
        XCTAssertEqual(TitleBarLayout.trailing(rightInset: 138, scale: 1.5), 92)
        XCTAssertEqual(TitleBarLayout.trailing(rightInset: 138, scale: 1), 138)
        XCTAssertEqual(TitleBarLayout.trailing(rightInset: 138, scale: 0.5), 138, "a scale under 1 reads as 1, as before")
        XCTAssertEqual(TitleBarLayout.trailing(rightInset: 0, scale: 2), 0)
    }

    func testValuesXAMLWouldRefuseAreNotTaken() {
        XCTAssertNil(TitleBarLayout.trailing(rightInset: -1, scale: 1.5), "a negative inset")
        XCTAssertNil(TitleBarLayout.trailing(rightInset: 138, scale: .nan), "a scale that is not a number")
        XCTAssertNil(TitleBarLayout.trailing(rightInset: 138, scale: .infinity))
        XCTAssertNil(TitleBarLayout.trailing(rightInset: 138, scale: 0))
        XCTAssertNil(TitleBarLayout.trailing(rightInset: 138, scale: -1.25))
        XCTAssertNil(TitleBarLayout.trailing(rightInset: Int32.max, scale: 1), "a minimized window's out-of-range inset")
        XCTAssertNil(TitleBarLayout.edge(.nan))
        XCTAssertNil(TitleBarLayout.edge(-0.5))
    }

    func testTheRowOfTabsIsNoHigherThanItsTabsAndSmallWindowButtonsNeed() {
        XCTAssertEqual(TitleBarRow().height, 48)
        XCTAssertEqual(TitleBarRow(tabHeight: 30).height, 36)
        XCTAssertTrue(TitleBarRow().holdsTallButtons(zoom: 1))
        XCTAssertFalse(TitleBarRow().holdsTallButtons(zoom: 0.9))
        XCTAssertFalse(TitleBarRow(tabHeight: 30).holdsTallButtons(zoom: 1))
        XCTAssertTrue(TitleBarRow(tabHeight: 30).holdsTallButtons(zoom: 1.25))
    }

    func testTheTitleBarShowsTwoLinesOnlyWhereBothFit() {
        let plain = TitleBarRow()
        XCTAssertEqual([1, 1.25, 1.5, 2, 2.25].map { plain.holdsTwoLines(WindowsTextScale(factor: $0)) },
                       [true, true, true, false, false])
        let withTabs = [1, 1.25, 1.5, 2, 2.25].map { factor in
            let scale = WindowsTextScale(factor: factor)
            return TitleBarRow(tabHeight: scale.height(30, holding: 13)).holdsTwoLines(scale)
        }
        XCTAssertEqual(withTabs, [true, true, false, false, false])
    }

    func testAZoomedWindowLeavesTheCaptionButtonsTheirRoom() {
        var layout = TitleBarLayout()
        XCTAssertTrue(layout.take(rightInset: 180, scale: 1.5, zoom: 1.25))
        XCTAssertEqual(layout.trailing, 96)
        XCTAssertFalse(layout.take(rightInset: 180, scale: 1.5, zoom: 0))
        XCTAssertEqual(layout.trailing, 96)
    }

    func testAZoomedWindowIsLaidOutInWhatItsScaleLeaves() {
        XCTAssertEqual(ScaledLength.margin(1000, at: 1), 0)
        XCTAssertEqual(ScaledLength.margin(1000, at: 1.25), 200, "laid out 800 wide and drawn 1000 wide")
        XCTAssertEqual(ScaledLength.margin(1000, at: 0.8), -250, "laid out 1250 wide and drawn 1000 wide")
        XCTAssertEqual(ScaledLength.margin(1000, at: 1.1), 90, "rounded so that no gap is left at the edge")
        XCTAssertEqual(ScaledLength.margin(0, at: 1.5), 0)
        XCTAssertEqual(ScaledLength.margin(.nan, at: 1.5), 0)
        XCTAssertEqual(ScaledLength.inside(1000, at: 1.25), 800)
        XCTAssertEqual(ScaledLength.inside(1000, at: 1.1), 910)
        XCTAssertEqual(ScaledLength.inside(1000, at: 1), 1000)
    }

    func testAFlyoutIsZoomedOnlyAsFarAsItsWidestAllows() {
        for width in [96.0, 240, 420, 900] { XCTAssertEqual(ScaledLength.flyoutScale(1, width: width), 1) }
        XCTAssertEqual(ScaledLength.flyoutScale(1.5, width: 240), 1.5)
        XCTAssertEqual(ScaledLength.flyoutScale(2, width: 240), 1.75, "as wide as the widest flyout")
        XCTAssertEqual(ScaledLength.flyoutScale(1.5, width: 420), 1)
        XCTAssertEqual(ScaledLength.flyoutScale(1.5, width: 900), 1, "never smaller because it can't grow")
        XCTAssertEqual(ScaledLength.flyoutScale(0.8, width: 420), 0.8)
        for (scale, width) in [(1.5, 0), (0.8, .nan), (0, 240), (.infinity, 240)] as [(Double, Double)] {
            XCTAssertEqual(ScaledLength.flyoutScale(scale, width: width), 1)
        }
    }

    func testAnInvalidReadingKeepsTheLastValidLayout() {
        var layout = TitleBarLayout()
        XCTAssertTrue(layout.take(rightInset: 138, scale: 1.5))
        XCTAssertTrue(layout.take(leading: 228))
        let valid = layout
        XCTAssertFalse(layout.take(rightInset: -32000, scale: 1.5))
        XCTAssertFalse(layout.take(rightInset: 138, scale: .nan))
        XCTAssertFalse(layout.take(leading: .nan))
        XCTAssertFalse(layout.take(leading: -12))
        XCTAssertEqual(layout, valid)
        XCTAssertEqual(layout.trailing, 92)
        XCTAssertEqual(layout.leading, 228)
    }

    func testTheSameReadingLeavesTheLayoutEqualSoItIsNotSetAgain() {
        var layout = TitleBarLayout()
        layout.take(rightInset: 138, scale: 1.5)
        let applied = layout
        XCTAssertTrue(layout.take(rightInset: 138, scale: 1.5))
        XCTAssertEqual(layout, applied)
        XCTAssertTrue(layout.take(rightInset: 0, scale: 1.5))
        XCTAssertNotEqual(layout, applied)
        XCTAssertTrue(layout.take(rightInset: 138, scale: 1.5))
        XCTAssertEqual(layout, applied, "a reading that failed to apply is tried again with the same value")
    }

    func testTheTitleBarKeepsTheSidebarButtonWhenTheSidebarIsHidden() {
        var place = SidebarTitlePlace(sidebarWidth: 300)
        XCTAssertEqual(place.width, 300)
        XCTAssertTrue(place.showsToggle && place.showsBell && place.showsNewTask)
        XCTAssertEqual(place.brandLeading, 44)
        XCTAssertEqual(place.brandWidth, 300 - 44 - 79)
        place.isShown = false
        XCTAssertEqual(place.width, 154)
        XCTAssertTrue(place.showsToggle && place.showsNewTask)
        XCTAssertFalse(place.showsBell)
        XCTAssertEqual(place.brandWidth, 154 - 44 - 43)
        place.namesHost = true
        XCTAssertEqual(place.width, DesktopSidebarWidth.standard, "a host window keeps room for the computer's name")
    }

    func testAWindowWithoutASidebarHasNoSidebarButtons() {
        let place = SidebarTitlePlace(sidebarWidth: 300, isShown: false, isOffered: false)
        XCTAssertFalse(place.showsToggle || place.showsBell || place.showsNewTask)
        XCTAssertEqual(place.brandLeading, 16)
        XCTAssertEqual(place.brandWidth, DesktopSidebarWidth.standard - 28)
        XCTAssertEqual(SidebarTitlePlace(sidebarWidth: .nan).width, DesktopSidebarWidth.standard)
        XCTAssertFalse(SidebarTitlePlace(offersNewTask: false).showsNewTask)
    }

    private struct Refusal: Error {}

    private static func layout(trailing inset: Int32) -> TitleBarLayout {
        var layout = TitleBarLayout()
        layout.take(rightInset: inset, scale: 1)
        return layout
    }

    @MainActor
    func testARefusedPaddingKeepsTheAppliedOneAndIsTriedAgain() {
        var refusals = 1
        var set: [TitleBarLayout] = []
        var logged: [String] = []
        let applier = TitleBarPaddingApplier(set: { layout in
            if refusals > 0 {
                refusals -= 1
                throw Refusal()
            }
            set.append(layout)
        }, log: { logged.append($0) })
        let first = Self.layout(trailing: 92)
        applier.apply(first)
        XCTAssertNil(applier.applied, "a refusal leaves nothing marked as applied")
        XCTAssertEqual(logged.count, 1)
        applier.apply(first)
        XCTAssertEqual(applier.applied, first, "the same padding is tried again on the next pass and taken")
        XCTAssertEqual(set, [first])
        applier.apply(first)
        XCTAssertEqual(applier.attempts, 2, "once applied, the same padding is not set again")
    }

    @MainActor
    func testARefusalKeepsTheLastAppliedPaddingAndLogsOnce() {
        var refusing = false
        var logged: [String] = []
        let applier = TitleBarPaddingApplier(set: { _ in if refusing { throw Refusal() } }, log: { logged.append($0) })
        let first = Self.layout(trailing: 92), second = Self.layout(trailing: 100)
        applier.apply(first)
        refusing = true
        for _ in 0..<5 { applier.apply(second) }
        XCTAssertEqual(applier.applied, first)
        XCTAssertEqual(logged.count, 1, "a padding refused again and again is logged once")
        XCTAssertEqual(applier.attempts, 6)
        refusing = false
        applier.apply(second)
        XCTAssertEqual(applier.applied, second)
    }

    @MainActor
    func testApplyingFromInsideASetIsIgnored() {
        var applier: TitleBarPaddingApplier!
        var calls = 0
        applier = TitleBarPaddingApplier(set: { _ in
            calls += 1
            applier.apply(Self.layout(trailing: 7))
        }, log: { _ in })
        applier.apply(Self.layout(trailing: 92))
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(applier.applied, Self.layout(trailing: 92))
    }

    func testDisplayScaleAndPixels() {
        XCTAssertEqual(DisplayScale.atLeastOne(1.5), 1.5)
        XCTAssertEqual(DisplayScale.atLeastOne(0.75), 1)
        XCTAssertEqual(DisplayScale.atLeastOne(.nan), 1)
        XCTAssertEqual(DisplayScale.atLeastOne(0), 1)
        XCTAssertNil(DisplayScale.usable(.nan))
        XCTAssertEqual(DisplayScale.pixel(12.0), 12)
        XCTAssertNil(DisplayScale.pixel(.nan))
        XCTAssertNil(DisplayScale.pixel(Double(Int32.max) * 2))
    }
}
