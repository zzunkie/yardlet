import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsScheduleListTests: XCTestCase {
    func testAFoldedGroupSaysHowManySchedulesStoppedThemselves() {
        func entry(_ reason: ScheduleStopReason?) -> ScheduleListSections.Entry {
            var schedule = ScheduledTask(name: "Tidy", prompt: "Tidy", trigger: .once(.now),
                                         destination: .init(harness: .codex), isEnabled: false)
            schedule.state.stopReason = reason
            return .init(schedule: schedule, nextRun: nil)
        }
        let calm = ScheduleFoldHeader.name(.off, [entry(nil)], isOpen: false)
        XCTAssertEqual(calm, [L10n.string("Off scheduled tasks group"), "1", L10n.string("Collapsed")].joined(separator: ", "))
        let one = ScheduleFoldHeader.name(.off, [entry(nil), entry(.repeatedFailures)], isOpen: true)
        XCTAssertTrue(one.contains(L10n.string("1 stopped schedule")))
        let two = ScheduleFoldHeader.name(.off, [entry(.expired), entry(.repeatedFailures)], isOpen: false)
        XCTAssertTrue(two.contains(L10n.format("%lld stopped schedules", Int64(2))))
        let finished = ScheduleFoldHeader.name(.finished, [entry(.expired)], isOpen: false)
        XCTAssertFalse(finished.contains(L10n.string("1 stopped schedule")))
    }

    func testAFoldedGroupListsItsSchedulesOnlyWhileItIsOpen() {
        func schedule(_ name: String, isEnabled: Bool, continuing task: UUID? = nil) -> ScheduledTask {
            var destination = ScheduleDestination(harness: .codex)
            if let task {
                destination.mode = .continueTask
                destination.targetTaskID = task
            }
            return ScheduledTask(name: name, prompt: name, trigger: .once(.now), destination: destination, isEnabled: isEnabled)
        }
        let task = UUID(), soon = Date.now.addingTimeInterval(60)
        let next = schedule("Next", isEnabled: true, continuing: task), off = schedule("Off", isEnabled: false)
        let source = ScheduleSource(read: { .init() }, nextRun: { _ in soon }, titles: { _ in [task: "Weekly notes"] },
                                    context: { fatalError() }, runNow: { _ in }, setEnabled: { _, _ in }, delete: { _, _ in })
        let state = ScheduleSource.State(schedules: [off, next])
        let sections = ScheduleListSections(state.schedules, nextRun: source.nextRun)
        func ids(open: Set<ScheduleListSections.Section>) -> [ScheduleListRows.Entry] {
            ScheduleListRows.entries(state, sections: sections, source: source, selection: next.id, expanded: open)
        }
        let closed = ids(open: [])
        XCTAssertEqual(closed.dropFirst().map(\.id), [next.id.uuidString, "fold:off"])
        guard case let .schedule(row) = closed[1].row else { return XCTFail("The next run is not listed") }
        XCTAssertEqual(row.continued, "Weekly notes")
        XCTAssertTrue(row.isSelected)
        XCTAssertEqual(ids(open: [.off]).last?.id, off.id.uuidString)
        let nothing = ScheduleListRows.entries(.init(), sections: ScheduleListSections([], nextRun: { _ in nil }), source: source,
                                               selection: nil, expanded: [])
        XCTAssertEqual(nothing.map(\.row), [.words(L10n.string("No scheduled tasks."))])
    }

    func testASessionScheduleNamesItsTaskAsItIsCalledNow() {
        var task = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "C:/work", directoryHint: .isDirectory),
                                 runtimeExecutableURL: URL(filePath: "C:/bin/agent.exe"), title: "Untitled")
        let job = ClaudeSessionJob(id: "a", kind: .recurring, cron: "0 9 * * *", schedule: nil, prompt: "Look at the build",
                                   createdAt: nil, reportedRun: nil)
        let item = ScheduledSessionJob(session: task, job: job)
        XCTAssertEqual(item.current(in: []), item)
        task.title = "Morning check"
        let current = item.current(in: [task])
        XCTAssertEqual(current.session.title, "Morning check")
        XCTAssertEqual(current.id, item.id)
    }

    func testAChangedRunLeavesTheOtherPartsOfThePage() {
        let task = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "C:/work", directoryHint: .isDirectory),
                                 runtimeExecutableURL: URL(filePath: "C:/bin/agent.exe"), title: "Weekly notes")
        let now = Date.now
        var schedule = ScheduledTask(name: "Notes", prompt: "Write the notes", trigger: .once(now),
                                     destination: .init(harness: .codex), isEnabled: true)
        schedule.state.runs = [ScheduledTaskRun(at: now, trigger: .manual, outcome: .started, taskID: task.id)]
        func parts(_ status: SessionStatus) -> [KeyedRows<ScheduleDetailPage.Part>.Entry] {
            var session = task
            session.status = status
            let state = ScheduleDetailPage.State(
                schedule: schedule, hasSchedules: true, isLoading: false, problem: nil, nextRun: nil, isStarting: false,
                canEdit: true, canDelete: true, canImport: true, now: now, calendar: Calendar(identifier: .gregorian),
                context: ScheduledTaskContext(task: { [session] _ in session }))
            return ScheduleDetailPage.parts(schedule, state)
        }
        let running = parts(.running), failed = parts(.failed)
        XCTAssertEqual(running.map(\.id), ["details", "prompt", "runs"])
        XCTAssertEqual(running.dropLast(), failed.dropLast())
        XCTAssertNotEqual(running.last, failed.last)
        guard case let .runs(days) = failed.last?.row else { return XCTFail("The runs are missing") }
        XCTAssertEqual(days.flatMap(\.runs).map(\.title), ["Weekly notes"])
    }

    func testARunThePersonStoppedDoesNotReadAsCompleted() {
        var task = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "C:/work", directoryHint: .isDirectory),
                                 runtimeExecutableURL: URL(filePath: "C:/bin/agent.exe"), title: "Weekly notes", status: .ready)
        let now = Date.now
        var schedule = ScheduledTask(name: "Notes", prompt: "Write the notes", trigger: .once(now),
                                     destination: .init(harness: .codex), isEnabled: true)
        var run = ScheduledTaskRun(at: now, trigger: .manual, outcome: .started, taskID: task.id)
        func state() -> ScheduledRunRow.State? {
            schedule.state.runs = [run]
            return ScheduledRunRow.rows(for: schedule, task: { _ in task }).first?.state
        }
        XCTAssertEqual(state(), .completed, "a run that has not ended yet keeps its words")
        run.endedAt = now
        XCTAssertEqual(state(), .stopped)
        task.completionState = .completed
        XCTAssertEqual(state(), .completed)
        task.status = .failed
        XCTAssertEqual(state(), .failed)

        run.ending = .completed
        XCTAssertEqual(state(), .completed, "a later turn of the task doesn't change how the run ended")
        task.status = .ready
        task.completionState = .none
        XCTAssertEqual(state(), .completed)
        task.status = .running
        XCTAssertEqual(state(), .running)
    }

    func testAnEarlierRunOfATaskKeepsHowItEnded() {
        var task = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "C:/work", directoryHint: .isDirectory),
                                 runtimeExecutableURL: URL(filePath: "C:/bin/agent.exe"), title: "Weekly notes", status: .running)
        let now = Date.now
        var schedule = ScheduledTask(name: "Notes", prompt: "Write the notes", trigger: .once(now),
                                     destination: .init(harness: .codex), isEnabled: true)
        func run(_ minutes: Double, _ ending: ScheduledTaskRun.Ending?, ended: Bool = true) -> ScheduledTaskRun {
            let at = now.addingTimeInterval(-60 * minutes)
            return ScheduledTaskRun(at: at, trigger: .scheduled, outcome: .started, taskID: task.id, endedAt: ended ? at : nil,
                                    ending: ending)
        }
        schedule.state.runs = [run(0, nil, ended: false), run(10, .completed), run(20, .stopped), run(30, .failed), run(40, nil, ended: false)]
        func states() -> [ScheduledRunRow.State] { ScheduledRunRow.rows(for: schedule, task: { _ in task }).map(\.state) }
        XCTAssertEqual(states(), [.running, .completed, .stopped, .failed, .completed])
        task.status = .failed
        XCTAssertEqual(states(), [.failed, .completed, .stopped, .failed, .completed])
        XCTAssertEqual(ScheduledRunRow.rows(for: schedule, task: { _ in nil }).map(\.state), Array(repeating: .gone, count: 5))
    }

    func testARunIsReadOutWithItsTimeAndItsState() {
        var run = ScheduleDetailPage.Run(id: UUID(), time: "Today, 9:00", title: "Weekly notes", detail: "The run failed",
                                         state: .failed, taskID: UUID(), isUnread: false)
        XCTAssertEqual(run.spokenName, L10n.string("Open task") + ", Weekly notes, Today, 9:00, The run failed")
        run.detail = ""
        XCTAssertEqual(run.spokenName, L10n.string("Open task") + ", Weekly notes, Today, 9:00")
    }
}
