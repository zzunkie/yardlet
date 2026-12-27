import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsScheduleWaitTests: XCTestCase {
    private final class Clock {
        var now = Date(timeIntervalSince1970: 1_790_000_000)
    }

    private final class Runs {
        var slots: [Date?] = []
        var reason: ScheduleWait.Reason?
    }

    private func center(_ clock: Clock, _ runs: Runs) -> ScheduledTaskCenter {
        let center = ScheduledTaskCenter()
        center.now = { clock.now }
        center.calendar = { Calendar(identifier: .gregorian) }
        center.waitReason = { _ in runs.reason }
        center.start = { _, _, slot in
            runs.slots.append(slot)
            return .started(taskID: UUID())
        }
        return center
    }

    private func once(_ date: Date, harness: HarnessKind = .claudeCode) -> ScheduledTask {
        ScheduledTask(name: "Once", prompt: "Go.", trigger: .once(date), destination: ScheduleDestination(harness: harness))
    }

    func testAOneTimeRunWaitsForTheNetworkAndThenRunsOnce() async throws {
        let clock = Clock(), runs = Runs(), center = center(clock, runs)
        let due = clock.now.addingTimeInterval(60)
        center.create(once(due))
        clock.now = due.addingTimeInterval(1)
        for (reason, words) in [(ScheduleWait.Reason.network, "Waiting for the network"), (.drive, "Waiting for the folder’s drive")] {
            runs.reason = reason
            await center.checkDue()
            await center.checkDue()
            let waiting = try XCTUnwrap(center.schedules.first)
            XCTAssertEqual(ScheduleText.status(waiting, nextRun: center.nextRun(of: waiting), isStarting: false), L10n.string(words))
            XCTAssertEqual(ScheduleText.row(waiting, nextRun: clock.now, isStarting: false), L10n.string(words))
            XCTAssertNil(waiting.state.lastSlot)
            XCTAssertTrue(waiting.state.runs.isEmpty)
            XCTAssertTrue(waiting.isEnabled)
        }
        XCTAssertTrue(runs.slots.isEmpty)
        clock.now = due.addingTimeInterval(3 * 86_400)
        runs.reason = nil
        await center.checkDue()
        await center.checkDue()
        XCTAssertEqual(runs.slots, [due])
        XCTAssertNil(center.schedules[0].state.wait)
        XCTAssertEqual(center.schedules[0].state.runs.map(\.trigger), [.missed])
        XCTAssertEqual(center.schedules[0].state.stopReason, .finished)
    }

    func testAWaitEndsWhereAMissedRunIsNoLongerWanted() async {
        let clock = Clock(), runs = Runs(), center = center(clock, runs)
        let due = clock.now.addingTimeInterval(60)
        center.create(once(due))
        runs.reason = .network
        clock.now = due
        await center.checkDue()
        clock.now = due.addingTimeInterval(ScheduleRunPolicy.catchUpWindow + 60)
        await center.checkDue()
        XCTAssertTrue(runs.slots.isEmpty)
        XCTAssertNil(center.schedules[0].state.wait)
        XCTAssertEqual(center.schedules[0].state.stopReason, .expired)
    }

    func testALateAnswerAboutTheOldFolderDoesNotHoldAnEditedSchedule() async throws {
        let clock = Clock(), runs = Runs(), center = center(clock, runs)
        let due = clock.now.addingTimeInterval(60)
        center.create(once(due))
        clock.now = due.addingTimeInterval(1)
        var asked: [String] = []
        center.waitReason = { [unowned center] schedule in
            asked.append(schedule.prompt)
            guard schedule.prompt == "Go." else { return nil }
            clock.now = clock.now.addingTimeInterval(5)
            var edited = schedule
            edited.prompt = "Go there."
            center.update(edited)
            return .drive
        }
        await center.checkDue()
        XCTAssertEqual(asked, ["Go.", "Go there."])
        XCTAssertNil(center.schedules.first?.state.wait)
        XCTAssertEqual(runs.slots, [due])
    }

    func testALateAnswerDoesNotMarkAPausedScheduleAsWaiting() async {
        let clock = Clock(), runs = Runs(), center = center(clock, runs)
        let due = clock.now.addingTimeInterval(60)
        center.create(once(due))
        clock.now = due.addingTimeInterval(1)
        center.waitReason = { [unowned center] schedule in
            var paused = schedule
            paused.isEnabled = false
            center.update(paused)
            return .drive
        }
        await center.checkDue()
        XCTAssertNil(center.schedules.first?.state.wait)
        XCTAssertTrue(runs.slots.isEmpty)
    }

    func testNothingStartsWhileTheComputerIsStillWaking() async {
        let clock = Clock(), runs = Runs(), center = center(clock, runs)
        let due = clock.now.addingTimeInterval(60)
        center.create(once(due))
        center.computerSleeps()
        clock.now = due.addingTimeInterval(3_600)
        await center.checkDue()
        XCTAssertTrue(runs.slots.isEmpty)
        XCTAssertEqual(center.schedules[0].state.wait?.reason, .network)
        center.settlingAfterWake = .zero
        center.computerWoke()
        XCTAssertNil(center.schedules[0].state.wait)
        await center.checkDue()
        XCTAssertEqual(runs.slots, [due])
    }

    func testARunThatCouldNotStartDoesNotCountAsRanOnce() async {
        let clock = Clock(), runs = Runs(), center = center(clock, runs)
        center.create(once(clock.now.addingTimeInterval(60)))
        center.start = { _, _, _ in .failed("Not there") }
        clock.now = clock.now.addingTimeInterval(61)
        await center.checkDue()
        XCTAssertEqual(center.schedules[0].state.stopReason, .expired)
    }

    func testAOneOffCutOffWhileItStartedIsToldAsThatAndNeverRunsAgain() async throws {
        let clock = Clock(), runs = Runs(), repository = InMemoryScheduledTaskRepository()
        let first = ScheduledTaskCenter(repository: repository)
        first.now = { clock.now }
        let due = clock.now.addingTimeInterval(60)
        first.create(once(due))
        clock.now = due
        var left: ScheduleSnapshot?
        first.start = { [unowned first] schedule, _, _ in
            let isClaimed = await first.claimStartingSlot(of: schedule.id)
            XCTAssertTrue(isClaimed)
            left = repository.snapshot
            return .started(taskID: UUID())
        }
        await first.checkDue()
        XCTAssertEqual(first.schedules[0].state.stopReason, .finished)

        let next = ScheduledTaskCenter(repository: InMemoryScheduledTaskRepository(snapshot: left))
        next.now = { clock.now }
        next.start = { _, _, slot in
            runs.slots.append(slot)
            return .started(taskID: UUID())
        }
        await next.checkDue()
        await next.checkDue()
        XCTAssertTrue(runs.slots.isEmpty)
        let cutOff = try XCTUnwrap(next.schedules.first)
        XCTAssertFalse(cutOff.isEnabled)
        XCTAssertEqual(cutOff.state.runs.count, 1)
        let words = L10n.string("Cut off: Yardlet closed while it was starting")
        XCTAssertEqual(ScheduleText.status(cutOff, nextRun: nil, isStarting: false), words)
        XCTAssertEqual(ScheduledRunRow.rows(for: cutOff, task: { _ in nil }).map(\.stateText), [words])
        let data = try JSONEncoder().encode(cutOff)
        XCTAssertEqual(try JSONDecoder().decode(ScheduledTask.self, from: data), cutOff)
    }

    func testARunThatWaitsForItsTaskLooksAgainWhenTheTaskIsFreeAndNotEverySecond() async {
        let clock = Clock(), runs = Runs(), center = center(clock, runs), task = UUID()
        var isBusy = true
        center.busyReason = { _ in isBusy ? .targetBusy : nil }
        let due = clock.now.addingTimeInterval(60)
        center.create(ScheduledTask(name: "Once", prompt: "Go.", trigger: .once(due), destination: ScheduleDestination(
            mode: .continueTask, harness: .codex, targetTaskID: task)))
        clock.now = due
        await center.checkDue()
        XCTAssertEqual(center.schedules[0].state.runs.map(\.outcome), [.deferred])
        XCTAssertEqual(center.delayUntilNextLook(), center.checkInterval)
        center.taskMayBeFree(UUID())
        XCTAssertEqual(center.delayUntilNextLook(), center.checkInterval)
        center.taskMayBeFree(task)
        XCTAssertLessThan(center.delayUntilNextLook(), .seconds(1))
        await center.checkDue()
        XCTAssertEqual(center.delayUntilNextLook(), center.checkInterval, "Still busy, it waits for the next end")

        clock.now = due.addingTimeInterval(ScheduleRunPolicy.busyDeferralWindow - 10)
        XCTAssertEqual(center.delayUntilNextLook(), .seconds(11), "It gives up on time")
        isBusy = false
        await center.checkDue()
        XCTAssertEqual(runs.slots, [due])
    }

    func testARunOfADeletedScheduleIsCalledOffAndAGoingOneStillEnds() async throws {
        let clock = Clock(), runs = Runs(), center = center(clock, runs), task = UUID()
        center.create(once(clock.now.addingTimeInterval(60)))
        let id = try XCTUnwrap(center.schedules.first?.id)
        var mayStart: Bool?
        center.start = { [unowned center] schedule, _, _ in
            center.delete([schedule.id])
            mayStart = await center.claimStartingSlot(of: schedule.id)
            return .cancelled
        }
        await center.runNow(id)
        XCTAssertEqual(mayStart, false)

        center.create(once(clock.now.addingTimeInterval(60)))
        let going = try XCTUnwrap(center.schedules.first?.id)
        center.start = { [unowned center] schedule, _, _ in
            center.runTurnStarted(for: schedule.id, in: task)
            return .started(taskID: task)
        }
        await center.runNow(going)
        center.delete([going])
        XCTAssertTrue(center.isRunningScheduledTurn(in: task))
        XCTAssertTrue(center.turnEnded(in: task, at: clock.now), "Its browser tabs are let go")
        XCTAssertFalse(center.turnEnded(in: task, at: clock.now))
    }

    func testOnlyATaskThatMayUseALocalModelStopsWaitingForTheNetwork() {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        func waits(_ schedule: ScheduledTask, _ harness: HarnessKind, _ model: String?, after seconds: TimeInterval) -> Bool {
            var schedule = schedule
            schedule.state.wait = ScheduleWait(reason: .network, since: now)
            return ScheduleRunPolicy.waitsForNetwork(schedule, harness: harness, model: model, now: now.addingTimeInterval(seconds))
        }
        let daily = ScheduledTask(name: "Daily", prompt: "Go.", trigger: .daily(ScheduleTime(hour: 9, minute: 0)),
                                  destination: ScheduleDestination(harness: .openCode))
        XCTAssertTrue(waits(daily, .claudeCode, nil, after: 86_400))
        XCTAssertFalse(waits(daily, .openCode, "ollama/llama3", after: 0))
        XCTAssertTrue(waits(daily, .openCode, nil, after: 60))
        XCTAssertFalse(waits(daily, .openCode, nil, after: 601))
        XCTAssertTrue(waits(once(now), .openCode, "anthropic/claude", after: 86_400))
    }

    func testAWaitIsKeptWithTheScheduleAndAnUnknownOneIsLeftOut() throws {
        var state = ScheduleRunState(scanFloor: Date(timeIntervalSince1970: 0))
        state.wait = ScheduleWait(reason: .drive, since: Date(timeIntervalSince1970: 60))
        let data = try JSONEncoder().encode(state)
        XCTAssertEqual(try JSONDecoder().decode(ScheduleRunState.self, from: data), state)
        let later = try XCTUnwrap(String(data: data, encoding: .utf8)).replacingOccurrences(of: "\"drive\"", with: "\"moon\"")
        XCTAssertNil(try JSONDecoder().decode(ScheduleRunState.self, from: Data(later.utf8)).wait)
    }
}
