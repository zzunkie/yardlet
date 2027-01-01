import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsDesignPaletteTests: XCTestCase {
    override func tearDown() async throws {
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
    }

    private func task(date: Date? = Date()) -> CommandPaletteItem {
        CommandPaletteItem(id: "task", title: "Title", subtitle: "Place", systemName: "text.bubble", isTask: true, date: date,
                           action: {})
    }

    private let command = CommandPaletteItem(id: "command", title: "Help", subtitle: "About", systemName: "bell", keys: "F1",
                                             action: {})

    func testTodaysPaletteKeepsItsNumbersAndWords() {
        let look = CommandPaletteLook(isDesign: NewDesign.shows(.palette))
        XCTAssertFalse(look.isDesign)
        XCTAssertEqual([look.width, look.maximumHeight, look.side, look.above, look.radius], [520, 420, 12, 12, 12])
        XCTAssertEqual([look.search, look.searchText, look.searchSide, look.searchGap, look.searchIcon], [52, 15, 14, 8, 14])
        XCTAssertEqual([look.row, look.rowIcon, look.listInset, look.nothing], [36, 22, 8, 0])
        XCTAssertNil(look.listMaximumHeight)
        XCTAssertEqual(look.shadow, .raised)
        let rows = look.rows
        XCTAssertEqual([rows.inset, rows.headingGap, rows.firstHeadingGap, rows.headingBelow, rows.gap, rows.radius],
                       [12, 10, 2, 2, 2, 7])
        XCTAssertEqual(look.detail(of: task()), "Place")
        XCTAssertEqual(look.detail(of: command), "F1")
        XCTAssertNil(look.heading(of: command, after: nil))
        XCTAssertEqual(look.heading(of: task(), after: command), L10n.string("Tasks"))
    }

    func testTheDesignsPaletteHasItsPlaceItsHeadingsAndTheDayOfATask() {
        NewDesign.isOn = true
        NewDesign.parts = [.palette]
        let look = CommandPaletteLook(isDesign: NewDesign.shows(.palette))
        XCTAssertTrue(look.isDesign)
        XCTAssertEqual([look.width, look.side, look.above, look.radius, look.search, look.searchText, look.row],
                       [580, 16, 110, 20, 54, 16, 36])
        XCTAssertEqual(look.listMaximumHeight, 404)
        XCTAssertEqual(look.rows.radius, 12)
        XCTAssertEqual(look.shadow.soft, .init(light: 0.12, dark: 0.32, blur: 28, drop: 5))
        XCTAssertEqual(look.detail(of: task()), L10n.format("%@ · %@", "Place", L10n.string("Today")))
        XCTAssertEqual(look.detail(of: task(date: nil)), "Place")
        XCTAssertEqual(look.detail(of: command), "F1")
        XCTAssertEqual(look.heading(of: command, after: nil), L10n.string("Commands"))
        XCTAssertEqual(look.heading(of: task(), after: command), L10n.string("Tasks"))
        XCTAssertNil(look.heading(of: task(), after: task()))
    }
}
