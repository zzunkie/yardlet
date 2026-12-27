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
