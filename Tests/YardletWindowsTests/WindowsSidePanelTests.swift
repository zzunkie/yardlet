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

    func testThePanelShowsTheTabTheTaskHasInFront() {
        typealias Tabs = TaskSurfaceNavigationProjection
        let page = Tabs.browserTabID(UUID())
        XCTAssertNil(TaskSidePanel.Mode(shownIn: .init()))
        XCTAssertNil(TaskSidePanel.Mode(shownIn: Tabs.showing("diff", in: .init())))
        let browsing = Tabs.showing(page, in: .init())
        XCTAssertEqual(TaskSidePanel.Mode(shownIn: browsing), .browser)
        let chatting = Tabs.showing(TaskSidePanel.Mode.sideChatTab, in: browsing)
        XCTAssertEqual(TaskSidePanel.Mode(shownIn: chatting), .sideChat)
        XCTAssertNil(TaskSidePanel.Mode(shownIn: Tabs.hidingTrailing(chatting)))
        XCTAssertTrue(Tabs.hidingTrailing(chatting).trailingTabs.contains(TaskSidePanel.Mode.sideChatTab))
    }

    @MainActor
    func testClosingTheSideChatEndsItAndHidingKeepsIt() {
        typealias Tabs = TaskSurfaceNavigationProjection
        let workspaces = TaskWorkspaceStore(), task = UUID(), page = Tabs.browserTabID(UUID())
        var ended: [UUID] = []
        workspaces.onSideChatClose = { ended.append($0) }
        let state = workspaces.state(for: task)
        state.setPanels(Tabs.showing(TaskSidePanel.Mode.sideChatTab, in: Tabs.showing(page, in: state.panels)))
        state.setPanels(Tabs.hidingTrailing(state.panels))
        XCTAssertEqual(ended, [])
        state.setPanels(TaskSidePanel.Mode.closingSideChat(in: state.panels))
        XCTAssertEqual(ended, [task])
        XCTAssertNil(state.panels.trailingSurfaceID)
        XCTAssertEqual(state.panels.trailingTabs, [page])
    }
}
