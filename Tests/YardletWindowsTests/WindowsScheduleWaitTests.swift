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

    func testAScheduleChangedWhileAnotherStartsIsNotPutBack() async throws {
        let clock = Clock(), center = center(clock, Runs()), day: TimeInterval = 86_400
        center.create(once(clock.now.addingTimeInterval(8 * day - 60)))
        center.create(once(clock.now.addingTimeInterval(60)))
        let missed = try XCTUnwrap(center.schedules.last)
        center.start = { _, _, _ in
            var changed = missed
            changed.prompt = "Go there."
            center.update(changed)
            return .started(taskID: UUID())
        }
        clock.now = clock.now.addingTimeInterval(8 * day)
        await center.checkDue()
        XCTAssertEqual(center.schedules.first?.state.stopReason, .finished)
        XCTAssertEqual(center.schedule(id: missed.id)?.state.stopReason, .expired)
        XCTAssertEqual(center.schedule(id: missed.id)?.prompt, "Go there.")
    }

    func testSavingAnOpenedScheduleKeepsWhatChangedMeanwhile() throws {
        let clock = Clock(), center = center(clock, Runs())
        center.create(once(clock.now.addingTimeInterval(3_600)))
        let opened = try XCTUnwrap(center.schedules.first), elsewhere = UUID()
        var renamed = opened
        renamed.name = "Renamed"
        center.setEnabled(false, for: opened.id)
        var changed = try XCTUnwrap(center.schedules.first)
        changed.prompt = "Go there."
        changed.agentTaskID = elsewhere
        center.update(changed)
        XCTAssertTrue(center.save(renamed, openedAs: opened))
        let saved = try XCTUnwrap(center.schedules.first)
        XCTAssertEqual(saved.name, "Renamed")
        XCTAssertEqual(saved.prompt, "Go there.")
        XCTAssertEqual(saved.agentTaskID, elsewhere)
        XCTAssertFalse(saved.isEnabled, "it was paused while the editor was open")

        var written = opened
        written.prompt = "Go elsewhere."
        XCTAssertTrue(center.save(written, openedAs: opened))
        XCTAssertEqual(center.schedules.first?.prompt, "Go elsewhere.")
        XCTAssertEqual(center.schedules.first?.name, "Renamed")
        XCTAssertNil(center.schedules.first?.agentTaskID, "these are the person's own words")

        center.delete([opened.id])
        XCTAssertFalse(center.save(written, openedAs: opened))
        XCTAssertTrue(center.schedules.isEmpty)
    }

    func testAnEditOfTheModelKeepsAnAccountThatWasMovedMeanwhile() throws {
        let clock = Clock(), center = center(clock, Runs())
        var schedule = once(clock.now.addingTimeInterval(60))
        schedule.destination.accountID = "old"
        center.create(schedule)
        let opened = try XCTUnwrap(center.schedules.first)
        center.moveAccount("old", to: "new")
        var edited = opened
        edited.destination.startsInNewWorktree = true
        XCTAssertTrue(center.save(edited, openedAs: opened))
        XCTAssertEqual(center.schedules.first?.destination.accountID, "new")
        XCTAssertEqual(center.schedules.first?.destination.startsInNewWorktree, true)
        edited.destination.harness = .codex
        XCTAssertTrue(center.save(edited, openedAs: opened))
        XCTAssertEqual(center.schedules.first?.destination, edited.destination, "an account belongs to its harness")
    }

    func testAHostKeepsWhereAScheduleRunsUnlessItWasChangedHere() throws {
        let project = Project(name: "Project", primaryRoot: URL(filePath: "C:/made-up")), picks = ["model": "opus"]
        var opened = once(Date(timeIntervalSince1970: 1_790_000_000))
        opened.destination.projectID = project.id
        opened.destination.workspacePath = AppModelRemoteBridge.hostFolder
        var present = opened
        present.destination.harness = .codex
        present.prompt = "Go there."
        func saved(hasPicked: Bool = false, _ change: (inout ScheduleDraft) -> Void)
            -> (schedule: ScheduledTask, picks: [String: String]) {
            var draft = ScheduleDraft(editing: opened, now: opened.createdAt)
            change(&draft)
            return ScheduleRunPolicy.edited(draft.schedule(projects: [project], existing: opened, now: opened.createdAt),
                                            openedAs: opened, over: present, picks: picks, hasPicked: hasPicked)
        }
        let renamed = saved { $0.name = "Renamed" }
        XCTAssertEqual(renamed.schedule.name, "Renamed")
        XCTAssertEqual(renamed.schedule.prompt, "Go there.")
        XCTAssertEqual(renamed.schedule.destination, present.destination)
        XCTAssertTrue(renamed.picks.isEmpty)
        let picked = saved(hasPicked: true) { _ in }
        XCTAssertEqual(picked.schedule.destination, opened.destination, "the model belongs to the harness that was shown")
        XCTAssertEqual(picked.picks, picks)
        let moved = saved { $0.place = .chat }
        XCTAssertNil(moved.schedule.destination.projectID)
        XCTAssertNil(moved.schedule.destination.workspacePath)
        XCTAssertEqual(moved.picks, picks)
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

    func testARunRemembersHowItEnded() async throws {
        let clock = Clock(), runs = Runs(), center = center(clock, runs), task = UUID()
        center.create(once(clock.now.addingTimeInterval(60)))
        let id = try XCTUnwrap(center.schedules.first?.id)
        center.start = { [unowned center] schedule, _, _ in
            center.runTurnStarted(for: schedule.id, in: task)
            return .started(taskID: task)
        }
        await center.runNow(id)
        XCTAssertNil(center.schedules.first?.state.runs.first?.ending)
        center.turnEnded(in: task, at: clock.now, as: .stopped)
        XCTAssertEqual(center.schedules.first?.state.runs.first?.ending, .stopped)
        center.start = { [unowned center] schedule, _, _ in
            center.runTurnStarted(for: schedule.id, in: task)
            center.turnEnded(in: task, at: clock.now, as: .failed)
            return .started(taskID: task)
        }
        await center.runNow(id)
        XCTAssertEqual(center.schedules.first?.state.runs.map(\.ending), [.failed, .stopped], "also when it ends before it is recorded")
    }

    func testARunWithoutANetworkIsSavedInWordsOlderVersionsRead() async throws {
        let clock = Clock(), center = center(clock, Runs())
        center.start = { _, _, _ in .offline("Authentication required") }
        let task = once(clock.now.addingTimeInterval(60))
        center.create(task)
        clock.now += 61
        await center.checkDue()
        let schedule = try XCTUnwrap(center.schedule(id: task.id)), run = try XCTUnwrap(schedule.state.runs.first)
        XCTAssertEqual(run.outcome, .skipped)
        XCTAssertTrue(ScheduleText.latestRun(run, now: clock.now).hasSuffix(ScheduleText.offline))
        XCTAssertEqual(ScheduledRunRow.rows(for: schedule, task: { _ in nil }).first?.stateText, ScheduleText.offline)

        let saved = try JSONEncoder().encode(run)
        let words = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        XCTAssertNil(words["skipReason"])
        XCTAssertEqual(try JSONDecoder().decode(ScheduledTaskRun.self, from: saved), run)

        var later = words
        later["skipReason"] = "aWordOfALaterVersion"
        let read = try JSONDecoder().decode(ScheduledTaskRun.self, from: JSONSerialization.data(withJSONObject: later))
        XCTAssertEqual(read.skipReason, .previousRunActive)
        XCTAssertEqual(read.id, run.id)
    }

    @MainActor
    private final class SlowRepository: ScheduledTaskRepository {
        let kept = InMemoryScheduledTaskRepository()
        var whileSaving: (() -> Void)?
        func load() -> ScheduleSnapshot? { kept.load() }
        func save(_ snapshot: ScheduleSnapshot) { kept.save(snapshot) }
        func settle() async {
            whileSaving?()
            whileSaving = nil
        }
    }

    private func slowCenter(_ clock: Clock, _ repository: SlowRepository, _ runs: Runs) -> ScheduledTaskCenter {
        let center = ScheduledTaskCenter(repository: repository)
        center.now = { clock.now }
        center.start = { [unowned center] schedule, _, slot in
            guard await center.claimStartingSlot(of: schedule.id) else { return .cancelled }
            runs.slots.append(slot)
            return .started(taskID: UUID())
        }
        return center
    }

    func testAScheduleThatIsPausedOrMovedWhileItStartsDoesNotRun() async throws {
        for moves in [false, true] {
            let clock = Clock(), runs = Runs(), repository = SlowRepository()
            let center = slowCenter(clock, repository, runs)
            let due = clock.now.addingTimeInterval(60), later = due.addingTimeInterval(3_600)
            center.create(once(due))
            clock.now = due
            repository.whileSaving = { [unowned center] in
                clock.now = due.addingTimeInterval(1)
                var edited = center.schedules[0]
                edited.trigger = .once(later)
                if moves { center.update(edited) } else { center.setEnabled(false, for: edited.id) }
            }
            await center.checkDue()
            await center.checkDue()
            XCTAssertTrue(runs.slots.isEmpty)
            let kept = center.schedules[0]
            XCTAssertTrue(kept.state.runs.isEmpty)
            XCTAssertNil(kept.state.lastSlot)
            XCTAssertNil(kept.state.stopReason)
            XCTAssertEqual(kept.isEnabled, moves)
            XCTAssertEqual(repository.kept.snapshot?.schedules.first, kept)
            guard moves else { continue }
            clock.now = later
            await center.checkDue()
            await center.checkDue()
            XCTAssertEqual(runs.slots, [later])
        }
    }

    func testARunWhoseTaskGetsBusyWhileItStartsWaitsAndThenRunsOnce() async throws {
        let clock = Clock(), runs = Runs(), repository = SlowRepository()
        let center = slowCenter(clock, repository, runs)
        var isBusy = false
        center.busyReason = { _ in isBusy ? .targetBusy : nil }
        let due = clock.now.addingTimeInterval(60)
        center.create(ScheduledTask(name: "Once", prompt: "Go.", trigger: .once(due), destination: ScheduleDestination(
            mode: .continueTask, harness: .codex, targetTaskID: UUID())))
        clock.now = due
        for _ in 0..<2 {
            isBusy = false
            repository.whileSaving = { isBusy = true }
            await center.checkDue()
            let waiting = center.schedules[0]
            XCTAssertEqual(waiting.state.runs.map(\.outcome), [.deferred])
            XCTAssertEqual(waiting.state.runs.first?.slot, due)
            XCTAssertNil(waiting.state.lastSlot, "Its time is not used up")
            XCTAssertEqual(waiting.state.consecutiveFailures, 0)
            XCTAssertTrue(waiting.isEnabled)
            XCTAssertEqual(repository.kept.snapshot?.schedules.first, waiting)
        }
        XCTAssertTrue(runs.slots.isEmpty)

        let id = center.schedules[0].id
        isBusy = false
        center.start = { [unowned center] schedule, _, _ in
            isBusy = true
            let mayStart = await center.claimStartingSlot(of: schedule.id)
            XCTAssertFalse(mayStart)
            return .cancelled
        }
        await center.runNow(id)
        XCTAssertEqual(center.schedules[0].state.runs.map(\.outcome), [.skipped, .deferred])
        XCTAssertTrue(center.schedules[0].isEnabled)

        isBusy = false
        center.start = { [unowned center] schedule, _, slot in
            guard await center.claimStartingSlot(of: schedule.id) else { return .cancelled }
            runs.slots.append(slot)
            return .started(taskID: UUID())
        }
        await center.checkDue()
        await center.checkDue()
        XCTAssertEqual(runs.slots, [due])
        XCTAssertEqual(center.schedules[0].state.runs.map(\.outcome), [.started, .skipped])
        XCTAssertEqual(center.schedules[0].state.stopReason, .finished)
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
