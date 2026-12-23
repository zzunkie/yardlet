import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsSidePanelTests: XCTestCase {
    private func layout(_ area: Double, _ preferences: TaskWorkspacePreferences = .init(), keepsRail: Bool = false) -> TaskSidePanelLayout {
        TaskSidePanelLayout(area: area, height: 945, preferences: preferences, keepsRail: keepsRail)
    }

    func testAWideAreaHasTheMacsWidth() {
        XCTAssertEqual(layout(1271).panel, 705)
        XCTAssertEqual(layout(1271, keepsRail: true).panel, 425)
        XCTAssertTrue(layout(1271).isResizable)
        var dragged = TaskWorkspacePreferences()
        dragged.panelWidthRatio = 0.5
        XCTAssertEqual(layout(1271, dragged).panel, 320 + 385 / 2)
    }

    func testANarrowAreaKeepsTheLeastPanelThenOnlyThePanel() {
        var dragged = TaskWorkspacePreferences()
        dragged.panelWidthRatio = 1
        XCTAssertEqual(layout(800, dragged).panel, 320)
        XCTAssertFalse(layout(800).isResizable)
        XCTAssertTrue(layout(800).conversationShown)
        XCTAssertEqual(layout(600).panel, 600)
        XCTAssertFalse(layout(600).conversationShown)
    }
}
