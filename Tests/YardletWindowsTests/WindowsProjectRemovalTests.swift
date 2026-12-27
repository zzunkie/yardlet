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
        XCTAssertTrue(second.tabs.contains(split), "the split view stays as a tab")
        XCTAssertEqual(third.selection, .session(other))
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
