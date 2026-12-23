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

    private typealias Tabs = TaskSurfaceNavigationProjection

    func testEveryTabTheTaskKeepsHasItsPlaceInThePanel() {
        let page = Tabs.browserTabID(UUID())
        XCTAssertNil(TaskSidePanel.Mode(tab: nil))
        XCTAssertNil(TaskSidePanel.Mode(tab: Tabs.taskTabID(UUID())))
        XCTAssertNil(TaskSidePanel.Mode(tab: TaskPanelDetail.surfaceID))
        XCTAssertEqual(TaskSidePanel.Mode(tab: "diff"), .review)
        XCTAssertEqual(TaskSidePanel.Mode(tab: "files"), .files)
        XCTAssertEqual(TaskSidePanel.Mode(tab: page), .browser)
        XCTAssertEqual(TaskSidePanel.Mode(tab: Tabs.fileTabID("Sources/App.swift")), .file("Sources/App.swift"))
        XCTAssertEqual(TaskSidePanel.Mode(tab: TaskSidePanel.Mode.sideChatTab), .sideChat)
        XCTAssertEqual(TaskSidePanel.Mode(tab: Tabs.launcherID), .launcher)
    }

    func testThePanelOpensAgainWithTheLastTabItCanShow() {
        let page = Tabs.browserTabID(UUID())
        let panels = Tabs.hidingTrailing(Tabs.showing(page, in: Tabs.showing("files", in: Tabs.showing("diff", in: .init()))))
        XCTAssertEqual(TaskSidePanel.reopenedTab(in: panels) { _ in true }, page)
        XCTAssertEqual(TaskSidePanel.reopenedTab(in: panels) { $0 != page }, "files")
        XCTAssertEqual(TaskSidePanel.reopenedTab(in: panels) { _ in false }, Tabs.launcherID)
    }

    @MainActor
    func testClosingTheSideChatEndsItAndHidingKeepsIt() {
        let workspaces = TaskWorkspaceStore(), task = UUID(), page = Tabs.browserTabID(UUID())
        var ended: [UUID] = []
        workspaces.onSideChatClose = { ended.append($0) }
        let state = workspaces.state(for: task)
        state.setPanels(Tabs.showing(TaskSidePanel.Mode.sideChatTab, in: Tabs.showing(page, in: state.panels)))
        state.setPanels(Tabs.hidingTrailing(state.panels))
        XCTAssertEqual(ended, [])
        XCTAssertEqual(state.panels.trailingTabs, [page, TaskSidePanel.Mode.sideChatTab])
        state.setPanels(Tabs.showing(TaskSidePanel.Mode.sideChatTab, in: state.panels))
        state.closeSidePanelTabs([TaskSidePanel.Mode.sideChatTab])
        XCTAssertEqual(ended, [task])
        XCTAssertEqual(state.panels.trailingSurfaceID, page)
        XCTAssertEqual(state.panels.trailingTabs, [page])
    }

    @MainActor
    func testOpenedFilesAreTabsWithTheirOwnPlace() throws {
        let folder = URL.temporaryDirectory.appending(path: "yardlet-panel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["a/notes.md", "b/notes.md"] {
            let file = folder.appending(path: name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("one".utf8).write(to: file)
        }
        let state = TaskWorkspaceStore().state(for: UUID())
        XCTAssertTrue(state.openFileTab(folder.appending(path: "a/notes.md"), in: folder))
        XCTAssertTrue(state.openFileTab(folder.appending(path: "b/notes.md"), in: folder))
        XCTAssertTrue(state.openFileTab(folder.appending(path: "a/notes.md"), in: folder))
        XCTAssertFalse(state.openFileTab(folder.appending(path: "a"), in: folder))
        XCTAssertEqual(state.panels.trailingTabs.count, 2)
        XCTAssertEqual(state.panels.trailingSurfaceID, state.panels.trailingTabs.first)
        let titles = state.panels.trailingTabs.map {
            TaskSidePanelTabs.tab($0, filePaths: state.openFilePaths, browserTabs: nil, simulator: nil,
                                  fileSymbol: { _ in "doc.text" })?.title
        }
        XCTAssertEqual(titles, ["a/notes.md", "b/notes.md"])
        let paths = state.openFilePaths
        XCTAssertFalse(state.fileTabs.reader(for: paths[0], in: folder) === state.fileTabs.reader(for: paths[1], in: folder))
        state.closeSidePanelTabs([Tabs.fileTabID(paths[0])])
        XCTAssertEqual(state.panels.trailingSurfaceID, Tabs.fileTabID(paths[1]))
    }

    func testTheNewTabPageLeadsWithReviewOnlyInARepository() {
        func names(_ offersReview: Bool?) -> [String] {
            TaskSidePanelTabs.choices(canOpenSideChat: true, offersReview: offersReview, offersSimulator: false,
                                      keys: { _ in nil }).map(\.id)
        }
        XCTAssertEqual(names(true), ["diff", "terminal", "browser", "files", "sideChat"])
        XCTAssertEqual(names(nil), names(true))
        XCTAssertEqual(names(false), ["files", "sideChat", "browser", "terminal"])
    }

    func testTabsShareTheRoomAndTheShownOneKeepsMore() {
        XCTAssertEqual(PanelTabMetrics.widths(natural: [100, 260], shown: 0, room: 400), [100, 200])
        let tight = PanelTabMetrics.widths(natural: Array(repeating: 180, count: 6), shown: 2, room: 420)
        XCTAssertEqual(tight[2], 120)
        XCTAssertEqual(tight[0], 60)
        XCTAssertLessThanOrEqual(tight.reduce(0, +), 420)
    }

    func testTheStripScrollsOnlyAsFarAsTheShownTabNeeds() {
        let widths: [CGFloat] = [32, 32, 32, 72]
        XCTAssertEqual(PanelTabMetrics.offset(revealing: 3, widths: widths, from: 0, room: 140), 40)
        XCTAssertEqual(PanelTabMetrics.offset(revealing: 0, widths: widths, from: 40, room: 140), 0)
        XCTAssertEqual(PanelTabMetrics.offset(revealing: 2, widths: widths, from: 40, room: 140), 40)
        XCTAssertEqual(PanelTabMetrics.offset(revealing: 1, widths: widths, from: 0, room: 400), 0)
    }
}
