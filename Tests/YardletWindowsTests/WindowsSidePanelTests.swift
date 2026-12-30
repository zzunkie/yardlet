import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsSidePanelTests: XCTestCase {
    private func room(_ area: Double, _ preferences: TaskWorkspacePreferences = .init(), keepsRail: Bool = false) -> SidePanelRoom {
        SidePanelRoom(areaWidth: area, windowHeight: 945, preferences: preferences, keepsRail: keepsRail)
    }

    func testAWideAreaHasTheMacsWidth() {
        XCTAssertEqual(room(1271).panelWidth, 705)
        XCTAssertEqual(room(1271, keepsRail: true).panelWidth, 425)
        XCTAssertEqual(room(1271).placement, .beside)
        XCTAssertEqual(room(1271).conversationWidth, 560)
        var dragged = TaskWorkspacePreferences()
        dragged.panelWidthRatio = 0.5
        XCTAssertEqual(room(1271, dragged).panelWidth, 320 + 385 / 2)
    }

    func testANarrowAreaLaysThePanelOverTheConversation() {
        var dragged = TaskWorkspacePreferences()
        dragged.panelWidthRatio = 1
        let over = room(800, dragged)
        XCTAssertEqual(over.placement, .over)
        XCTAssertEqual(over.panelWidth, 320)
        XCTAssertEqual(over.inset, 8)
        XCTAssertEqual(over.conversationWidth, 560)
        XCTAssertEqual(over.conversationCover, 88)
        XCTAssertEqual(room(885).placement, .over)
        XCTAssertEqual(room(886).placement, .beside)
    }

    func testAVeryNarrowAreaLeavesAnEdgeOfTheConversationToGoBackTo() {
        let sheet = room(600)
        XCTAssertEqual(sheet.placement, .sheet)
        XCTAssertEqual(sheet.panelWidth, 544)
        XCTAssertEqual(sheet.conversationWidth, 600)
        XCTAssertEqual(sheet.conversationCover, 0)
    }

    func testAnExpandedPanelTakesTheConversationsRoom() {
        var expanded = TaskWorkspacePreferences()
        expanded.isExpanded = true
        XCTAssertEqual(room(1271, expanded).panelWidth, 1271)
        XCTAssertEqual(room(1271, expanded).placement, .inPlace)
        XCTAssertEqual(room(600, expanded).placement, .inPlace)
        XCTAssertEqual([SidePanelPlacement.beside, .over, .sheet, .inPlace].map(\.hidesConversation), [false, false, true, true])
    }

    private typealias Tabs = TaskSurfaceNavigationProjection

    func testEveryTabTheTaskKeepsHasItsPlaceInThePanel() {
        let page = Tabs.browserTabID(UUID()), task = UUID()
        XCTAssertNil(TaskSidePanel.Mode(tab: nil))
        XCTAssertEqual(TaskSidePanel.Mode(tab: Tabs.taskTabID(task)), .task(task))
        XCTAssertNil(TaskSidePanel.Mode(tab: TaskPanelDetail.surfaceID))
        XCTAssertEqual(TaskSidePanel.Mode(tab: "diff"), .review)
        XCTAssertEqual(TaskSidePanel.Mode(tab: "files"), .files)
        XCTAssertEqual(TaskSidePanel.Mode(tab: Tabs.terminalID), .terminal)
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
    func testAnOpenedAgentStaysWithItsTaskAndGivesBackTheTabItCovered() {
        let workspaces = TaskWorkspaceStore(), task = UUID()
        let state = workspaces.state(for: task)
        state.setPanels(Tabs.showing("files", in: state.panels))
        state.showSideDetail(.subtask(activityID: "a", title: "explorer"))
        XCTAssertEqual(workspaces.state(for: task).panels.trailingSurfaceID, TaskPanelDetail.surfaceID)
        XCTAssertEqual(workspaces.state(for: task).sideDetail, .subtask(activityID: "a", title: "explorer"))
        XCTAssertNil(workspaces.state(for: UUID()).sideDetail)

        let output = TaskPanelDetail.claudeTaskOutput(activityID: "b", title: "swift test")
        state.showSideDetail(.panel(output))
        XCTAssertEqual(state.sideDetail, .panel(output))
        state.showSideDetail(.subtask(activityID: "c", title: "reviewer"))
        XCTAssertEqual(state.sideDetail, .subtask(activityID: "c", title: "reviewer"))

        state.closePanelDetail()
        XCTAssertNil(state.sideDetail)
        XCTAssertEqual(state.panels.trailingSurfaceID, "files")
        XCTAssertEqual(state.panels.trailingTabs, ["files"])
    }

    @MainActor
    func testATabChosenOverAnOpenedAgentStaysWhenTheAgentIsForgotten() {
        let state = TaskWorkspaceStore().state(for: UUID())
        state.setPanels(Tabs.showing("files", in: state.panels))
        state.showSideDetail(.subtask(activityID: "a", title: "explorer"))
        state.setPanels(Tabs.showing("diff", in: state.panels))
        state.closePanelDetail()
        XCTAssertNil(state.sideDetail)
        XCTAssertEqual(state.panels.trailingSurfaceID, "diff")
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

    @MainActor
    func testABrowserTabIsNamedByItsOwnPageAndOpensTheNextBesideIt() throws {
        let workspace = TaskWorkspaceState()
        let first = try XCTUnwrap(workspace.openBrowserTab(address: "https://first.test/"))
        let second = try XCTUnwrap(workspace.openBrowserTab(address: "https://second.test/a"))
        func item(_ key: UUID) -> SidePanelStrip.Item? {
            BrowserTabCommands.item(TaskSurfaceNavigationProjection.browserTabID(key), isShown: key == second, in: workspace)
        }
        let shown = try XCTUnwrap(item(second))
        XCTAssertEqual(shown.tab.id, TaskSurfaceNavigationProjection.browserTabID(second))
        XCTAssertEqual(shown.page, .init(key: second, address: "https://second.test/a", isOpen: false))
        XCTAssertTrue(shown.isShown)
        XCTAssertEqual(item(first)?.page?.address, "https://first.test/")
        XCTAssertNil(BrowserTabCommands.item(second.uuidString, isShown: true, in: workspace))

        XCTAssertTrue(BrowserTabCommands.perform(.duplicate, on: first, in: workspace))
        let keys = TaskSurfaceNavigationProjection.browserKeys(in: workspace.panels)
        XCTAssertEqual(keys.count, 3)
        XCTAssertEqual([keys.first, keys.last], [first, second])
        XCTAssertEqual(keys.dropFirst().first.flatMap(item)?.page?.address, "https://first.test/")
        for _ in keys.count..<BrowserHostClient.maxTabsPerSession {
            XCTAssertTrue(BrowserTabCommands.perform(.newToTheRight, on: second, in: workspace))
        }
        XCTAssertFalse(BrowserTabCommands.perform(.newToTheRight, on: second, in: workspace))
        XCTAssertFalse(BrowserTabCommands.perform(.duplicate, on: second, in: workspace))
    }

    @MainActor
    func testTheOtherTasksAreOfferedButNotThePanelsOwn() {
        let tasks = (1...3).map { index in
            SessionRecord(harness: index == 2 ? .claudeCode : .codex, workspaceURL: URL(filePath: "C:/work/app"),
                          runtimeExecutableURL: URL(filePath: "C:/codex.exe"), title: "Task \(index)")
        }
        let offered = SidePanelTasks(record: { id in tasks.first { $0.id == id } }, choices: { tasks },
                                     projectName: { _ in "app" }, pane: { nil })
        let tabs = offered.tabs(besides: tasks[0].id)
        XCTAssertEqual(tabs.map(\.title), ["Task 2", "Task 3"])
        XCTAssertEqual(tabs.map(\.detail), ["app", "app"])
        XCTAssertEqual(tabs.map(\.harness), [.claudeCode, .codex])
        XCTAssertEqual(tabs.map { Tabs.taskID(inTab: $0.id) }, [tasks[1].id, tasks[2].id])
        XCTAssertEqual(offered.tabs(besides: UUID(), limit: 2).count, 2)
        XCTAssertEqual(SidePanelLauncherList.shown(tabs, query: " task 3 ").map(\.title), ["Task 3"])
    }

    func testATaskBesideAnotherUsesItsPanelOnlyInTheSameFolder() {
        func task(_ folder: String) -> SessionRecord {
            SessionRecord(harness: .codex, workspaceURL: URL(filePath: folder, directoryHint: .isDirectory),
                          runtimeExecutableURL: URL(filePath: "C:/codex.exe"), title: "")
        }
        let owner = task("C:/work/app")
        XCTAssertTrue(TaskSurfacePane.sharesPanel(owner, with: owner))
        XCTAssertTrue(TaskSurfacePane.sharesPanel(task("C:/work/app"), with: owner))
        XCTAssertTrue(TaskSurfacePane.sharesPanel(task("c:/Work/App/"), with: owner))
        XCTAssertFalse(TaskSurfacePane.sharesPanel(task("C:/work/other"), with: owner))
        XCTAssertFalse(TaskSurfacePane.sharesPanel(owner, with: nil))
    }

    @MainActor
    func testTheTabOfATaskThatIsGoneIsNotKeptOpen() {
        let task = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "C:/work/app"),
                                 runtimeExecutableURL: URL(filePath: "C:/codex.exe"), title: "Task")
        var isRestoring = false
        let tasks = SidePanelTasks(record: { $0 == task.id ? task : nil }, choices: { [] }, projectName: { _ in "" },
                                   pane: { nil }, isRestoring: { isRestoring })
        let gone = Tabs.taskTabID(UUID()), kept = Tabs.showing(Tabs.taskTabID(task.id), in: .init())
        XCTAssertNil(tasks.goneTab(in: .init()))
        XCTAssertNil(tasks.goneTab(in: kept))
        XCTAssertNil(tasks.goneTab(in: Tabs.showing("files", in: Tabs.showing(gone, in: kept))))
        XCTAssertEqual(tasks.goneTab(in: Tabs.showing(gone, in: kept)), gone)
        isRestoring = true
        XCTAssertNil(tasks.goneTab(in: Tabs.showing(gone, in: kept)))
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

    @MainActor
    func testClosingSeveralTabsLeavesTheNewTabPageAndAnOpenedAgent() {
        func closes(_ id: String, isClosable: Bool = true) -> Bool {
            var tab = WorkSurfaceTab(id: id, title: "Tab", systemName: "plus")
            tab.isClosable = isClosable
            return SidePanelStrip.Item(tab: tab).closesWithOthers
        }
        XCTAssertTrue(closes("files"))
        XCTAssertTrue(closes(Tabs.browserTabID(UUID())))
        XCTAssertFalse(closes("files", isClosable: false))
        XCTAssertFalse(closes(Tabs.launcherID))
        XCTAssertFalse(closes(TaskPanelDetail.surfaceID))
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

    func testATabTooNarrowForALetterOfItsNameShowsNone() {
        XCTAssertTrue(SidePanelTabView.holds(90, in: 90))
        XCTAssertTrue(SidePanelTabView.holds(90, in: 24))
        XCTAssertFalse(SidePanelTabView.holds(90, in: 7))
        XCTAssertTrue(SidePanelTabView.holds(12, in: 12))
    }

    func testTheButtonsOfABandGoBelowWordsThatWouldTakeThreeLines() {
        XCTAssertTrue(PanelBand.standsBelow(words: 330, buttons: 223, width: 420))
        XCTAssertFalse(PanelBand.standsBelow(words: 330, buttons: 223, width: 520))
        XCTAssertFalse(PanelBand.standsBelow(words: 90, buttons: 223, width: 420))
        XCTAssertTrue(PanelBand.standsBelow(words: 90, buttons: 223, width: 300))
        XCTAssertFalse(PanelBand.standsBelow(words: 200, buttons: 60, width: 300))
    }

    func testAFileIsKnownByItsPathAlsoWhenItIsListedTwice() {
        let keys = DiffFileList.keys(of: ["a", "b", "a"])
        XCTAssertEqual(Set(keys).count, 3)
        XCTAssertEqual(DiffFileList.keys(of: ["new", "a", "b", "a"]).suffix(3), keys[...])
    }
}
