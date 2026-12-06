import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowStructureTests: XCTestCase {

    func testTheDefaultWidthIsTheCodexAppsForTheAreaAndTheWindow() {
        XCTAssertEqual(SidePanelWidth.standard(areaWidth: 1271, windowHeight: 945, keepsRail: false), 705)
        XCTAssertEqual(SidePanelWidth.standard(areaWidth: 1700, windowHeight: 600, keepsRail: false), 960)
        XCTAssertEqual(SidePanelWidth.standard(areaWidth: 1039, windowHeight: 760, keepsRail: false), 473)
        XCTAssertEqual(SidePanelWidth.standard(areaWidth: 700, windowHeight: 560, keepsRail: false), 320)
    }

    func testTheDefaultLeavesTheRailItsRoomWhereThereIsAny() {
        XCTAssertEqual(SidePanelWidth.standard(areaWidth: 1271, windowHeight: 945, keepsRail: true), 425)
        let metrics = TaskWorkspaceMetrics.resolve(
            size: CGSize(width: 1271, height: 800), trailing: true, terminal: false,
            preferredWidth: SidePanelWidth.standard(areaWidth: 1271, windowHeight: 945, keepsRail: true),
            preferredHeight: 280, rail: true)
        XCTAssertTrue(metrics.showsRail, "the rail stays beside the conversation when the panel opens")
        XCTAssertEqual(metrics.chatWidth, 560)
        XCTAssertEqual(SidePanelWidth.standard(areaWidth: 1039, windowHeight: 760, keepsRail: true), 473)
    }

    func testADraggedWidthIsAShareThatFollowsTheArea() {
        let ratio = SidePanelWidth.ratio(width: 560, areaWidth: 1271)
        XCTAssertEqual(ratio, 240.0 / 385.0, accuracy: 1e-9)
        XCTAssertEqual(SidePanelWidth.width(ratio: ratio, areaWidth: 1271), 560, accuracy: 1e-9)
        XCTAssertEqual(SidePanelWidth.width(ratio: ratio, areaWidth: 1700), 320 + 814 * 240 / 385, accuracy: 1e-9)
        XCTAssertEqual(SidePanelWidth.ratio(width: 100, areaWidth: 1271), 0)
        XCTAssertEqual(SidePanelWidth.ratio(width: 5000, areaWidth: 1271), 1)
        XCTAssertEqual(SidePanelWidth.ratio(width: 400, areaWidth: 800), 0, "no room above the minimum")

        var preferences = TaskWorkspacePreferences()
        XCTAssertEqual(SidePanelWidth.resolve(preferences, areaWidth: 1271, windowHeight: 945, keepsRail: false), 705)
        preferences.panelWidth = 560
        XCTAssertEqual(SidePanelWidth.resolve(preferences, areaWidth: 1271, windowHeight: 945, keepsRail: false), 560)
        preferences.panelWidthRatio = 0.5
        XCTAssertEqual(SidePanelWidth.resolve(preferences, areaWidth: 1271, windowHeight: 945, keepsRail: false),
                       320 + 385 / 2)
    }

    func testDraggingAPanelPastHalfItsMinimumClosesIt() {
        XCTAssertEqual(TaskWorkspaceMetrics.sidePanelDrag(from: 500, by: 341, areaWidth: 1271), .close)
        XCTAssertEqual(TaskWorkspaceMetrics.sidePanelDrag(from: 500, by: 340, areaWidth: 1271), .size(320))
        XCTAssertEqual(TaskWorkspaceMetrics.sidePanelDrag(from: 500, by: -100, areaWidth: 1271), .size(600))
        XCTAssertEqual(TaskWorkspaceMetrics.sidePanelDrag(from: 500, by: -900, areaWidth: 1271), .size(705))

        XCTAssertEqual(TaskWorkspaceMetrics.terminalDrag(from: 280, by: 201, availableHeight: 700, trailing: false), .close)
        XCTAssertEqual(TaskWorkspaceMetrics.terminalDrag(from: 280, by: 200, availableHeight: 700, trailing: false), .size(160))
        XCTAssertEqual(TaskWorkspaceMetrics.terminalDrag(from: 280, by: -20, availableHeight: 700, trailing: false), .size(300))
    }

    private func repository() -> UserDefaultsTaskWorkspaceRepository {
        let suite = testDefaultsSuite("Yardlet.window-structure-test")
        let defaults = UserDefaults(suiteName: suite)!
        return UserDefaultsTaskWorkspaceRepository(defaults: defaults)
    }

    func testTheTerminalOpensAtTheCodexAppsHeightAndTheEarlierDefaultDoesNotSeed() {
        XCTAssertEqual(TaskWorkspaceSizes().terminalHeight, 280)
        let repository = repository()
        let earlier = UUID()
        repository.save(.init(layout: .init(panelWidth: 420, terminalHeight: 240)), for: earlier)
        let store = TaskWorkspaceStore(repository: repository)
        XCTAssertEqual(store.state(for: earlier).layout.terminalHeight, 280)
        XCTAssertEqual(store.sizes.sizes, .init())
    }

    func testTheShareIsSharedAndSaved() {
        let repository = repository()
        let store = TaskWorkspaceStore(repository: repository)
        store.state(for: UUID()).layout.panelWidthRatio = 0.25
        XCTAssertEqual(store.state(for: UUID()).layout.panelWidthRatio, 0.25)
        store.persistNow()
        XCTAssertEqual(repository.loadSizes()?.panelWidthRatio, 0.25)
        XCTAssertEqual(TaskWorkspaceStore(repository: repository).state(for: UUID()).layout.panelWidthRatio, 0.25)
    }

    func testAHeaderFoldsItsButtonsWhenItIsNarrow() {
        XCTAssertFalse(TaskHeaderFold.folds(headerWidth: 516))
        XCTAssertFalse(TaskHeaderFold.folds(headerWidth: 362))
        XCTAssertTrue(TaskHeaderFold.folds(headerWidth: 352))
        XCTAssertTrue(TaskHeaderFold.folds(headerWidth: 372, interfaceScale: 1.08))
    }

    private func readyStore() -> SplitStore {
        let store = SplitStore(repository: InMemorySplitRepository())
        store.adopt(selection: nil, knownSessionIDs: [], isFinal: true)
        return store
    }

    func testOpenInSplitViewPutsTheTaskRightOfTheFocusedPane() throws {
        let store = readyStore()
        let a = UUID(), b = UUID(), c = UUID()
        XCTAssertFalse(store.openInSplitView(a), "the new-task screen has no pane to put it beside")

        store.activate(.session(a))
        XCTAssertFalse(store.openInSplitView(a), "a task shown alone is in view already")
        XCTAssertTrue(store.openInSplitView(b))
        let split = try XCTUnwrap(store.activeSplit)
        XCTAssertEqual(split.sessionIDs, [a, b])
        XCTAssertEqual(split.focusedSessionID, b)

        store.focusPane(try XCTUnwrap(split.pane(hosting: a)).id)
        XCTAssertTrue(store.openInSplitView(c))
        XCTAssertEqual(store.activeSplit?.sessionIDs, [a, c, b])
        XCTAssertEqual(store.activeSplit?.focusedSessionID, c)
        XCTAssertEqual(store.tabs.count, 1)
    }

    func testOpenInSplitViewFocusesATaskTheSplitViewShowsAlready() throws {
        let store = readyStore()
        let a = UUID(), b = UUID()
        store.activate(.session(a))
        store.openInSplitView(b)
        XCTAssertTrue(store.openInSplitView(a))
        let split = try XCTUnwrap(store.activeSplit)
        XCTAssertEqual(split.panes.count, 2)
        XCTAssertEqual(split.sessionIDs, [a, b])
        XCTAssertEqual(split.focusedSessionID, a)

        store.split(.right, placing: b)
        XCTAssertEqual(store.activeSplit?.panes.count, 2, "Split right with a shown task only focuses it")
        XCTAssertEqual(store.activeSplit?.focusedSessionID, b)
    }

    func testTheMenuItemReadsLikeTheClaudeApps() {
        XCTAssertEqual(L10n.string("Open in Split View", languageCode: "en"), "Open in Split View")
        XCTAssertEqual(L10n.string("Open in Split View", languageCode: "ko"), "분할 화면에서 열기")
    }
}
