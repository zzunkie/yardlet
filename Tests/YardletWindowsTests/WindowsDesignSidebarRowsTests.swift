import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsDesignSidebarRowsTests: XCTestCase {
    private let folder = URL(filePath: "C:/work/yardlet", directoryHint: .isDirectory)

    override func tearDown() async throws {
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
    }

    private func show(_ parts: Set<NewDesign.Part> = [.sidebarRows]) {
        NewDesign.isOn = true
        NewDesign.parts = parts
    }

    private func task(_ status: SessionStatus = .ready, unread: Bool = false, failed: Bool = false) -> SessionRecord {
        var session = SessionRecord(harness: .codex, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "C:/bin/codex.exe"),
                                    title: "Login fix", status: status, hasUnreadUpdate: unread)
        if failed { session.completionState = .failed }
        return session
    }

    private func pullRequest(checks: TaskPullRequest.Checks) throws -> TaskPullRequestRowMark {
        let url = try XCTUnwrap(URL(string: "https://github.com/example/app/pull/3"))
        return try XCTUnwrap(TaskPullRequestRowMark(TaskPullRequest(number: 3, url: url, repository: nil, state: .open,
                                                                    checks: checks, review: nil)))
    }

    private func state(of session: SessionRecord) throws -> SidebarTaskRow.State {
        let entries = SidebarTaskBody.entries([SidebarRow(content: .session(session))], details: [:], shellBusy: [], title: \.title)
        guard case let .task(_, state) = try XCTUnwrap(entries.first) else { throw CancellationError() }
        return state
    }

    func testTheRowsAreHigherOnlyInTheNewDesign() {
        func numbers() -> [Double] { [SidebarStyle.rowHeight, SidebarStyle.twoLineRowHeight, SidebarStyle.sectionFontSize] }
        XCTAssertEqual(numbers(), [30, 42, 10])
        show([.colors])
        XCTAssertEqual(numbers(), [30, 42, 10])
        show()
        XCTAssertEqual(numbers(), [32, 46, 12])
        XCTAssertEqual(SidebarStyle.choiceHeight, 30)
    }

    func testARowKnowsItsOneMarkOnlyInTheNewDesign() throws {
        XCTAssertNil(try state(of: task(.running)).endMark)
        show()
        XCTAssertEqual(try state(of: task(.running)).endMark, .running)
        XCTAssertEqual(try state(of: task(.running, unread: true)).endMark, .newReply)
        XCTAssertNil(try state(of: task(.completed)).endMark)
    }

    func testAPullRequestFoundLaterMarksTheRowAsIfItHadBeenKnown() throws {
        show()
        let marks = [try pullRequest(checks: .failing), try pullRequest(checks: .passing)]
        for session in [task(), task(.waitingForApproval), task(.running), task(unread: true), task(failed: true)] {
            for pullRequest in [nil] + marks.map(Optional.some) {
                let own = SidebarRowMarkProjection.mark(of: session)
                XCTAssertEqual(SidebarEndMark.mark(own, with: pullRequest),
                               SidebarRowMarkProjection.mark(of: session, pullRequest: pullRequest))
            }
        }
        NewDesign.isOn = false
        XCTAssertNil(SidebarEndMark.mark(.running, with: marks[0]))
    }

    func testWhatLeftTheRowsEndIsStillSpoken() throws {
        var facts = SidebarRowFacts(isScheduledRun: true, cpuPercent: 40)
        facts.pullRequest = try pullRequest(checks: .failing)
        let before = try state(of: task(.running)).spokenStatus(facts)
        XCTAssertFalse(before.contains(SidebarRowMark.blocked.title))
        show()
        let spoken = try state(of: task(.running)).spokenStatus(facts).components(separatedBy: ", ")
        for part in before.components(separatedBy: ", ") { XCTAssertTrue(spoken.contains(part), part) }
        XCTAssertTrue(spoken.contains(SidebarCPUWords.spoken(40)))
        XCTAssertTrue(spoken.contains(SidebarRowMark.blocked.title))
    }

    func testATitleIsBoldWhileItNeedsThePersonAndStrongerWhileChosen() throws {
        func weights(_ session: SessionRecord) throws -> [UInt16] {
            let state = try state(of: session)
            return [state.titleWeight(isChosen: false), state.titleWeight(isChosen: true)]
        }
        XCTAssertEqual(try weights(task(.waitingForApproval)), [400, 400])
        XCTAssertEqual(try weights(task(unread: true)), [600, 600])
        show()
        XCTAssertEqual(try weights(task(.waitingForApproval)), [600, 600])
        XCTAssertEqual(try weights(task(unread: true)), [600, 600])
        XCTAssertEqual(try weights(task(.running)), [400, 500])
    }

    func testAFoldedProjectShowsTheMostPressingMarkOfItsTasks() throws {
        show()
        let group = WorkspaceGroup(workspaceURL: folder, sessions: [task(.running), task(unread: true)])
        func project(isCollapsed: Bool) throws -> SidebarTaskBody.Project {
            var layout = SidebarProjection.layout(visibleGroups: [group], allGroups: [group], chats: [], splits: [], isFiltering: false)
            layout.sections = layout.sections.map { section in
                var section = section
                section.isCollapsed = isCollapsed
                return section
            }
            return try XCTUnwrap(SidebarTaskBody.drawing(layout, details: [:], shellBusy: [], groups: [group]).projects.first)
        }
        XCTAssertEqual(try project(isCollapsed: true).endMark, .newReply)
        XCTAssertNil(try project(isCollapsed: false).endMark)
    }
}
