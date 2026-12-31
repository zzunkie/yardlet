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
        XCTAssertEqual(calm, [L10n.string("Off scheduled tasks group"), L10n.format("%lld scheduled tasks", Int64(1)),
                              L10n.string("Collapsed")].joined(separator: ", "))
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

        run.ending = .stopped
        XCTAssertEqual(state(), .running)
        for status in [SessionStatus.ready, .completed, .failed] {
            task.status = status
            XCTAssertEqual(state(), .stopped)
        }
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

    func testThePageNoticesEverythingItShowsAndNothingElse() {
        func session(_ title: String) -> SessionRecord {
            SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "C:/work", directoryHint: .isDirectory),
                          runtimeExecutableURL: URL(filePath: "C:/bin/agent.exe"), title: title)
        }
        final class World {
            var tasks: [SessionRecord] = []
            var project = "Site", account: String? = "Work", profile: String?, usage: TokenUsageAmount?
            var state = ScheduleSource.State()
        }
        let world = World(), now = Date(timeIntervalSince1970: 1_800_000_000)
        world.tasks = [session("Weekly notes"), session("Morning run"), session("Loop"), session("Something else")]
        let loop = world.tasks[2].id
        var destination = ScheduleDestination(harness: .codex)
        destination.mode = .continueTask
        destination.targetTaskID = world.tasks[0].id
        var schedule = ScheduledTask(name: "Notes", prompt: "Write", trigger: .once(now), destination: destination, isEnabled: true)
        schedule.state.runs = [ScheduledTaskRun(at: now, trigger: .manual, outcome: .started, taskID: world.tasks[1].id)]
        let job = ClaudeSessionJob(id: "a", kind: .recurring, cron: "0 9 * * *", schedule: nil, prompt: "Look",
                                   createdAt: nil, reportedRun: nil)
        world.state = .init(schedules: [schedule], now: now)
        let source = ScheduleSource(
            read: {
                var state = world.state
                state.jobs = [ScheduledSessionJob(session: world.tasks.first { $0.id == loop } ?? world.tasks[0], job: job)]
                return state
            },
            nextRun: { _ in nil },
            titles: { _ in [world.tasks[0].id: world.tasks[0].title] },
            context: {
                ScheduledTaskContext(
                    task: { id in world.tasks.first { $0.id == id } }, projectName: { _ in world.project },
                    accountName: { _ in world.account }, usage: { _ in world.usage }, browserProfileName: { _ in world.profile })
            }, runNow: { _ in }, setEnabled: { _, _ in }, delete: { _, _ in })
        var expanded: Set<ScheduleListSections.Section> = [], selection: UUID? = schedule.id
        func seen() -> ScheduleSeen { ScheduleSeen(source.read(), source: source, selection: selection, expanded: expanded) }
        var last = seen()
        func isNoticed(_ what: String, _ change: () -> Void, line: UInt = #line) {
            change()
            let next = seen()
            XCTAssertNotEqual(next, last, what, line: line)
            last = next
        }

        world.tasks[3].title = "Another name"
        world.tasks[3].status = .running
        world.tasks[1].updatedAt = now
        world.state.now = now.addingTimeInterval(20)
        XCTAssertEqual(seen(), last, "a task the page doesn't name and a few seconds change nothing")

        isNoticed("a continued task's name") { world.tasks[0].title = "Notes of the week" }
        isNoticed("a run's task's name") { world.tasks[1].title = "Morning" }
        isNoticed("running now") { world.tasks[1].status = .running }
        isNoticed("how it ended") { world.tasks[1].completionState = .interrupted }
        isNoticed("an unread run") { world.tasks[1].hasUnreadUpdate.toggle() }
        isNoticed("a task that is gone") { world.tasks.remove(at: 1) }
        isNoticed("the task of a session's schedule") { world.tasks[1].title = "Loop of the day" }
        isNoticed("a project's name") { world.project = "Shop" }
        isNoticed("an account's name") { world.account = "Home" }
        isNoticed("a browser profile's name") { world.profile = "Shopping" }
        isNoticed("usage") { world.usage = TokenUsageAmount(freshInput: 4) }
        isNoticed("a model") { world.state.schedules[0].destination.modelChoice = NewTaskModelChoice(model: "large") }
        isNoticed("a run") { world.state.schedules[0].state.runs = [] }
        isNoticed("a start") { world.state.starting = [schedule.id] }
        isNoticed("the next run a host names") { world.state.nextRuns = [schedule.id: now] }
        isNoticed("the time") { world.state.now = now.addingTimeInterval(60) }
        isNoticed("a refusal") { world.state.problem = "Not allowed" }
        isNoticed("loading") { world.state.note = "Loading" }
        isNoticed("who may edit") { world.state.canEdit = false }
        isNoticed("where the rest is") { world.state.elsewhere = "On the other computer" }
        isNoticed("an unfolded group") { expanded = [.off] }
        isNoticed("another schedule") { selection = nil }
    }

    func testALongListIsMadeInStepsAndNoSubheadingStandsAlone() {
        typealias Entry = ScheduleListRows.Entry
        func row(_ number: Int) -> Entry { Entry(id: "row\(number)", row: .words("\(number)")) }
        let entries = [Entry(id: "today", row: .day("Today", isFirst: true))] + (0..<60).map(row)
            + [Entry(id: "later", row: .day("Later", isFirst: false))] + (60..<100).map(row)
            + [Entry(id: "off", row: .fold(.off, [], isOpen: false, offersDeletion: false)),
               Entry(id: "finished", row: .fold(.finished, [], isOpen: true, offersDeletion: true)), row(100)]
        let rows = ScheduleListRows.rows(of: entries)
        XCTAssertEqual(rows.count, 102)
        var steps = ListRowSteps()
        func drawn(_ made: Set<String>) -> [String] {
            ScheduleListRows.shown(entries, made: Set(steps.pass(Array(rows.prefix(steps.limit)), made: made, atOnce: 15))).map(\.id)
        }
        XCTAssertEqual(drawn([]), ["today"] + (0..<15).map { "row\($0)" })
        let first = drawn(Set(rows.prefix(45)))
        XCTAssertEqual(first.count, 61)
        XCTAssertEqual(first.last, "row59", "the next day is not named before one of its rows is there")
        steps.showMore()
        XCTAssertEqual(Array(drawn(Set(rows.prefix(60)))[60...62]), ["row59", "later", "row60"])
        XCTAssertEqual(drawn(["row80"]).suffix(2), ["later", "row80"], "a chosen row comes with its subheading")
        XCTAssertEqual(ScheduleListRows.shown(entries, made: Set(rows)), entries)
    }
}
