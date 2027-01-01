import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsSidebarPresenceTests: XCTestCase {
    override func setUp() async throws {
        NewDesign.isOn = true
        NewDesign.parts = Set(NewDesign.Part.allCases)
    }

    override func tearDown() async throws {
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
    }

    private func room(_ width: Double, sidebar: Double = 240, info: Bool = false,
                      panel: TaskWorkspacePreferences? = nil) -> NarrowWindowLayout.Room {
        let shown = DesktopSidebarWidth.fitting(sidebar, windowWidth: width)
        return SidebarRoomContent(wantsInfo: info, panel: panel)
            .room(windowWidth: width, windowHeight: 700, sidebarWidth: shown + 1)
    }

    private func switches(_ widths: [Double], sidebar: Double = 240, info: Bool, panel: TaskWorkspacePreferences?) -> [Bool] {
        var presence = SidebarPresence(followsRoom: true)
        return widths.map {
            presence.take(room($0, sidebar: sidebar, info: info, panel: panel))
            return presence.isShown
        }
    }

    func testAWindowDraggedAcrossTheBorderSwitchesTheSidebarOnce() {
        let wide = stride(from: 2400.0, through: 480, by: -1).map(\.self)
        for sidebar in [240.0, 380, 520] {
            for info in [false, true] {
                for panel in [nil, TaskWorkspacePreferences(), TaskWorkspacePreferences(panelWidthRatio: 0.5)] {
                    for widths in [wide, wide.reversed()] {
                        let shown = switches(widths, sidebar: sidebar, info: info, panel: panel)
                        let changes = zip(shown, shown.dropFirst()).count { $0 != $1 }
                        XCTAssertEqual(changes, 1, "\(sidebar), info \(info), panel \(panel != nil)")
                    }
                }
            }
        }
    }

    func testHidingForRoomIsNotTheChoiceOfThePerson() {
        var presence = SidebarPresence(followsRoom: true)
        presence.take(room(1000))
        XCTAssertTrue(presence.isShown)
        presence.take(room(760))
        XCTAssertFalse(presence.isShown)
        XCTAssertTrue(presence.isWanted)
        presence.take(room(1000))
        XCTAssertTrue(presence.isShown)
    }

    func testWhatThePersonOpensInANarrowWindowStaysUntilThereIsRoomOrTheyCloseIt() {
        var presence = SidebarPresence(followsRoom: true)
        presence.take(room(760))
        presence.toggle()
        XCTAssertTrue(presence.isShown)
        presence.take(room(780))
        XCTAssertTrue(presence.isShown)
        presence.take(room(1000))
        presence.take(room(760))
        XCTAssertFalse(presence.isShown)
        presence.reveal()
        XCTAssertTrue(presence.isShown)
        presence.toggle()
        XCTAssertFalse(presence.isShown)
        presence.take(room(1000))
        XCTAssertFalse(presence.isShown)
    }

    func testASidebarPulledWiderByHandStaysUnderTheHand() {
        var presence = SidebarPresence(followsRoom: true)
        presence.take(room(1100, info: true))
        XCTAssertTrue(presence.isShown)
        presence.take(room(1100, sidebar: 500, info: true))
        presence.resized()
        XCTAssertTrue(presence.isShown)
        presence.take(room(1100, info: true))
        presence.take(room(900, info: true))
        XCTAssertFalse(presence.isShown)
    }

    func testAWindowWithoutASizeChangesNothing() {
        var presence = SidebarPresence(followsRoom: true)
        XCTAssertTrue(presence.isShown)
        presence.take(room(760))
        presence.toggle()
        presence.take(NarrowWindowLayout.Room(windowWidth: 0, sidebarWidth: 241))
        presence.take(room(760))
        XCTAssertTrue(presence.isShown)
    }

    func testTodaysSidebarIsOnlyOpenedAndClosedByHand() {
        var presence = SidebarPresence(followsRoom: false)
        presence.take(room(500, info: true, panel: TaskWorkspacePreferences()))
        XCTAssertTrue(presence.isShown)
        presence.toggle()
        XCTAssertFalse(presence.isShown)
        presence.resized()
        XCTAssertFalse(presence.isShown)
        presence.reveal()
        XCTAssertTrue(presence.isShown)
    }
}
