import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsTitleBarLookTests: XCTestCase {
    private let plain = TitleBarLook.plain, design = TitleBarLook.design

    override func tearDown() {
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
        super.tearDown()
    }

    func testTodaysTitleBarKeepsItsNumbers() {
        XCTAssertEqual(TitleBarLook.shown, plain)
        XCTAssertEqual([plain.bar, plain.belowTabs, plain.tabHeight, plain.tabLead, plain.tabInset, plain.tabCloseEnd],
                       [48, 36, 30, 9, 10, 5])
        XCTAssertEqual([plain.historyRoom, plain.panelTools, plain.titleSize, plain.archivedTitleAbove], [66, 124, 13, 9])
        let strip = SidePanelStripLook.shown
        XCTAssertEqual([strip.height, strip.inset, strip.trackPadding, strip.buttonRadius, strip.tabHeight, strip.tabRadius,
                        strip.tabSide, strip.tabGap], [40, 8, 0, 7, 28, 7, 8, 8])
    }

    func testTheDesignIsShownOnlyWithItsPart() {
        NewDesign.isOn = true
        XCTAssertEqual(TitleBarLook.shown, design)
        XCTAssertEqual(SidePanelStripLook.shown, .design)
        NewDesign.parts.remove(.titleBar)
        XCTAssertEqual(TitleBarLook.shown, plain)
        XCTAssertEqual(SidePanelStripLook.shown, .plain)
    }

    func testTheDesignsBarHasOneHeightWithAndWithoutTabs() {
        XCTAssertEqual(TitleBarRow(look: design).height, 48)
        for factor in [1, 1.5, 2, 2.25] {
            let tab = WindowsTextScale(factor: factor).height(design.tabHeight, holding: 13)
            let row = TitleBarRow(tabHeight: tab, look: design)
            XCTAssertEqual(row.height, 48, "\(factor)")
            XCTAssertTrue(row.holdsTallButtons(zoom: 1))
        }
        XCTAssertEqual(TitleBarRow(tabHeight: 60, look: design).height, 64, "a tab is never cut")
    }

    func testTheToolsAreAsWideAsTheirGroups() {
        XCTAssertEqual(TitleBarLook.groupWidth(tools: 2), design.historyWidth)
        XCTAssertEqual(design.historyRoom, 80)
        XCTAssertEqual(design.panelTools, 100 + 8 + 32)
        XCTAssertEqual(HeaderToolGroups.order, [.find, .terminal, .sidePanel, .rail])
        XCTAssertEqual(Set(HeaderToolGroups.order), Set(HeaderPanelButtons.Kind.allCases))
    }

    func testTheHeaderFoldsWithTheSameRoomForItsWords() {
        XCTAssertTrue(HeaderPanelButtons.folds(377, tools: design.panelTools))
        XCTAssertFalse(HeaderPanelButtons.folds(378, tools: design.panelTools))
        XCTAssertFalse(HeaderPanelButtons.folds(362))
    }

    func testOnlyTheChosenTabShowsACloseButtonInTheDesign() {
        func shows(_ look: TitleBarLook, isPinned: Bool = false, isSelected: Bool = false, isHovering: Bool = false) -> Bool {
            look.showsClose(isPinned: isPinned, showsTitle: true, isSelected: isSelected, isHovering: isHovering)
        }
        XCTAssertTrue(shows(plain, isHovering: true))
        XCTAssertFalse(shows(design, isHovering: true))
        for look in [plain, design] {
            XCTAssertTrue(shows(look, isSelected: true))
            XCTAssertFalse(shows(look, isPinned: true, isSelected: true))
            XCTAssertFalse(look.showsClose(isPinned: false, showsTitle: false, isSelected: true, isHovering: true))
        }
    }

    func testTheHeaderTakesTwoLinesOnlyWhereBothFit() {
        func stacks(_ height: Double, _ factor: Double, isCompact: Bool = false) -> Bool {
            design.stacksTitle(in: height, scale: WindowsTextScale(factor: factor), isCompact: isCompact)
        }
        XCTAssertEqual([1, 1.25, 1.5, 2].map { stacks(design.bar, $0) }, [true, true, false, false])
        XCTAssertEqual([1, 1.25, 1.5, 2].map { stacks(design.belowTabs, $0) }, [true, true, false, false])
        XCTAssertFalse(stacks(design.bar, 1, isCompact: true))
        XCTAssertFalse(plain.stacksTitle(in: 100, scale: WindowsTextScale(factor: 1), isCompact: false))
    }

    func testTheSidebarsToolsStandAtItsEndAndTwoStayWhenItIsHidden() {
        var place = SidebarTitlePlace(sidebarWidth: 300, isDesign: true, hasActivityTab: false)
        XCTAssertTrue(place.showsSearch && place.showsBell && place.showsNewTask && place.showsToggle)
        XCTAssertEqual(place.brandLeading, 16)
        XCTAssertEqual(place.brandWidth, 143, "300 less 16 before, 8 between, 126 of tools and 7 after")
        place.hasActivityTab = true
        XCTAssertFalse(place.showsBell)
        XCTAssertEqual(place.brandWidth, 175, "the room of the bell is free")
        place.isShown = false
        XCTAssertEqual(place.width, 92)
        XCTAssertEqual(place.brandWidth, 0)
        XCTAssertTrue(place.showsToggle && place.showsNewTask)
        XCTAssertFalse(place.showsSearch)
        place.namesHost = true
        XCTAssertEqual(place.brandLeading, 92)
        XCTAssertEqual(place.brandWidth, DesktopSidebarWidth.standard - 92 - 12)
    }
}
