import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsProjectRemovalTests: XCTestCase {
    func testEveryWindowLeavesTheTasksOfARemovedProject() {
        let windows = SplitWindows(repository: InMemorySplitRepository()), first = windows.front
        windows.restore(knownSessionIDs: [], fallbackSessionID: nil)
        let gone = UUID(), alsoGone = UUID(), kept = UUID(), other = UUID()
        first.activate(.session(gone))
        let second = windows.open(), third = windows.open()
        second.activate(.session(kept))
        second.split(.right, placing: alsoGone)
        let split = second.selection
        third.activate(.session(other))

        windows.leave([gone, alsoGone])
        XCTAssertEqual(first.selection, .home)
        XCTAssertEqual(second.selection, .home)
        XCTAssertFalse(second.tabs.contains(split))
        XCTAssertEqual(second.tabs, [.session(kept)], "what is left of the split view stays as a tab")
        XCTAssertEqual(first.tabs, [])
        XCTAssertEqual(third.selection, .session(other))
    }

    func testTasksOfAProjectShownAgainOpenAsBefore() {
        let windows = SplitWindows(repository: InMemorySplitRepository()), window = windows.front
        windows.restore(knownSessionIDs: [], fallbackSessionID: nil)
        let back = UUID(), beside = UUID(), kept = UUID()
        window.activate(.session(kept))
        window.openInNewTab(.session(beside))
        window.openInNewTab(.session(back))
        window.closeTab()
        window.activate(.session(kept))
        XCTAssertTrue(window.canReopenClosedTab)
        windows.leave([back, beside])
        XCTAssertEqual(window.selection, .session(kept), "a window that shows another task stays")
        XCTAssertEqual(window.tabs, [.session(kept)])
        XCTAssertFalse(window.canReopenClosedTab)

        window.openInNewTab(.session(back))
        XCTAssertEqual(window.selection, .session(back))
        window.combine(beside, with: back)
        XCTAssertEqual(window.activeSplit?.sessionIDs, [back, beside])
        if let split = window.activeSplit { window.dissolve(split.id) }
        let left = window.selection
        window.newTab()
        XCTAssertEqual(window.tabs, [.session(kept), left], "a task of a split view that ended keeps its tab")
    }

    func testAProjectCountsTheTasksThatEndedWithAResultToday() throws {
        let project = Project(name: "Site", primaryRoot: URL(filePath: "C:/work/site", directoryHint: .isDirectory))
        let now = Date.now
        func task(_ status: SessionStatus, _ completion: SessionCompletionState, daysAgo: Double = 0) -> SessionRecord {
            SessionRecord(harness: .codex, workspaceURL: project.primaryRoot, runtimeExecutableURL: URL(filePath: "C:/bin/agent.exe"),
                          title: "Task", status: status, updatedAt: now.addingTimeInterval(-daysAgo * 86_400),
                          completionState: completion, projectID: project.id)
        }
        let tasks = [task(.ready, .completed), task(.completed, .completed), task(.ready, .none), task(.ready, .interrupted),
                     task(.running, .completed), task(.failed, .failed), task(.ready, .completed, daysAgo: 2)]
        let summary = try XCTUnwrap(NewTaskHomeListsProjection.projectSummaries(
            groups: [WorkspaceGroup(workspaceURL: project.primaryRoot, sessions: tasks, project: project)], now: now).first)
        XCTAssertEqual(summary.finishedToday, 2)
    }

    func testHomeGoesToAProjectThatIsStillThere() {
        let removed = Project(name: "Gone", primaryRoot: URL(filePath: "C:/work/gone", directoryHint: .isDirectory))
        let left = Project(name: "Left", primaryRoot: URL(filePath: "C:/work/left", directoryHint: .isDirectory))
        let draft = NewTaskDraft()
        draft.prepare(defaultProject: removed, availableHarnesses: [.codex])
        draft.dropUnavailableProject(visible: [left])
        XCTAssertEqual(draft.projectID, left.id)
        XCTAssertEqual(draft.workspaceURL, left.primaryRoot)
        XCTAssertFalse(draft.startsChat)
        XCTAssertNil(draft.notice, "nothing was written yet")
    }

    func testATaskThatHoldsTheMessageEmptiesHome() throws {
        let draft = NewTaskDraft()
        draft.prepare(defaultProject: nil, availableHarnesses: [.codex])
        func submit(succeeded: Bool) throws {
            draft.text = "Fix the login"
            let submission = try XCTUnwrap(draft.beginSubmission(runtimeURL: URL(filePath: "C:/bin/codex.exe")))
            draft.complete(submission, succeeded: succeeded, error: "It did not start.")
        }
        try submit(succeeded: false)
        XCTAssertEqual(draft.text, "Fix the login")
        XCTAssertEqual(draft.creationError, "It did not start.")
        try submit(succeeded: true)
        XCTAssertEqual(draft.text, "")
        XCTAssertNil(draft.creationError)
    }
}
