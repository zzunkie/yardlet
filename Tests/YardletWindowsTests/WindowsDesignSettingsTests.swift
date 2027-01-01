import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsDesignSettingsTests: XCTestCase {
    override func tearDown() {
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
        super.tearDown()
    }

    private func look() -> SettingsLook { SettingsLook(isDesign: NewDesign.shows(.settingsLook)) }

    func testTodaysSettingsKeepTheirNumbers() {
        let look = look()
        XCTAssertFalse(look.isDesign)
        XCTAssertEqual([look.list, look.listOutside, look.listRadius, look.listInset, look.listHead], [220, 0, 0, 12, 24])
        XCTAssertEqual([look.row, look.rowInset, look.rowRadius, look.iconWidth, look.iconGap, look.resultPadding],
                       [30, 8, 8, 18, 8, 8])
        XCTAssertEqual([look.accountInset, look.accountMark, look.accountMarkWidth, look.accountGap], [4, 26, 30, 2])
        XCTAssertEqual([look.search, look.searchRadius, look.headControl, look.headSearchRadius], [28, 6, 30, 8])
        XCTAssertEqual([look.header, look.pageInset, look.pageAbove, look.pageBelow], [0, 20, 20, 40])
        XCTAssertEqual([look.groupGap, look.groupRadius, look.titleLeading, look.rowPadding, look.leastRow, look.controlGap],
                       [24, 12, 0, 12, 0, 36])
        XCTAssertEqual([look.partGap(16), look.radius(10)], [16, 10])
        XCTAssertNil(look.roomForNote(WindowsTextScale()))
        XCTAssertFalse(look.showsHeader(hasHead: false, isListAbove: false))
        XCTAssertTrue(look.showsHeader(hasHead: true, isListAbove: true))
    }

    func testTheDesignsSettingsHaveItsListHeaderAndGroups() {
        NewDesign.isOn = true
        NewDesign.parts = [.settingsLook]
        let look = look()
        XCTAssertTrue(look.isDesign)
        XCTAssertEqual([look.list, look.row, look.rowRadius, look.header, look.pageInset], [212, 32, 10, 54, 26])
        XCTAssertEqual(look.listOutside + look.listHead, look.header, "the list's head and the page's stand in one line")
        XCTAssertEqual([look.groupRadius, look.groupGap, look.rowPadding, look.leastRow], [14, 26, 11, 48])
        XCTAssertEqual([look.partGap(16), look.radius(10)], [26, 14])
        XCTAssertTrue(look.showsHeader(hasHead: false, isListAbove: false))
        XCTAssertFalse(look.showsHeader(hasHead: false, isListAbove: true), "a low page scrolls its title away")
    }

    func testARowKeepsRoomForOneNoteAndMoreOfItForLargerText() throws {
        let look = SettingsLook(isDesign: true)
        let today = try XCTUnwrap(look.roomForNote(WindowsTextScale()))
        XCTAssertEqual(today, 36)
        XCTAssertGreaterThan(try XCTUnwrap(look.roomForNote(WindowsTextScale(factor: 2))), today * 1.5)
    }

    func testSwatchesFillTheirRoomBetweenTheirTwoWidths() {
        for width in stride(from: 90.0, through: 860, by: 10) {
            let room = ThemeSwatchRoom(width: width, count: 14, scale: WindowsTextScale())
            XCTAssertTrue((76...96).contains(room.width), "\(room.width) at \(width)")
            XCTAssertLessThanOrEqual(Double(room.columns) * (room.width + ThemeSwatchRoom.gap) - ThemeSwatchRoom.gap, width)
        }
        XCTAssertEqual(ThemeSwatchRoom(width: 808, count: 14, scale: WindowsTextScale()).columns, 9)
        XCTAssertEqual(ThemeSwatchRoom(width: 808, count: 3, scale: WindowsTextScale()).columns, 3)
        XCTAssertLessThan(ThemeSwatchRoom(width: 808, count: 14, scale: WindowsTextScale(factor: 2)).columns, 9)
        XCTAssertEqual(ThemeSwatchRoom(width: 40, count: 14, scale: WindowsTextScale()).columns, 1)
    }

    func testOnlyTheSwatchOfWindowsAccentShowsWindowsAccent() {
        let system = WindowsThemeAccent.standard
        for mode in ThemeMode.allCases {
            XCTAssertEqual(YardletAccentPreference.windowsAccent.windowsSwatchPalette(in: mode, system: system).accent,
                           system[mode].rgb)
            for preset in YardletAccentPreference.allCases where preset != .windowsAccent {
                XCTAssertEqual(preset.windowsSwatchPalette(in: mode, system: system), preset.swatchPalette(in: mode))
            }
        }
    }
}
