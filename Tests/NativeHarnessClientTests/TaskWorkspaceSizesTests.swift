import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class TaskWorkspaceSizesTests: XCTestCase {
    private func repository() -> UserDefaultsTaskWorkspaceRepository {
        let suite = testDefaultsSuite("Yardlet.workspace-sizes-test")
        let defaults = UserDefaults(suiteName: suite)!
        return UserDefaultsTaskWorkspaceRepository(defaults: defaults)
    }

    func testAWidthDraggedInOneTaskIsTheWidthTheNextTaskOpensAt() {
        let repository = repository()
        let store = TaskWorkspaceStore(repository: repository)
        let dragged = store.state(for: UUID())
        dragged.layout.panelWidth = 560
        dragged.layout.terminalHeight = 300
        let next = store.state(for: UUID())
        XCTAssertEqual(next.layout, .init(panelWidth: 560, terminalHeight: 300, isExpanded: false))
        XCTAssertNil(repository.loadSizes(), "the shared sizes are saved with the other preferences, not on every drag")
        store.persistNow()
        XCTAssertEqual(repository.loadSizes(), .init(panelWidth: 560, terminalHeight: 300))
        let restarted = TaskWorkspaceStore(repository: repository)
        XCTAssertEqual(restarted.state(for: UUID()).layout.panelWidth, 560)
        XCTAssertEqual(restarted.state(for: UUID()).layout.terminalHeight, 300)
    }

    func testSizesSeedOnceFromATaskThatKeptItsOwn() {
        let repository = repository()
        let first = UUID(), second = UUID()
        repository.save(.init(layout: .init(panelWidth: 560, terminalHeight: 300)), for: first)
        repository.save(.init(layout: .init(panelWidth: 700, terminalHeight: 400, isExpanded: true)), for: second)
        let store = TaskWorkspaceStore(repository: repository)
        XCTAssertEqual(store.sizes.sizes, .init())
        XCTAssertEqual(store.state(for: first).layout.panelWidth, 560)
        XCTAssertEqual(store.state(for: second).layout, .init(panelWidth: 560, terminalHeight: 300, isExpanded: true))
        store.persistNow()
        XCTAssertEqual(repository.loadSizes(), .init(panelWidth: 560, terminalHeight: 300))

        let restarted = TaskWorkspaceStore(repository: repository)
        XCTAssertEqual(restarted.state(for: second).layout.panelWidth, 560)
        XCTAssertEqual(restarted.state(for: first).layout.panelWidth, 560)
    }

    func testATaskAtTheDefaultsLeavesSeedingToTheNextTask() {
        let repository = repository()
        let untouched = UUID(), resized = UUID()
        repository.save(.init(), for: untouched)
        repository.save(.init(layout: .init(panelWidth: 480)), for: resized)
        let store = TaskWorkspaceStore(repository: repository)
        XCTAssertEqual(store.state(for: untouched).layout.panelWidth, 420)
        XCTAssertEqual(store.state(for: resized).layout.panelWidth, 480)
        XCTAssertEqual(store.state(for: untouched).layout.panelWidth, 480)
    }

    func testSizesStayWithinTheLayoutsBoundsAndCorruptValuesTakeTheDefaults() {
        let store = TaskWorkspaceStore()
        let state = store.state(for: UUID())
        state.layout.panelWidth = 5000
        state.layout.terminalHeight = 10
        XCTAssertEqual(store.sizes.sizes, .init(panelWidth: 1600, terminalHeight: 160))
        state.layout.panelWidth = .nan
        XCTAssertEqual(store.sizes.sizes.panelWidth, 420)
        XCTAssertEqual(TaskWorkspaceSizeStore(.init(panelWidth: .infinity, terminalHeight: -10)).sizes,
                       .init(panelWidth: 420, terminalHeight: 160))
        XCTAssertEqual(TaskWorkspaceSizeStore(.init(terminalHeight: .nan, panelWidthRatio: 3)).sizes,
                       .init(terminalHeight: 280, panelWidthRatio: 1))
        XCTAssertNil(TaskWorkspaceSizeStore(.init(panelWidthRatio: .infinity)).sizes.panelWidthRatio)
    }

    func testATaskOnItsOwnKeepsItsSnapshotsSizes() {
        let state = TaskWorkspaceState(snapshot: .init(layout: .init(panelWidth: 360, terminalHeight: 200, isExpanded: true)))
        XCTAssertEqual(state.layout, .init(panelWidth: 360, terminalHeight: 200, isExpanded: true))
        XCTAssertEqual(state.snapshot.layout, state.layout)
    }

    func testTheViewMenuTogglesTheSidePanelWithTheCodexAppsKeyAndTheTerminalWithBothAppsKey() {
        XCTAssertEqual(MacShortcut.toggleSidePanel.defaultBinding().key, KeyEquivalent("b"))
        XCTAssertEqual(MacShortcut.toggleSidePanel.defaultBinding().modifiers, [.command, .option])
        XCTAssertEqual(MacShortcut.toggleTerminal.defaultBinding().key, KeyEquivalent("j"))
        XCTAssertEqual(MacShortcut.toggleTerminal.defaultBinding().modifiers, .command)
        XCTAssertEqual(TaskCommandTitle.sidePanel(isShown: false), L10n.string("Show side panel"))
        XCTAssertEqual(TaskCommandTitle.sidePanel(isShown: true), L10n.string("Hide side panel"))
        XCTAssertEqual(L10n.string("Show terminal", languageCode: "ko"), "터미널 보기")
        XCTAssertEqual(L10n.string("Hide terminal", languageCode: "ko"), "터미널 숨기기")
        XCTAssertEqual(L10n.string("Show side panel", languageCode: "ko"), "사이드 패널 보기")
    }
}
