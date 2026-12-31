import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletAgentTools

@MainActor
final class ScheduledTaskTests: XCTestCase {
    private var root: URL!
    private var seoul: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        return calendar
    }()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "schedules-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func date(_ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
        seoul.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute, second: second))!
    }

    private final class Clock {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    private func makeModel(adapter: SuggestionRecordingAdapter = SuggestionRecordingAdapter(),
                           notifications: any SystemNotificationCenter = ScheduleNotificationRecorder(),
                           repository: any ScheduledTaskRepository = InMemoryScheduledTaskRepository(),
                           connections: ProviderConnectionStore? = nil,
                           checksFolders: Bool = false,
                           clock: Clock) -> AppModel {
        let defaults = SuggestionVolatileDefaults()
        let runtimes = RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false, loadsPersistedSelections: false)
        runtimes.select(URL(filePath: "/usr/bin/true"), for: .openCode)
        runtimes.select(URL(filePath: "/usr/bin/true"), for: .claudeCode)
        let model = AppModel(
            store: SessionStore(repository: InMemorySessionRepository()),
            runtimeSelections: runtimes,
            registry: HarnessRegistry(factory: { _, _ in adapter }, startsHarnessesInTaskFolders: checksFolders),
            connections: connections,
            preferences: defaults,
            codexHistorySelectionRepository: UserDefaultsCodexHistorySelectionRepository(defaults: defaults),
            scheduleRepository: repository,
            chatWorkspaceHome: root.appending(path: "home", directoryHint: .isDirectory),
            sessionTitleResolver: { _ in nil },
            sessionTitleRetryCount: 0,
            systemNotificationCenter: notifications,
            restoresIndexOnLaunch: false)
        model.scheduledTasks.now = { clock.now }
        model.scheduledTasks.calendar = { [seoul] in seoul }
        return model
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func dailySchedule(project: Project, prompt: String = "Summarize the open issues.") -> ScheduledTask {
        ScheduledTask(name: "Issue digest", prompt: prompt, trigger: .daily(ScheduleTime(hour: 9, minute: 0)),
                      destination: ScheduleDestination(
                          harness: .openCode, workspacePath: ProjectSidebarPresentation.normalizedPath(for: project.primaryRoot),
                          projectID: project.id))
    }

    func testARunStartsATaskThroughTheNewTaskPathBesideThePersonsWork() async throws {
        let adapter = SuggestionRecordingAdapter()
        let clock = Clock(date(16, 20))
        let model = makeModel(adapter: adapter, clock: clock)
        let project = model.projects.ensureProject(forRoot: try folder("issues"), name: "Issues")
        let mine = try await model.store.createSession(
            harness: .openCode, workspaceURL: project.primaryRoot, runtimeExecutableURL: URL(filePath: "/tmp/opencode"),
            title: "My own work", projectID: project.id)
        XCTAssertEqual(model.store.selectedSessionID, mine.id)
        model.scheduledTasks.create(dailySchedule(project: project))

        clock.now = date(17, 9, 0, 30)
        await model.scheduledTasks.checkDue()

        let schedule = try XCTUnwrap(model.scheduledTasks.schedules.first)
        let run = try XCTUnwrap(schedule.state.runs.first)
        XCTAssertEqual(run.outcome, .started)
        XCTAssertEqual(run.trigger, .scheduled)
        XCTAssertEqual(run.slot, date(17, 9))
        let task = try XCTUnwrap(model.store.sessions.first { $0.id == run.taskID })
        XCTAssertTrue(task.title.hasPrefix("Issue digest · "), task.title)
        XCTAssertEqual(task.titleOrigin, .manual, "The run keeps the schedule's name")
        XCTAssertEqual(task.projectID, project.id)
        XCTAssertTrue(Project.isSamePath(task.workspaceURL, project.primaryRoot))
        XCTAssertEqual(model.store.selectedSessionID, mine.id, "A run starts beside the person's work")
        let prompts = await adapter.prompts
        XCTAssertEqual(prompts, ["Summarize the open issues."])
        XCTAssertEqual(model.scheduledTasks.schedule(startedTask: task.id)?.id, schedule.id)
        XCTAssertEqual(model.scheduledTasks.scheduledTaskIDs, [task.id])
        await model.shutdown()
    }

    func testARunOfAHiddenProjectStartsAChatAndLeavesTheProjectHidden() async throws {
        let clock = Clock(date(16, 20))
        let model = makeModel(adapter: SuggestionRecordingAdapter(), clock: clock)
        let project = model.projects.ensureProject(forRoot: try folder("issues"), name: "Issues")
        model.scheduledTasks.create(dailySchedule(project: project))
        model.projects.hide(project.id)

        clock.now = date(17, 9, 0, 30)
        await model.scheduledTasks.checkDue()

        let run = try XCTUnwrap(model.scheduledTasks.schedules.first?.state.runs.first)
        XCTAssertEqual(run.outcome, .started)
        let task = try XCTUnwrap(model.store.sessions.first { $0.id == run.taskID })
        XCTAssertNil(task.projectID)
        XCTAssertTrue(task.isMovedToChats)
        XCTAssertTrue(Project.isSamePath(task.workspaceURL, project.primaryRoot))
        XCTAssertEqual(model.projects.project(id: project.id)?.isHidden, true)
        XCTAssertEqual(model.projects.chats(sessions: model.store.sessions).map(\.id), [task.id])
        await model.shutdown()
    }

    func testARunWhoseTaskDidNotStartNamesTheTaskAndWhy() async throws {
        let reason = "OpenCode could not start: the stand-in refused."
        let clock = Clock(date(16, 20))
        let model = makeModel(adapter: SuggestionRecordingAdapter(startFailure: reason), clock: clock)
        let project = model.projects.ensureProject(forRoot: try folder("issues"), name: "Issues")
        model.scheduledTasks.create(dailySchedule(project: project))

        clock.now = date(17, 9, 0, 30)
        await model.scheduledTasks.checkDue()

        let schedule = try XCTUnwrap(model.scheduledTasks.schedules.first)
        let run = try XCTUnwrap(schedule.state.runs.first)
        XCTAssertEqual(run.outcome, .failed)
        XCTAssertEqual(run.failure, reason, "The run keeps the reason the task shows, not a generic line")
        let task = try XCTUnwrap(model.store.sessions.first { $0.id == run.taskID }, "The run names the task it made")
        XCTAssertTrue(task.title.hasPrefix("Issue digest · "), task.title)
        let row = try XCTUnwrap(ScheduledRunRow.rows(for: schedule) { id in model.store.sessions.first { $0.id == id } }.first)
        XCTAssertEqual(row.taskID, task.id, "Its line opens the task, as a started run's does")
        XCTAssertEqual(row.stateText, ScheduleText.couldNotStart(reason))
        await model.shutdown()
    }

    func testASlotWhosePreviousRunIsStillGoingIsSkipped() async throws {
        let adapter = SuggestionRecordingAdapter()
        let clock = Clock(date(16, 20))
        let model = makeModel(adapter: adapter, clock: clock)
        let project = model.projects.ensureProject(forRoot: try folder("issues"))
        model.scheduledTasks.create(dailySchedule(project: project))
        clock.now = date(17, 9)
        await model.scheduledTasks.checkDue()
        let first = try XCTUnwrap(model.scheduledTasks.schedules.first?.state.runs.first?.taskID)
        try await model.store.updateSession(id: first, status: .running)

        clock.now = date(18, 9)
        await model.scheduledTasks.checkDue()
        var runs = try XCTUnwrap(model.scheduledTasks.schedules.first?.state.runs)
        XCTAssertEqual(runs.first?.outcome, .skipped)
        XCTAssertEqual(runs.first?.skipReason, .previousRunActive)
        XCTAssertEqual(runs.first?.slot, date(18, 9))
        var prompts = await adapter.prompts
        XCTAssertEqual(prompts.count, 1, "Nothing was sent for the skipped slot")
        await model.scheduledTasks.checkDue()
        XCTAssertEqual(model.scheduledTasks.schedules.first?.state.runs.count, 2, "The skipped slot is not tried again")

        try await model.store.updateSession(id: first, status: .waitingForApproval)
        XCTAssertEqual(model.scheduledRunBusyReason(try XCTUnwrap(model.scheduledTasks.schedules.first)), .previousRunActive)

        try await model.store.updateSession(id: first, status: .completed)
        clock.now = date(19, 9)
        await model.scheduledTasks.checkDue()
        runs = try XCTUnwrap(model.scheduledTasks.schedules.first?.state.runs)
        XCTAssertEqual(runs.first?.outcome, .started)
        XCTAssertNotEqual(runs.first?.taskID, first, "A new task for the new run")
        prompts = await adapter.prompts
        XCTAssertEqual(prompts.count, 2)
        await model.shutdown()
    }

    func testAContinuingScheduleThatNeverReachesItsTaskSaysSoAndTurnsItselfOff() async throws {
        let reason = "OpenCode could not start: the stand-in refused."
        let clock = Clock(date(16, 20))
        let model = makeModel(adapter: SuggestionRecordingAdapter(startFailure: reason), clock: clock)
        let target = try await model.store.createSession(
            harness: .openCode, workspaceURL: try folder("watch"), runtimeExecutableURL: URL(filePath: "/usr/bin/true"),
            title: "Release watch")
        model.scheduledTasks.create(ScheduledTask(
            name: "Heartbeat", prompt: "Any new failures?", trigger: .daily(ScheduleTime(hour: 9, minute: 0)),
            destination: ScheduleDestination(mode: .continueTask, harness: .openCode, targetTaskID: target.id)))
        for day in 17...19 {
            clock.now = date(day, 9)
            await model.scheduledTasks.checkDue()
        }
        let schedule = try XCTUnwrap(model.scheduledTasks.schedules.first)
        XCTAssertEqual(schedule.state.runs.map(\.outcome), [.failed, .failed, .failed], "The same reason again is no start")
        XCTAssertEqual(Set(schedule.state.runs.map(\.failure)), [reason])
        XCTAssertEqual(schedule.state.stopReason, .repeatedFailures)
        XCTAssertFalse(schedule.isEnabled)
        await model.shutdown()
    }

    func testAMissingFolderFailsTheRunAndLeavesTheComposerAlone() async throws {
        let model = makeModel(checksFolders: true, clock: Clock(date(16, 20)))
        let place = try folder("gone")
        let target = try await model.store.createSession(
            harness: .openCode, workspaceURL: place, runtimeExecutableURL: URL(filePath: "/usr/bin/true"), title: "Watch")
        try FileManager.default.removeItem(at: place)
        let refusal = try XCTUnwrap(model.sendRefusal(for: target))
        let delivery = await model.deliverAutomatically("Any new failures?", to: target.id)
        XCTAssertEqual(delivery, .refused(refusal.message))
        XCTAssertEqual(model.composerDrafts.tasks.draft(for: target.id).text, "")
        await model.shutdown()
    }

    func testAContinuingScheduleSendsToItsTaskAndWaitsWhileItIsBusy() async throws {
        let adapter = SuggestionRecordingAdapter()
        let clock = Clock(date(16, 20))
        let model = makeModel(adapter: adapter, clock: clock)
        let project = model.projects.ensureProject(forRoot: try folder("issues"))
        let target = try await model.store.createSession(
            harness: .openCode, workspaceURL: project.primaryRoot, runtimeExecutableURL: URL(filePath: "/tmp/opencode"),
            title: "Release watch", projectID: project.id)
        var destination = ScheduleDestination(harness: .openCode)
        destination.mode = .continueTask
        destination.targetTaskID = target.id
        model.scheduledTasks.create(ScheduledTask(name: "Heartbeat", prompt: "Any new failures since last time?",
                                                  trigger: .interval(hours: 2, anchor: date(16, 22), days: []),
                                                  destination: destination))
        XCTAssertEqual(model.scheduledTasks.schedules(continuing: target.id).map(\.name), ["Heartbeat"],
                       "The task's rail finds it without reading every schedule")
        let tasksBefore = model.store.sessions.count

        clock.now = date(17, 0, 0, 10)
        await model.scheduledTasks.checkDue()
        let run = try XCTUnwrap(model.scheduledTasks.schedules.first?.state.runs.first)
        XCTAssertEqual(run.outcome, .started)
        XCTAssertEqual(run.taskID, target.id)
        XCTAssertEqual(model.store.sessions.count, tasksBefore, "No new task")
        let prompts = await adapter.prompts
        XCTAssertEqual(prompts, ["Any new failures since last time?"], "Sent as the person's own message")

        try await model.store.updateSession(id: target.id, status: .running)
        clock.now = date(17, 2, 0, 10)
        await model.scheduledTasks.checkDue()
        XCTAssertEqual(model.scheduledTasks.schedules.first?.state.runs.first?.outcome, .deferred)
        XCTAssertEqual(model.scheduledTasks.schedules.first?.state.lastSlot, date(17, 0))
        clock.now = date(17, 4, 0, 10)
        await model.scheduledTasks.checkDue()
        let skipped = try XCTUnwrap(model.scheduledTasks.schedules.first?.state.runs.first)
        XCTAssertEqual(skipped.outcome, .skipped, "The next slot closes the one still waiting")
        XCTAssertEqual(skipped.skipReason, .targetBusy)
        XCTAssertEqual(skipped.slot, date(17, 2))
        XCTAssertEqual(model.scheduledTasks.schedules.first?.isEnabled, true)
        XCTAssertNil(model.scheduledTasks.schedules.first?.state.stopReason)
        XCTAssertEqual(model.scheduledTasks.schedules(continuing: target.id).first?.state.runs.first, skipped,
                       "and reads it as it now stands")
        await model.scheduledTasks.checkDue()
        XCTAssertEqual(model.scheduledTasks.schedules.first?.state.runs.first?.slot, date(17, 4))
        XCTAssertEqual(model.scheduledTasks.schedules.first?.state.runs.first?.outcome, .deferred)
        let prompts2 = await adapter.prompts
        XCTAssertEqual(prompts2.count, 1, "Nothing was sent while the task was busy")
        var startsTasks = try XCTUnwrap(model.scheduledTasks.schedules.first)
        startsTasks.destination.mode = .newTask
        model.scheduledTasks.update(startsTasks)
        XCTAssertTrue(model.scheduledTasks.schedules(continuing: target.id).isEmpty, "Once its runs start new tasks, it is gone")
        await model.shutdown()
    }

    func testARunStoppedWhileItsTaskStartsReadsAsStopped() async throws {
        let adapter = SuggestionRecordingAdapter(), clock = Clock(date(16, 20))
        let model = makeModel(adapter: adapter, clock: clock)
        let project = model.projects.ensureProject(forRoot: try folder("issues"))
        let target = try await model.store.createSession(
            harness: .openCode, workspaceURL: project.primaryRoot, runtimeExecutableURL: URL(filePath: "/tmp/opencode"),
            title: "Release watch", projectID: project.id)
        model.scheduledTasks.create(ScheduledTask(
            name: "Heartbeat", prompt: "Any new failures since last time?",
            trigger: .interval(hours: 2, anchor: date(16, 22), days: []),
            destination: ScheduleDestination(mode: .continueTask, harness: .openCode, targetTaskID: target.id)))
        await adapter.setHoldsStart(true)
        clock.now = date(17, 0, 0, 10)
        let looking = Task { await model.scheduledTasks.checkDue() }
        try await waitUntil { await adapter.starting == 1 }
        await model.interrupt(target)
        await adapter.setHoldsStart(false)
        _ = await looking.value
        let schedule = try XCTUnwrap(model.scheduledTasks.schedules.first), run = try XCTUnwrap(schedule.state.runs.first)
        XCTAssertEqual(run.outcome, .started)
        XCTAssertEqual(run.ending, .stopped)
        let row = ScheduledRunRow.rows(for: schedule) { id in model.store.sessions.first { $0.id == id } }.first
        XCTAssertEqual(row?.state, .stopped)
        let prompts = await adapter.prompts
        XCTAssertEqual(prompts, [])
        await model.shutdown()
    }

    func testARunKeepsWhenTheTurnItStartedEnded() async throws {
        let file = root.appending(path: ".yardlet/schedules.json")
        let clock = Clock(date(16, 20))
        let model = makeModel(repository: FileScheduledTaskRepository(fileURL: file), clock: clock)
        let project = model.projects.ensureProject(forRoot: try folder("issues"))
        let target = try await model.store.createSession(
            harness: .openCode, workspaceURL: project.primaryRoot, runtimeExecutableURL: URL(filePath: "/tmp/opencode"),
            title: "Release watch", projectID: project.id)
        model.scheduledTasks.create(ScheduledTask(
            name: "Heartbeat", prompt: "Any new failures since last time?",
            trigger: .interval(hours: 2, anchor: date(16, 22), days: []),
            destination: ScheduleDestination(mode: .continueTask, harness: .openCode, targetTaskID: target.id)))
        let schedule = try XCTUnwrap(model.scheduledTasks.schedules.first)
        var told = 0
        let follow = model.scheduledTasks.turnsChanged
        model.scheduledTasks.turnsChanged = { told += 1; follow?() }

        clock.now = date(17, 0, 0, 10)
        await model.scheduledTasks.checkDue()
        let run = try XCTUnwrap(model.scheduledTasks.schedules.first?.state.runs.first)
        XCTAssertEqual(run.outcome, .started)
        XCTAssertNil(run.endedAt)
        XCTAssertEqual(model.scheduledTasks.turns(inTasks: [target.id]),
                       [target.id: [ScheduledTurn(scheduleID: schedule.id, start: run.at, end: nil)]])
        XCTAssertEqual(model.scheduledTasks.turns(inTasks: [UUID()]), [:])
        let provider = try XCTUnwrap(model.store.sessions.first { $0.id == target.id }?.providerSessionID)
        XCTAssertEqual(model.tokenUsageAttribution(for: [provider, "elsewhere"]).scheduledTurns,
                       [provider: [ScheduledTurn(scheduleID: schedule.id, start: run.at, end: nil)]])
        XCTAssertEqual(told, 1)

        try await model.store.updateSession(id: target.id, status: .running)
        await model.turnEnded(target.id, as: .completed, cause: .providerStatus, at: date(17, 0, 4))
        XCTAssertEqual(model.scheduledTasks.schedules.first?.state.runs.first?.endedAt, date(17, 0, 4))
        let ended = [target.id: [ScheduledTurn(scheduleID: schedule.id, start: run.at, end: date(17, 0, 4),
                                               lateness: ScheduledTaskCenter.turnEndGrace)]]
        XCTAssertEqual(model.scheduledTasks.turns(inTasks: [target.id]), ended)
        XCTAssertEqual(told, 2)

        try await model.store.updateSession(id: target.id, status: .running)
        await model.turnEnded(target.id, as: .completed, cause: .providerStatus, at: date(17, 1))
        XCTAssertEqual(model.scheduledTasks.schedules.first?.state.runs.first?.endedAt, date(17, 0, 4))
        XCTAssertEqual(model.scheduledTasks.turns(inTasks: [target.id]), ended)
        XCTAssertEqual(told, 2)

        clock.now = date(17, 2, 0, 10)
        await model.scheduledTasks.checkDue()
        XCTAssertEqual(model.scheduledTasks.turns(inTasks: [target.id])[target.id]?.count, 2)
        await model.shutdown()
        let relaunched = ScheduledTaskCenter(repository: FileScheduledTaskRepository(fileURL: file))
        XCTAssertEqual(relaunched.turns(inTasks: [target.id]), ended)
        XCTAssertFalse(relaunched.turnEnded(in: target.id, at: date(17, 3)))
        XCTAssertNil(relaunched.schedules.first?.state.runs.first?.endedAt)
    }

    func testATurnThatEndsBeforeItsRunIsRecordedIsTheRunsTurn() async throws {
        let notifications = SchedulePostingNotifications()
        let clock = Clock(date(14, 20))
        let model = makeModel(notifications: notifications, clock: clock)
        let project = model.projects.ensureProject(forRoot: try folder("issues"))
        model.scheduledTasks.create(dailySchedule(project: project))
        let quickEnd = date(17, 12, 0, 30)
        notifications.whilePosting = { notification in
            guard let task = notification.target.sessionID else { return }
            await model.turnEnded(task, as: .completed, cause: .providerStatus, at: quickEnd)
        }

        clock.now = date(17, 12)
        await model.scheduledTasks.checkDue()
        let schedule = try XCTUnwrap(model.scheduledTasks.schedules.first)
        let run = try XCTUnwrap(schedule.state.runs.first)
        XCTAssertEqual(run.trigger, .missed)
        let task = try XCTUnwrap(run.taskID)
        XCTAssertEqual(run.endedAt, quickEnd, "The run keeps the end its turn reached before it was recorded")

        try await model.store.updateSession(id: task, status: .running)
        await model.turnEnded(task, as: .completed, cause: .providerStatus, at: date(17, 13))
        XCTAssertEqual(model.scheduledTasks.turns(inTasks: [task]),
                       [task: [ScheduledTurn(scheduleID: schedule.id, start: run.at, end: quickEnd,
                                             lateness: ScheduledTaskCenter.turnEndGrace)]],
                       "The person's turn after it is not the run's")
        await model.shutdown()
    }

    func testARunWhoseMessageWaitsForAResetStartsNoTurn() async throws {
        let clock = Clock(date(16, 20))
        let model = makeModel(clock: clock)
        let target = try await model.store.createSession(
            harness: .claudeCode, workspaceURL: try folder("limited"), runtimeExecutableURL: URL(filePath: "/usr/bin/true"),
            title: "Limited")
        model.continuations.setUsageLimitAutoContinue(true, resetsAt: Date().addingTimeInterval(3_600), for: target)
        model.scheduledTasks.create(ScheduledTask(
            name: "Heartbeat", prompt: "Any new failures since last time?",
            trigger: .interval(hours: 2, anchor: date(16, 22), days: []),
            destination: ScheduleDestination(mode: .continueTask, harness: .claudeCode, targetTaskID: target.id)))

        clock.now = date(17, 0, 0, 10)
        await model.scheduledTasks.checkDue()
        let run = try XCTUnwrap(model.scheduledTasks.schedules.first?.state.runs.first)
        XCTAssertEqual(run.outcome, .started)
        XCTAssertEqual(model.followUps.queue(for: target.id).count, 1, "The message waits for the continue")
        XCTAssertEqual(model.scheduledTasks.turns(inTasks: [target.id]), [:])

        try await model.store.updateSession(id: target.id, status: .running)
        await model.turnEnded(target.id, as: .completed, cause: .providerStatus, at: date(17, 1))
        XCTAssertNil(model.scheduledTasks.schedules.first?.state.runs.first?.endedAt)
        XCTAssertEqual(model.scheduledTasks.turns(inTasks: [target.id]), [:], "The person's turn is not the run's")
        await model.shutdown()
    }

    func testARequestStampedJustAfterARunsTurnCountsUntilTheNextTurn() async throws {
        let clock = Clock(date(16, 20))
        let model = makeModel(clock: clock)
        let project = model.projects.ensureProject(forRoot: try folder("issues"))
        let target = try await model.store.createSession(
            harness: .openCode, workspaceURL: project.primaryRoot, runtimeExecutableURL: URL(filePath: "/tmp/opencode"),
            title: "Release watch", projectID: project.id)
        model.scheduledTasks.create(ScheduledTask(
            name: "Heartbeat", prompt: "Any new failures since last time?",
            trigger: .interval(hours: 2, anchor: date(16, 22), days: []),
            destination: ScheduleDestination(mode: .continueTask, harness: .openCode, targetTaskID: target.id)))
        let schedule = try XCTUnwrap(model.scheduledTasks.schedules.first)
        clock.now = date(17, 0, 0, 10)
        await model.scheduledTasks.checkDue()
        let end = date(17, 0, 4)
        try await model.store.updateSession(id: target.id, status: .running)
        await model.turnEnded(target.id, as: .completed, cause: .providerStatus, at: end)
        let provider = try XCTUnwrap(model.store.sessions.first { $0.id == target.id }?.providerSessionID)
        func endedTurn() throws -> ScheduledTurn {
            try XCTUnwrap(model.tokenUsageAttribution(for: [provider]).scheduledTurns[provider]?.first { $0.end == end })
        }
        func counts(_ seconds: TimeInterval) throws -> Bool { try endedTurn().contains(end.addingTimeInterval(seconds)) }

        XCTAssertTrue(try counts(1), "Stamped a second after the turn ended")
        XCTAssertFalse(try counts(3), "Past the grace")

        model.submissionStartedAt[target.id] = end.addingTimeInterval(0.5)
        XCTAssertTrue(try counts(0.4))
        XCTAssertFalse(try counts(1), "The person's next turn's own request")
        model.submissionStartedAt[target.id] = nil

        clock.now = end.addingTimeInterval(1)
        await model.scheduledTasks.runNow(schedule.id)
        XCTAssertEqual(model.scheduledTasks.schedules.first?.state.runs.count, 2)
        XCTAssertFalse(try counts(1.5))
        XCTAssertEqual(model.tokenUsageAttribution(for: [provider]).scheduledTurns[provider]?
            .first { $0.contains(end.addingTimeInterval(1.5)) }?.end, nil, "It is the next run's, which runs")
        await model.shutdown()
    }

    func testOnlyAScheduleOnACountedHarnessSaysItUsedNothing() async throws {
        let clock = Clock(date(16, 20))
        let model = makeModel(clock: clock)
        let watch = try await model.store.createSession(
            harness: .codex, workspaceURL: try folder("watch"), runtimeExecutableURL: URL(filePath: "/usr/bin/true"),
            title: "Release watch")
        func schedule(_ name: String, _ destination: ScheduleDestination) -> ScheduledTask {
            ScheduledTask(name: name, prompt: "Go.", trigger: .daily(ScheduleTime(hour: 9, minute: 0)), destination: destination)
        }
        let claude = schedule("On Claude Code", ScheduleDestination(harness: .claudeCode))
        let cursor = schedule("On Cursor Agent", ScheduleDestination(harness: .cursorAgent))
        let counted = schedule("On Cursor Agent, counted before", ScheduleDestination(harness: .cursorAgent))
        let continuing = schedule("Continues a Codex task",
                                  ScheduleDestination(mode: .continueTask, harness: .cursorAgent, targetTaskID: watch.id))
        for schedule in [claude, cursor, counted, continuing] { model.scheduledTasks.create(schedule) }
        let used = TokenUsageAmount(output: 120, requests: 2)
        model.tokenUsage = TokenUsageCenter(directory: root.appending(path: "usage"), summary: TokenUsageSummary(
            days: [], groups: [:], schedules: [.week: [counted.id.uuidString: used]], updatedAt: clock.now))

        XCTAssertEqual(model.tokenUsage(ofSchedule: claude.id), TokenUsageAmount())
        XCTAssertNil(model.tokenUsage(ofSchedule: cursor.id), "Cursor Agent keeps no token counts, so no row")
        XCTAssertEqual(model.tokenUsage(ofSchedule: counted.id), used, "What was counted shows, wherever the runs go now")
        XCTAssertEqual(model.tokenUsage(ofSchedule: continuing.id), TokenUsageAmount(), "By the continued task's harness")
        model.tokenUsage = TokenUsageCenter(directory: root.appending(path: "off"))
        XCTAssertNil(model.tokenUsage(ofSchedule: claude.id), "Counting off, no row")
        await model.shutdown()
    }

    func testOnlyAScheduleThatContinuesATaskChangesWhatTheRailsRead() async {
        let center = ScheduledTaskCenter()
        center.start = { _, _, _ in .started(taskID: UUID()) }
        final class Flag: @unchecked Sendable { var changed = false }
        func observe() -> Flag {
            let flag = Flag()
            withObservationTracking { _ = center.continuingByTaskID } onChange: { flag.changed = true }
            return flag
        }
        var flag = observe()
        center.create(ScheduledTask(name: "Daily", prompt: "Go.", trigger: .daily(ScheduleTime(hour: 9, minute: 0)),
                                    destination: ScheduleDestination(harness: .openCode)))
        let daily = center.schedules[0].id
        await center.runNow(daily)
        center.setEnabled(false, for: daily)
        XCTAssertFalse(flag.changed)
        flag = observe()
        center.create(ScheduledTask(name: "Heartbeat", prompt: "Go.", trigger: .interval(hours: 1, anchor: Date(), days: []),
                                    destination: ScheduleDestination(mode: .continueTask, harness: .openCode,
                                                                     targetTaskID: UUID())))
        XCTAssertTrue(flag.changed)
    }

    func testOneOffWaitsThroughRunningAndApprovalBeforeSending() async throws {
        let adapter = SuggestionRecordingAdapter()
        let clock = Clock(date(16, 20))
        let model = makeModel(adapter: adapter, clock: clock)
        let target = try await model.store.createSession(harness: .openCode, workspaceURL: try folder("once"),
            runtimeExecutableURL: URL(filePath: "/usr/bin/true"), title: "Watch")
        let schedule = ScheduledTask(name: "Once", prompt: "Check results", trigger: .once(date(17, 9)),
            destination: ScheduleDestination(mode: .continueTask, harness: .openCode, targetTaskID: target.id))
        model.scheduledTasks.create(schedule)
        clock.now = date(17, 9)
        for status: SessionStatus in [.running, .waitingForApproval] {
            try await model.store.updateSession(id: target.id, status: status)
            await model.scheduledTasks.checkDue()
            XCTAssertEqual(model.scheduledTasks.schedules[0].state.runs.first?.outcome, .deferred)
            let prompts = await adapter.prompts
            XCTAssertTrue(prompts.isEmpty)
        }
        try await model.store.updateSession(id: target.id, status: .completed)
        model.scheduledTasks.checkInterval = .milliseconds(10)
        model.scheduledTasks.startLoop()
        try await waitUntil { await adapter.prompts == ["Check results"] }
        try await waitUntil { model.scheduledTasks.schedules[0].state.stopReason == .finished }
        model.scheduledTasks.stop()
        await model.scheduledTasks.checkDue()
        let prompts = await adapter.prompts
        XCTAssertEqual(prompts, ["Check results"])
        await model.shutdown()
    }

    func testOneOffContinuationDefersPersistsAndRunsOnceWhenAvailable() async throws {
        let clock = Clock(date(16, 20))
        let repository = InMemoryScheduledTaskRepository()
        let center = ScheduledTaskCenter(repository: repository)
        center.now = { clock.now }
        let schedule = ScheduledTask(name: "Once", prompt: "Check results", trigger: .once(date(17, 9)),
            destination: ScheduleDestination(mode: .continueTask, harness: .openCode, targetTaskID: UUID()))
        center.create(schedule)
        center.busyReason = { _ in .targetBusy }
        clock.now = date(17, 9)
        await center.checkDue()
        await center.checkDue()
        XCTAssertEqual(center.schedules[0].state.runs.count, 1)
        XCTAssertEqual(center.schedules[0].state.runs.first?.outcome, .deferred)
        XCTAssertNil(center.schedules[0].state.lastSlot)
        XCTAssertTrue(center.schedules[0].isEnabled)

        let restored = ScheduledTaskCenter(repository: repository)
        restored.now = { clock.now }
        var busy = true
        var starts = 0
        restored.busyReason = { _ in busy ? .targetBusy : nil }
        restored.start = { [unowned restored] schedule, _, _ in
            starts += 1
            let isClaimed = await restored.claimStartingSlot(of: schedule.id)
            XCTAssertTrue(isClaimed)
            let duringStart = ScheduledTaskCenter(repository: repository)
            duringStart.now = { clock.now }
            duringStart.start = { _, _, _ in XCTFail("A claimed slot must not replay after restart"); return .started(taskID: UUID()) }
            await duringStart.checkDue()
            let cutOff = duringStart.schedules.first
            XCTAssertEqual(cutOff?.isEnabled, false)
            XCTAssertEqual(cutOff?.wasCutOff, true)
            XCTAssertEqual(cutOff?.state.runs.map(\.outcome), [.failed])
            XCTAssertEqual(cutOff.map { ScheduleText.status($0, nextRun: nil, isStarting: false) },
                           L10n.string("Cut off: Yardlet closed while it was starting"))
            return .started(taskID: UUID())
        }
        restored.checkInterval = .milliseconds(10)
        restored.startLoop()
        defer { restored.stop() }
        busy = false
        try await waitUntil { starts == 1 }
        await restored.checkDue()
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(restored.schedules[0].state.runs.count, 1)
        XCTAssertEqual(restored.schedules[0].state.runs.first?.outcome, .started)
        XCTAssertEqual(restored.schedules[0].state.stopReason, .finished)
    }

    func testRepeatingContinuationsOfOneTaskWaitForEachOtherAndStayOn() async throws {
        let clock = Clock(date(19, 8))
        let center = ScheduledTaskCenter()
        center.now = { clock.now }
        center.calendar = { [seoul] in seoul }
        let destination = ScheduleDestination(mode: .continueTask, harness: .openCode, targetTaskID: UUID())
        var busy = false
        var started: [String] = []
        center.busyReason = { _ in busy ? .targetBusy : nil }
        center.start = { schedule, _, _ in
            started.append(schedule.name)
            busy = true
            return .started(taskID: UUID())
        }
        center.create(ScheduledTask(name: "Daily", prompt: "Daily check", trigger: .daily(ScheduleTime(hour: 9, minute: 0)),
                                    destination: destination))
        center.create(ScheduledTask(name: "Weekly", prompt: "Weekly check",
                                    trigger: .weekly(days: [.monday], time: ScheduleTime(hour: 10, minute: 0)),
                                    destination: destination))
        let weekly = try XCTUnwrap(center.schedules.first { $0.name == "Weekly" }?.id)
        clock.now = date(19, 12, 41)

        await center.checkDue()
        XCTAssertEqual(started, ["Daily"])
        XCTAssertEqual(center.schedule(id: weekly)?.state.runs.first?.outcome, .deferred)
        XCTAssertEqual(center.schedule(id: weekly)?.state.runs.first?.slot, date(19, 10))
        XCTAssertNil(center.schedule(id: weekly)?.state.lastSlot)
        XCTAssertEqual(center.nextRun(of: try XCTUnwrap(center.schedule(id: weekly))), clock.now)

        clock.now = date(19, 13)
        await center.checkDue()
        XCTAssertEqual(started, ["Daily"], "It waits while the first run's turn goes on")
        busy = false
        await center.checkDue()
        XCTAssertEqual(started, ["Daily", "Weekly"])
        XCTAssertEqual(center.schedule(id: weekly)?.state.runs.map(\.outcome), [.started])
        XCTAssertEqual(center.schedule(id: weekly)?.state.lastSlot, date(19, 10))
        busy = false
        await center.checkDue()
        XCTAssertEqual(started, ["Daily", "Weekly"], "Each slot runs once")

        busy = true
        clock.now = date(20, 9)
        await center.checkDue()
        let daily = try XCTUnwrap(center.schedules.first { $0.name == "Daily" }?.id)
        XCTAssertEqual(center.schedule(id: daily)?.state.runs.first?.outcome, .deferred)
        clock.now = date(21, 9, 0, 30)
        await center.checkDue()
        busy = false
        await center.checkDue()
        let runs = try XCTUnwrap(center.schedule(id: daily)?.state.runs)
        XCTAssertEqual(runs.prefix(2).map(\.outcome), [.started, .skipped])
        XCTAssertEqual(runs.prefix(2).map(\.slot), [date(21, 9), date(20, 9)])
        XCTAssertEqual(runs[1].skipReason, .targetBusy)
        XCTAssertEqual(started, ["Daily", "Weekly", "Daily"], "The stale slot does not run next to the new one")
        XCTAssertEqual(center.schedule(id: daily)?.isEnabled, true)
        XCTAssertNil(center.schedule(id: daily)?.state.stopReason)
    }

    func testARunThatStopsBeforeItSendsLeavesItsSlotForTheNextLaunch() async throws {
        let clock = Clock(date(16, 20))
        let seoul = seoul
        let repository = InMemoryScheduledTaskRepository()
        let center = ScheduledTaskCenter(repository: repository)
        center.now = { clock.now }
        center.calendar = { seoul }
        center.create(ScheduledTask(name: "Daily", prompt: "Go.", trigger: .daily(ScheduleTime(hour: 9, minute: 0)),
                                    destination: ScheduleDestination(harness: .openCode)))
        clock.now = date(17, 9)
        var replayed: [Date?] = []
        center.start = { _, _, _ in
            let relaunched = ScheduledTaskCenter(repository: repository)
            relaunched.now = { clock.now }
            relaunched.calendar = { seoul }
            relaunched.start = { _, _, slot in replayed.append(slot); return .started(taskID: UUID()) }
            await relaunched.checkDue()
            return .started(taskID: UUID())
        }
        await center.checkDue()
        XCTAssertEqual(replayed, [date(17, 9)], "A quit before the send leaves the slot to run after relaunch")
        XCTAssertEqual(center.schedules[0].state.lastSlot, date(17, 9), "and the run that returned claims it")
    }

    func testAQuitWhileARunPreparesLeavesItsSlotAndStartsNothingElse() async throws {
        let clock = Clock(date(16, 20))
        let seoul = seoul
        let center = ScheduledTaskCenter()
        center.now = { clock.now }
        center.calendar = { seoul }
        for name in ["First", "Second"] {
            center.create(ScheduledTask(name: name, prompt: "Go.", trigger: .daily(ScheduleTime(hour: 9, minute: 0)),
                                        destination: ScheduleDestination(harness: .openCode)))
        }
        clock.now = date(17, 9)
        var gate: CheckedContinuation<Void, Never>?
        var started: [String] = []
        center.start = { [unowned center] schedule, _, _ in
            started.append(schedule.name)
            await withCheckedContinuation { gate = $0 }
            guard !Task.isCancelled else { return .cancelled }
            guard await center.claimStartingSlot(of: schedule.id) else { return .cancelled }
            return .started(taskID: UUID())
        }
        center.checkInterval = .seconds(60)
        center.startLoop()
        try await waitUntil { gate != nil }
        center.stop()
        gate?.resume()
        try await waitUntil { center.startingIDs.isEmpty }
        await Task.yield()
        XCTAssertEqual(started, ["First"], "Nothing else starts once Yardlet is closing")
        for schedule in center.schedules {
            XCTAssertNil(schedule.state.lastSlot)
            XCTAssertTrue(schedule.state.runs.isEmpty)
            XCTAssertEqual(schedule.state.consecutiveFailures, 0)
        }

        var slots: [Date?] = []
        center.start = { _, _, slot in slots.append(slot); return .started(taskID: UUID()) }
        await center.checkDue()
        XCTAssertEqual(slots, [date(17, 9), date(17, 9)], "Both slots run at the next look")
    }

    func testAWeeklyContinuationWaitsADayAtMostAndStaysOn() async throws {
        let clock = Clock(date(18, 20))
        let center = ScheduledTaskCenter()
        center.now = { clock.now }
        center.calendar = { [seoul] in seoul }
        center.busyReason = { _ in .targetBusy }
        center.start = { _, _, _ in XCTFail("The task stayed busy"); return .started(taskID: UUID()) }
        center.create(ScheduledTask(name: "Weekly", prompt: "Weekly check",
                                    trigger: .weekly(days: [.monday], time: ScheduleTime(hour: 10, minute: 0)),
                                    destination: ScheduleDestination(mode: .continueTask, harness: .openCode,
                                                                     targetTaskID: UUID())))
        clock.now = date(19, 10)
        await center.checkDue()
        XCTAssertEqual(center.schedules[0].state.runs.first?.outcome, .deferred)
        clock.now = date(20, 10, 0, 30)
        XCTAssertEqual(center.nextRun(of: center.schedules[0]), date(26, 10))
        await center.checkDue()
        let run = try XCTUnwrap(center.schedules[0].state.runs.first)
        XCTAssertEqual(center.schedules[0].state.runs.count, 1)
        XCTAssertEqual(run.outcome, .skipped)
        XCTAssertEqual(run.skipReason, .targetBusy)
        XCTAssertEqual(run.slot, date(19, 10))
        XCTAssertTrue(center.schedules[0].isEnabled)
        XCTAssertNil(center.schedules[0].state.stopReason)
        XCTAssertEqual(center.nextRun(of: center.schedules[0]), date(26, 10))
    }

    func testDeferredOneOffExpiresOrCanBePausedWithoutSending() async throws {
        let clock = Clock(date(16, 20))
        let center = ScheduledTaskCenter()
        center.now = { clock.now }
        center.busyReason = { _ in .targetBusy }
        var starts = 0
        center.start = { _, _, _ in starts += 1; return .started(taskID: UUID()) }
        let schedule = ScheduledTask(name: "Once", prompt: "Check results", trigger: .once(date(17, 9)),
            destination: ScheduleDestination(mode: .continueTask, harness: .openCode, targetTaskID: UUID()))
        center.create(schedule)
        clock.now = date(17, 9)
        await center.checkDue()
        clock.now = date(18, 9)
        center.busyReason = { _ in nil }
        await center.checkDue()
        XCTAssertEqual(starts, 0)
        XCTAssertEqual(center.schedules[0].state.stopReason, .expired)
        XCTAssertEqual(center.schedules[0].state.runs.first?.outcome, .expired)

        clock.now = date(16, 20)
        let paused = ScheduledTask(name: "Paused", prompt: "Check", trigger: .once(date(17, 9)),
            destination: schedule.destination)
        center.create(paused)
        center.busyReason = { _ in .targetBusy }
        clock.now = date(17, 9)
        await center.checkDue()
        center.setEnabled(false, for: paused.id)
        center.setEnabled(true, for: paused.id)
        center.busyReason = { _ in nil }
        await center.checkDue()
        XCTAssertEqual(starts, 0)
    }

    func testAMissedRunRunsOnceAndSaysSo() async throws {
        let notifications = ScheduleNotificationRecorder()
        let adapter = SuggestionRecordingAdapter()
        let clock = Clock(date(14, 20))
        let model = makeModel(adapter: adapter, notifications: notifications, clock: clock)
        let project = model.projects.ensureProject(forRoot: try folder("issues"))
        model.scheduledTasks.create(dailySchedule(project: project))

        clock.now = date(17, 12)
        await model.scheduledTasks.checkDue()
        await model.scheduledTasks.checkDue()
        let runs = try XCTUnwrap(model.scheduledTasks.schedules.first?.state.runs)
        XCTAssertEqual(runs.count, 1, "Three slots passed; one run")
        XCTAssertEqual(runs.first?.trigger, .missed)
        XCTAssertEqual(runs.first?.slot, date(17, 9))
        let prompts = await adapter.prompts
        XCTAssertEqual(prompts.count, 1)
        XCTAssertEqual(notifications.posts.count, 1)
        XCTAssertEqual(notifications.posts.first?.target.sessionID, runs.first?.taskID, "It leads to the run's task")
        XCTAssertTrue(notifications.posts.first?.body.contains("Issue digest") == true)
        await model.shutdown()
    }

    func testTheSubmissionCarriesTheSchedulesChoices() throws {
        let clock = Clock(date(16, 20))
        let model = makeModel(clock: clock)
        let repository = try folder("app")
        let project = model.projects.ensureProject(forRoot: repository, name: "App")
        let parent = UUID()
        var destination = ScheduleDestination(
            harness: .claudeCode, accountID: AccountChoice.nativeID(for: .claudeCode),
            modelChoice: NewTaskModelChoice(model: "claude-opus-5-5", effort: "high", permissionMode: "bypassPermissions"),
            workspacePath: ProjectSidebarPresentation.normalizedPath(for: repository), projectID: project.id,
            startsInNewWorktree: true)
        destination.parentTaskID = parent
        let schedule = ScheduledTask(name: "Nightly", prompt: "  Run the nightly checks.  ",
                                     trigger: .daily(ScheduleTime(hour: 22, minute: 0)), destination: destination)

        let submission = try model.scheduledSubmission(for: schedule, at: date(16, 22)).get()
        XCTAssertEqual(submission.harness, .claudeCode)
        XCTAssertEqual(submission.runtimeURL, URL(filePath: "/usr/bin/true"))
        XCTAssertNil(submission.connection, "The harness's own login")
        XCTAssertEqual(submission.projectID, project.id)
        XCTAssertTrue(submission.startsInNewWorktree)
        XCTAssertEqual(submission.prompt, "Run the nightly checks.")
        XCTAssertEqual(submission.providerOptions, [
            ClaudeLaunchOption.model: "claude-opus-5-5", ClaudeLaunchOption.effort: "high",
            ClaudeLaunchOption.permissionMode: "bypassPermissions",
        ])
        XCTAssertFalse(submission.selectsTask)
        XCTAssertNil(submission.parentTaskID, "A parent that is not in Yardlet is left out")
        XCTAssertEqual(submission.titleOrigin, .manual)
        XCTAssertTrue(submission.title.hasPrefix("Nightly · "))

        var gone = schedule
        gone.destination.workspacePath = root.appending(path: "missing").path
        XCTAssertNotNil(model.scheduledSubmission(for: gone, at: date(16, 22)).failureMessage)
        var unknownAccount = schedule
        unknownAccount.destination.accountID = "no-such-account"
        XCTAssertNotNil(model.scheduledSubmission(for: unknownAccount, at: date(16, 22)).failureMessage)
        var noRuntime = schedule
        noRuntime.destination.harness = .codex
        XCTAssertNotNil(model.scheduledSubmission(for: noRuntime, at: date(16, 22)).failureMessage)
        var chat = schedule
        chat.destination.workspacePath = nil
        let chatSubmission = try model.scheduledSubmission(for: chat, at: date(16, 22)).get()
        XCTAssertNil(chatSubmission.workspaceURL)
        XCTAssertFalse(chatSubmission.startsInNewWorktree, "A chat has no repository for a worktree")

        model.runtimeSelections.select(URL(filePath: "/usr/bin/true"), for: .codex)
        let old = try JSONDecoder().decode(ScheduleDestination.self, from: Data(#"""
            {"mode":"newTask","harness":"codex","modelChoice":{"model":"gpt-6","effort":"high"},"startsInNewWorktree":false}
            """#.utf8))
        XCTAssertNil(old.modelChoice?.permissionMode)
        var codex = ScheduledTask(name: "Sweep", prompt: "Go.", trigger: .daily(ScheduleTime(hour: 2, minute: 0)),
                                  destination: old)
        let selection = CodexModelSelection(model: "gpt-6", reasoningEffort: "high", serviceTier: nil)
        let plain = try model.scheduledSubmission(for: codex, at: date(16, 22)).get().providerOptions
        XCTAssertEqual(Set(plain.keys), [CodexModelSelection.storageKey])
        XCTAssertEqual(CodexModelSelection.restored(from: plain), selection)
        codex.destination.modelChoice?.permissionMode = CodexRunLocation.dangerFullAccess.rawValue
        let reread = try JSONDecoder().decode(ScheduledTask.self, from: JSONEncoder().encode(codex))
        XCTAssertEqual(reread, codex)
        let full = try model.scheduledSubmission(for: reread, at: date(16, 22)).get().providerOptions
        XCTAssertEqual(Set(full.keys), [CodexModelSelection.storageKey, CodexRunLocation.storageKey])
        XCTAssertEqual(CodexModelSelection.restored(from: full), selection)
        XCTAssertEqual(full[CodexRunLocation.storageKey], CodexRunLocation.dangerFullAccess.rawValue)
        codex.destination.modelChoice?.permissionMode = "workspaceWrite"
        XCTAssertEqual(codex.destination.modelChoice?.permissionName(for: .codex), L10n.string("Ask for approval"))
        let earlier = try model.scheduledSubmission(for: codex, at: date(16, 22)).get().providerOptions
        XCTAssertEqual(Set(earlier.keys), [CodexModelSelection.storageKey])
    }

    func testACodexRunsThreadStartsWithTheSchedulesPermission() async throws {
        let executable = root.appending(path: "codex")
        try Data("#!/bin/sh\nprintf 'codex-cli 0.163.0\\n'\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        func thread(_ id: String) -> JSONValue { .object(["thread": .object(["id": .string(id)])]) }
        func turn(_ id: String) -> JSONValue { .object(["turn": .object(["id": .string(id)])]) }
        let transport = FakeCodexTransport(responses: [
            "initialize": [.object(["platformOs": .string("macos")])],
            "thread/start": [thread("thread-full"), thread("thread-default")],
            "turn/start": [turn("turn-full"), turn("turn-default")]
        ])
        let adapter = YHPCodexCompatibilityAdapter(adapter: CodexAdapter(executableURL: executable, transport: transport),
                                                   manifest: HarnessProtocolCompatibilityManifest.codex())
        let defaults = SuggestionVolatileDefaults()
        let runtimes = RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false, loadsPersistedSelections: false)
        runtimes.select(executable, for: .codex)
        let clock = Clock(date(16, 20))
        let model = AppModel(
            store: SessionStore(repository: InMemorySessionRepository()), runtimeSelections: runtimes,
            registry: HarnessRegistry { _, _ in adapter }, preferences: defaults,
            codexHistorySelectionRepository: UserDefaultsCodexHistorySelectionRepository(defaults: defaults),
            chatWorkspaceHome: root.appending(path: "home", directoryHint: .isDirectory),
            sessionTitleResolver: { _ in nil }, sessionTitleRetryCount: 0, restoresIndexOnLaunch: false)
        model.scheduledTasks.now = { clock.now }
        model.scheduledTasks.calendar = { [seoul] in seoul }
        let project = model.projects.ensureProject(forRoot: try folder("app"), name: "App")
        var full = dailySchedule(project: project, prompt: "Sweep stale branches.")
        full.destination.harness = .codex
        full.destination.modelChoice = NewTaskModelChoice(model: nil, permissionMode: CodexRunLocation.dangerFullAccess.rawValue)
        var plain = dailySchedule(project: project, prompt: "Summarize the open issues.")
        plain.destination.harness = .codex
        model.scheduledTasks.create(full)
        await model.scheduledTasks.runNow(full.id)
        try await waitUntil { await transport.requestMethods.filter { $0 == "turn/start" }.count == 1 }
        model.scheduledTasks.create(plain)
        await model.scheduledTasks.runNow(plain.id)
        try await waitUntil { await transport.requestMethods.filter { $0 == "turn/start" }.count == 2 }

        let requests = await transport.requests
        let starts = requests.filter { $0.method == "thread/start" }
        let turns = requests.filter { $0.method == "turn/start" }
        for request in [starts.first, turns.first] {
            XCTAssertEqual(request?.params["permissions"]?.stringValue, ":danger-full-access")
            XCTAssertEqual(request?.params["approvalPolicy"]?.stringValue, "never")
        }
        for request in [starts.last, turns.last] {
            XCTAssertEqual(request?.params["permissions"]?.stringValue, ":workspace")
            XCTAssertEqual(request?.params["approvalPolicy"]?.stringValue, "on-request")
            XCTAssertEqual(request?.params["approvalsReviewer"]?.stringValue, "user")
        }
        let runTask = try XCTUnwrap(model.scheduledTasks.schedule(id: full.id)?.state.runs.first?.taskID)
        let task = try XCTUnwrap(model.store.sessions.first { $0.id == runTask })
        XCTAssertEqual(task.providerOptions[CodexRunLocation.storageKey], CodexRunLocation.dangerFullAccess.rawValue,
                       "The task keeps it, so its composer and a resume show and send the same")
        await model.shutdown()
    }

    func testCodexNewTaskWithCreditsNeedsOneConfirmationBeforeStartingItsThread() async throws {
        let adapter = SuggestionRecordingAdapter()
        let store = ProviderConnectionStore()
        store.usesFixtureSnapshots = true
        let model = makeModel(adapter: adapter, connections: store, clock: Clock(date(16, 20)))
        let usage = HarnessAccountBroker.codexRateLimitUsage(from: .object(["rateLimits": .object([
            "credits": .object(["hasCredits": .bool(true)]),
            "primary": .object(["usedPercent": .integer(100), "resetsAt": .number(Date().timeIntervalSince1970 + 3600)])
        ])]))
        store.publishDefaults([HarnessAccountSnapshot(id: "codex", harness: .codex, providerID: nil,
            state: .signedIn, accountLabel: "work@example.test", detail: "", credentialOwner: "", checkedAt: Date(),
            usage: usage, canLogin: false, canLogout: false)])
        let home = model.composerDrafts.home
        home.chooseChat()
        home.harness = .codex
        home.text = "Review this"
        let runtime = URL(filePath: "/usr/bin/true")
        let first = try XCTUnwrap(home.beginSubmission(runtimeURL: runtime))
        do {
            _ = try await model.createTask(first)
            XCTFail("Expected a held draft")
        } catch let limit as PlanLimit {
            home.hold(first, at: limit)
        }
        XCTAssertTrue(model.store.sessions.isEmpty)
        XCTAssertEqual(home.text, "Review this")
        let limit = try XCTUnwrap(home.planLimit(in: store))
        XCTAssertTrue(limit.hasCredits)
        home.text = " \n "
        XCTAssertNil(home.planLimit(in: store))
        home.text = "Review this"
        var confirmed = try XCTUnwrap(home.beginSubmission(runtimeURL: runtime))
        confirmed.approvedLimit = limit
        let created = try await model.createTask(confirmed)
        let task = try XCTUnwrap(created)
        home.complete(confirmed, succeeded: true)
        XCTAssertTrue(home.text.isEmpty)
        let prompts = await adapter.prompts
        XCTAssertEqual(prompts, ["Review this"])
        model.composerDrafts.tasks.draft(for: task.id).text = "Next"
        XCTAssertNil(model.sendDraft(of: task))
        await model.shutdown()
    }

    func testExhaustedPlanHoldsTheDraftAndNeverGrantsTheQueueOrScheduleAnOverride() async throws {
        let adapter = SuggestionRecordingAdapter()
        let accounts = try claudeAccounts(shared: ["work"], separate: [])
        let model = makeModel(adapter: adapter, connections: accounts.store, clock: Clock(date(16, 20)))
        model.runtimeSelections.select(accounts.cli, for: .claudeCode)
        accounts.read("work", used: 1, resetsIn: 4)
        let schedule = ScheduledTask(name: "Nightly", prompt: "Run checks",
            trigger: .daily(ScheduleTime(hour: 22, minute: 0)),
            destination: ScheduleDestination(harness: .claudeCode, accountID: "work"))
        model.scheduledTasks.create(schedule)
        let result = await model.startScheduledRun(schedule, trigger: .scheduled, slot: nil)
        guard case let .failed(reason, _) = result else { return XCTFail("The run should have stopped") }
        let reset = try XCTUnwrap(accounts.store.snapshots["work"]?.usage.first?.resetsAt)
        XCTAssertTrue(reason.contains(" 0%") && reason.contains(ProviderNoticeText.resetTime(reset)), reason)
        XCTAssertTrue(model.store.sessions.isEmpty)
        let task = try await model.store.createSession(harness: .claudeCode, workspaceURL: try folder("held"),
            runtimeExecutableURL: accounts.cli, title: "Check", providerSessionID: UUID().uuidString, connection: accounts["work"])
        let draft = model.composerDrafts.tasks.draft(for: task.id)
        draft.text = "Send this once"
        XCTAssertNil(model.sendDraft(of: task))
        XCTAssertEqual(draft.text, "Send this once")
        let limit = try XCTUnwrap(model.planLimit(for: task))
        let first = await model.deliverAutoFix("Check failures", to: task.id)
        XCTAssertFalse(first)
        XCTAssertEqual(model.errorBySessionID[task.id], limit.message)
        let count = model.transcriptBySessionID[task.id]?.count
        let repeated = await model.deliverAutoFix("Check failures", to: task.id)
        XCTAssertFalse(repeated)
        XCTAssertEqual(model.transcriptBySessionID[task.id]?.count, count)
        let queued = QueuedFollowUp(draft: CodexComposerDraft("Scheduled"))
        model.followUps.append(queued, to: task.id)
        model.scheduleFollowUpDrain(for: task.id)
        try await waitUntil { model.followUps.item(queued.id, in: task.id)?.state == .failed }
        XCTAssertEqual(model.followUps.item(queued.id, in: task.id)?.failureMessage, limit.message)
        let before = await adapter.prompts
        XCTAssertTrue(before.isEmpty)
        let sending = try XCTUnwrap(model.sendDraft(of: task, allowing: limit))
        await sending.value
        draft.text = "Another message"
        XCTAssertNil(model.sendDraft(of: task))
        let after = await adapter.prompts
        XCTAssertEqual(after, ["Send this once"])
        await model.shutdown()
    }

    func testARunWhoseAccountIsNearlySpentStartsOnTheAccountAutomaticAssignmentPicks() async throws {
        let clock = Clock(date(16, 20))
        let accounts = try claudeAccounts(shared: ["work", "roomy"], separate: ["own"])
        let model = makeModel(connections: accounts.store, clock: clock)
        accounts.read("work", used: 1)
        accounts.read("roomy", used: 0.1)
        accounts.read("own", used: 0)
        let modelChoice = NewTaskModelChoice(model: "claude-opus-5-5")
        model.scheduledTasks.create(ScheduledTask(name: "Nightly", prompt: "Run the nightly checks.",
            trigger: .daily(ScheduleTime(hour: 22, minute: 0)),
            destination: ScheduleDestination(harness: .claudeCode, accountID: "work", modelChoice: modelChoice)))
        let id = try XCTUnwrap(model.scheduledTasks.schedules.first?.id)
        func latestRun() async throws -> (ScheduledTaskRun, SessionRecord) {
            let run = try XCTUnwrap(model.scheduledTasks.schedule(id: id)?.state.runs.first)
            XCTAssertEqual(run.outcome, .started, run.failure ?? "")
            let task = try XCTUnwrap(model.store.sessions.first { $0.id == run.taskID })
            try await model.store.updateSession(id: task.id, status: .completed)
            return (run, task)
        }

        await model.scheduledTasks.runNow(id)
        var (run, task) = try await latestRun()
        XCTAssertEqual(task.connection, accounts["roomy"], "An account with room, not the one left out of automatic assignment")
        XCTAssertEqual(run.account?.accountID, "roomy")
        XCTAssertEqual(run.account?.replacedAccountName, "work@example.test")
        XCTAssertEqual(run.account?.basis, .headroom)
        XCTAssertEqual(model.accountAssignments.assignment(for: task.id), run.account, "The task's hover card says it too")
        let row = try XCTUnwrap(ScheduledRunRow.rows(for: try XCTUnwrap(model.scheduledTasks.schedule(id: id)),
                                                     task: { _ in task }).first)
        let line = try XCTUnwrap(row.switchLine)
        XCTAssertTrue(line.contains("roomy@example.test") && line.contains("work@example.test"), line)
        XCTAssertTrue(row.detailText.hasSuffix(line), row.detailText)
        XCTAssertEqual(model.scheduledTasks.schedule(id: id)?.destination.accountID, "work", "The schedule keeps its own account")

        accounts.read("work", used: 0.5)
        await model.scheduledTasks.runNow(id)
        (run, task) = try await latestRun()
        XCTAssertEqual(task.connection, accounts["work"])
        XCTAssertNil(run.account)
        XCTAssertNil(model.accountAssignments.assignment(for: task.id))

        accounts.read("work", used: 0.95, resetsIn: 4)
        accounts.read("roomy", used: 0.97, resetsIn: 1)
        await model.scheduledTasks.runNow(id)
        (run, task) = try await latestRun()
        XCTAssertEqual(task.connection, accounts["roomy"])
        XCTAssertEqual(run.account?.basis, .nearlySpent)
        XCTAssertNotNil(run.account?.freesUpAt)
        accounts.read("roomy", used: 0.97, resetsIn: 5)
        await model.scheduledTasks.runNow(id)
        (run, task) = try await latestRun()
        XCTAssertEqual(task.connection, accounts["work"], "Its own account frees up first")
        XCTAssertNil(run.account)
        await model.shutdown()
    }

    func testAContinuingRunMovesItsTaskOffANearlySpentAccountFirst() async throws {
        let adapter = SuggestionRecordingAdapter()
        let clock = Clock(date(16, 20))
        let accounts = try claudeAccounts(shared: ["work", "roomy"], separate: ["own"])
        let model = makeModel(adapter: adapter, connections: accounts.store, clock: clock)
        model.runtimeSelections.select(accounts.cli, for: .claudeCode)
        accounts.read("work", used: 0.97)
        accounts.read("roomy", used: 0.2)
        accounts.read("own", used: 0.97)
        let project = try folder("release")
        func continuing(_ account: String) async throws -> (SessionRecord, UUID) {
            let task = try await model.store.createSession(
                harness: .claudeCode, workspaceURL: project, runtimeExecutableURL: accounts.cli,
                title: "Release watch on \(account)", providerSessionID: UUID().uuidString.lowercased(),
                connection: accounts[account])
            var destination = ScheduleDestination(harness: .claudeCode)
            destination.mode = .continueTask
            destination.targetTaskID = task.id
            let schedule = ScheduledTask(name: "Heartbeat \(account)", prompt: "Any new failures since last time?",
                                         trigger: .interval(hours: 2, anchor: date(16, 22), days: []),
                                         destination: destination)
            model.scheduledTasks.create(schedule)
            return (task, schedule.id)
        }

        let (moving, movingSchedule) = try await continuing("work")
        await model.scheduledTasks.runNow(movingSchedule)
        var run = try XCTUnwrap(model.scheduledTasks.schedule(id: movingSchedule)?.state.runs.first)
        XCTAssertEqual(run.outcome, .started, run.failure ?? "")
        let moved = try XCTUnwrap(model.store.sessions.first { $0.id == moving.id })
        XCTAssertEqual(moved.connection, accounts["roomy"])
        XCTAssertEqual(moved.providerSessionID, moving.providerSessionID, "The same conversation goes on")
        XCTAssertEqual(run.account?.accountID, "roomy")
        XCTAssertEqual(run.account?.replacedAccountName, "work@example.test")
        XCTAssertEqual(model.accountAssignments.assignment(for: moving.id), run.account)
        var prompts = await adapter.prompts
        XCTAssertEqual(prompts, ["Any new failures since last time?"], "Sent after the move")

        let (staying, stayingSchedule) = try await continuing("own")
        await model.scheduledTasks.runNow(stayingSchedule)
        run = try XCTUnwrap(model.scheduledTasks.schedule(id: stayingSchedule)?.state.runs.first)
        XCTAssertEqual(run.outcome, .started, run.failure ?? "")
        XCTAssertNil(run.account)
        XCTAssertEqual(model.store.sessions.first { $0.id == staying.id }?.connection, accounts["own"],
                       "No other account shares its history")
        XCTAssertNil(model.errorBySessionID[staying.id])
        prompts = await adapter.prompts
        XCTAssertEqual(prompts.count, 2)

        model.startAccountMoves()
        let (live, liveSchedule) = try await continuing("work")
        await model.scheduledTasks.runNow(liveSchedule)
        run = try XCTUnwrap(model.scheduledTasks.schedule(id: liveSchedule)?.state.runs.first)
        XCTAssertEqual(run.outcome, .started, run.failure ?? "")
        XCTAssertNil(run.account)
        XCTAssertEqual(model.store.sessions.first { $0.id == live.id }?.connection, accounts["work"], "Its cache lives")

        model.preferences.set(false, forKey: AccountMovePreference.key)
        model.followAccountMovePreference()
        let (offLive, offSchedule) = try await continuing("work")
        await model.scheduledTasks.runNow(offSchedule)
        run = try XCTUnwrap(model.scheduledTasks.schedule(id: offSchedule)?.state.runs.first)
        XCTAssertEqual(run.account?.accountID, "roomy")
        XCTAssertEqual(model.store.sessions.first { $0.id == offLive.id }?.connection, accounts["roomy"])
        await model.shutdown()
    }

    func testPausingStopsRunsAndResumingDoesNotCatchUp() async throws {
        let clock = Clock(date(16, 20))
        let center = ScheduledTaskCenter()
        center.now = { clock.now }
        center.calendar = { [seoul] in seoul }
        var started: [Date?] = []
        center.start = { _, _, slot in
            started.append(slot)
            return .started(taskID: UUID())
        }
        center.create(ScheduledTask(name: "Daily", prompt: "Go.", trigger: .daily(ScheduleTime(hour: 9, minute: 0)),
                                    destination: ScheduleDestination(harness: .openCode)))
        let id = try XCTUnwrap(center.schedules.first?.id)
        center.setEnabled(false, for: id)
        clock.now = date(17, 9)
        await center.checkDue()
        XCTAssertTrue(started.isEmpty)
        XCTAssertNil(center.nextRun(of: try XCTUnwrap(center.schedule(id: id))))

        clock.now = date(17, 12)
        center.setEnabled(true, for: id)
        await center.checkDue()
        XCTAssertTrue(started.isEmpty, "The slot passed while paused does not run")
        XCTAssertEqual(center.nextRun(of: try XCTUnwrap(center.schedule(id: id))), date(18, 9))
        clock.now = date(18, 9)
        await center.checkDue()
        XCTAssertEqual(started, [date(18, 9)])

        await center.runNow(id)
        XCTAssertEqual(started, [date(18, 9), nil], "Run now runs outside the trigger")
        XCTAssertEqual(center.schedule(id: id)?.state.lastSlot, date(18, 9), "and leaves the next slot as it was")
        XCTAssertEqual(center.schedule(id: id)?.state.runs.first?.trigger, .manual)
    }

    func testThreeFailedStartsTurnTheScheduleOffWithItsReason() async throws {
        let clock = Clock(date(16, 20))
        let center = ScheduledTaskCenter()
        center.now = { clock.now }
        center.calendar = { [seoul] in seoul }
        center.start = { _, _, _ in .failed("Claude Code is not available in Yardlet.") }
        center.create(ScheduledTask(name: "Daily", prompt: "Go.", trigger: .daily(ScheduleTime(hour: 9, minute: 0)),
                                    destination: ScheduleDestination(harness: .claudeCode)))
        for day in 17...19 {
            clock.now = date(day, 9)
            await center.checkDue()
        }
        let schedule = try XCTUnwrap(center.schedules.first)
        XCTAssertFalse(schedule.isEnabled)
        XCTAssertEqual(schedule.state.stopReason, .repeatedFailures)
        XCTAssertEqual(schedule.state.runs.map(\.failure), Array(repeating: "Claude Code is not available in Yardlet.", count: 3))
        XCTAssertTrue(ScheduleText.status(schedule, nextRun: nil, isStarting: false).contains("3"))
    }

    func testASleepNoNoticeToldOfStillHoldsDueRunsUntilTheComputerSettles() async throws {
        let clock = Clock(date(16, 20))
        let center = ScheduledTaskCenter()
        center.now = { clock.now }
        center.calendar = { [seoul] in seoul }
        var asleep = Duration.zero
        center.timeAsleep = { asleep }
        center.settlingAfterWake = .seconds(600)
        var started: [Date?] = []
        center.start = { _, _, slot in
            started.append(slot)
            return .started(taskID: UUID())
        }
        center.create(ScheduledTask(name: "Daily", prompt: "Go.", trigger: .daily(ScheduleTime(hour: 9, minute: 0)),
                                    destination: ScheduleDestination(harness: .openCode)))
        await center.checkDue()
        asleep += .seconds(12 * 3_600)
        clock.now = date(17, 9, 30)
        await center.checkDue()
        XCTAssertTrue(started.isEmpty, "A wake no notice told of still settles before a run")
        XCTAssertEqual(center.schedules[0].state.wait?.reason, .network)

        center.settlingAfterWake = .zero
        asleep += .seconds(60)
        await center.checkDue()
        XCTAssertEqual(started, [date(17, 9)])
    }

    func testARunThatCouldNotReachTheNetworkRunsAgainOnceItCanWithoutAStrike() async throws {
        let clock = Clock(date(16, 20))
        let center = ScheduledTaskCenter()
        center.now = { clock.now }
        center.calendar = { [seoul] in seoul }
        var isOnline = true
        center.waitReason = { _ in isOnline ? nil : .network }
        var results: [ScheduleStartResult] = []
        var started: [Date?] = []
        center.start = { _, _, slot in
            started.append(slot)
            return results.isEmpty ? .started(taskID: UUID()) : results.removeFirst()
        }
        center.create(ScheduledTask(name: "Daily", prompt: "Go.", trigger: .daily(ScheduleTime(hour: 9, minute: 0)),
                                    destination: ScheduleDestination(harness: .claudeCode)))
        let id = try XCTUnwrap(center.schedules.first?.id)

        results = [.offline("Authentication required")]
        clock.now = date(17, 9)
        await center.checkDue()
        var schedule = try XCTUnwrap(center.schedule(id: id))
        XCTAssertEqual(schedule.state.runs.map(\.isOffline), [true])
        XCTAssertEqual(schedule.state.consecutiveFailures, 0)
        XCTAssertNil(schedule.state.lastSlot, "The slot stays unclaimed")
        XCTAssertEqual(schedule.state.wait?.reason, .network)

        isOnline = false
        clock.now = date(17, 9, 5)
        await center.checkDue()
        XCTAssertEqual(started.count, 1, "Nothing starts while the network is still away")
        isOnline = true
        await center.checkDue()
        schedule = try XCTUnwrap(center.schedule(id: id))
        XCTAssertEqual(started, [date(17, 9), date(17, 9)])
        XCTAssertEqual(schedule.state.runs.map(\.outcome), [.started, .skipped])
        XCTAssertEqual(schedule.state.runs.first?.trigger, .missed)
        XCTAssertEqual(schedule.state.lastSlot, date(17, 9))
        await center.checkDue()
        XCTAssertEqual(started.count, 2, "The slot runs once")

        results = Array(repeating: .offline("Authentication required"), count: 4)
        for minute in 0...3 {
            clock.now = date(18, 9, minute)
            await center.checkDue()
        }
        schedule = try XCTUnwrap(center.schedule(id: id))
        XCTAssertEqual(schedule.state.runs.prefix(4).map(\.outcome), [.failed, .skipped, .skipped, .skipped],
                       "A slot is tried again a few times at most, then it counts as failed")
        XCTAssertEqual(schedule.state.consecutiveFailures, 1)
        XCTAssertEqual(schedule.state.lastSlot, date(18, 9))
        XCTAssertTrue(schedule.isEnabled)
    }

    func testASignInRefusedWhileOfflineSaysSoAndWaitsWhileOnlineItAsksToSignIn() async throws {
        final class Reach: @unchecked Sendable {
            private let lock = NSLock()
            private var answers: [Bool]
            init(_ answers: [Bool]) { self.answers = answers }
            func next() -> Bool { lock.withLock { answers.count > 1 ? answers.removeFirst() : answers[0] } }
        }
        let refusal = "Authentication required"
        let clock = Clock(date(16, 20))
        let model = makeModel(adapter: SuggestionRecordingAdapter(startFailure: refusal), clock: clock)
        let project = model.projects.ensureProject(forRoot: try folder("issues"), name: "Issues")
        model.scheduledTasks.create(dailySchedule(project: project))
        let reach = Reach([true, false, true])
        model.continuations.resolvesHost = { _ in reach.next() }

        clock.now = date(17, 9, 0, 30)
        await model.scheduledTasks.checkDue()
        var schedule = try XCTUnwrap(model.scheduledTasks.schedules.first)
        let held = try XCTUnwrap(schedule.state.runs.first)
        XCTAssertEqual(held.isOffline, true)
        XCTAssertEqual(schedule.state.consecutiveFailures, 0)
        XCTAssertEqual(schedule.state.wait?.reason, .network)
        let unstarted = try XCTUnwrap(held.taskID)
        XCTAssertEqual(model.errorBySessionID[unstarted], ProviderSignIn.offline(.openCode))
        XCTAssertFalse(ProviderSignIn.asksToSignIn(model.errorBySessionID[unstarted] ?? ""),
                       "The name came back right after the refusal, and the run is still told and held as offline")

        model.continuations.resolvesHost = { _ in false }
        await model.scheduledTasks.checkDue()
        XCTAssertEqual(model.scheduledTasks.schedules.first?.state.runs.count, 1, "It waits while the name does not resolve")

        model.continuations.resolvesHost = { _ in true }
        await model.scheduledTasks.checkDue()
        schedule = try XCTUnwrap(model.scheduledTasks.schedules.first)
        let refused = try XCTUnwrap(schedule.state.runs.first)
        XCTAssertEqual(refused.outcome, .failed)
        XCTAssertEqual(refused.failure, refusal, "Online, a refused sign-in is a sign-in to make")
        XCTAssertEqual(schedule.state.consecutiveFailures, 1)
        await model.shutdown()
    }

    func testTheLoopLooksAtOnceAndRunsWhatIsDue() async throws {
        let center = ScheduledTaskCenter()
        let clock = Clock(date(16, 20))
        center.now = { clock.now }
        center.calendar = { [seoul] in seoul }
        var count = 0
        center.start = { _, _, _ in
            count += 1
            return .started(taskID: UUID())
        }
        center.create(ScheduledTask(name: "Soon", prompt: "Go.", trigger: .once(date(16, 21)),
                                    destination: ScheduleDestination(harness: .openCode)))
        clock.now = date(16, 21)
        center.startLoop()
        defer { center.stop() }
        try await waitUntil { count != 0 }
        XCTAssertEqual(count, 1)
        XCTAssertTrue(center.isRunning)
        center.stop()
        XCTAssertFalse(center.isRunning)
    }

    func testSchedulesSurviveARelaunchExactly() throws {
        let file = root.appending(path: ".yardlet/schedules.json")
        let first = ScheduledTaskCenter(repository: FileScheduledTaskRepository(fileURL: file))
        first.now = { Date(timeIntervalSince1970: 1_792_000_000.5) }
        var continuing = ScheduleDestination(harness: .codex)
        continuing.mode = .continueTask
        continuing.targetTaskID = UUID()
        let schedules = [
            ScheduledTask(name: "Daily", prompt: "One\nTwo “quoted”", trigger: .daily(ScheduleTime(hour: 9, minute: 5)),
                          destination: ScheduleDestination(
                              harness: .claudeCode, accountID: "account-1",
                              modelChoice: NewTaskModelChoice(model: "claude-opus-5-5", effort: "high", permissionMode: "plan"),
                              workspacePath: "/tmp/project", projectID: UUID(), startsInNewWorktree: true)),
            ScheduledTask(name: "Weekly", prompt: "Go.", trigger: .weekly(days: [.monday, .thursday], time: ScheduleTime(hour: 7, minute: 0)),
                          destination: continuing, isEnabled: false),
            ScheduledTask(name: "Interval", prompt: "Go.", trigger: .interval(hours: 3, anchor: Date(timeIntervalSince1970: 1_791_999_000), days: [.friday]),
                          destination: ScheduleDestination(harness: .openCode),
                          origin: ScheduleOrigin(app: .codexApp, sourceID: "nightly-sweep")),
            ScheduledTask(name: "Once", prompt: "Go.", trigger: .once(Date(timeIntervalSince1970: 1_792_100_000)),
                          destination: ScheduleDestination(harness: .openCode)),
        ]
        for schedule in schedules { first.create(schedule) }
        let id = try XCTUnwrap(first.schedules.first?.id)
        first.setEnabled(false, for: id)

        let second = ScheduledTaskCenter(repository: FileScheduledTaskRepository(fileURL: file))
        XCTAssertEqual(second.schedules, first.schedules)
        XCTAssertEqual(second.schedules.count, 4)

        try Data("{\"version\": 2, \"schedules\": []}".utf8).write(to: file)
        let third = ScheduledTaskCenter(repository: FileScheduledTaskRepository(fileURL: file))
        XCTAssertTrue(third.schedules.isEmpty)
        let aside = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
            .filter { $0.hasPrefix("schedules-unreadable-") }
        XCTAssertEqual(aside.count, 1)
    }

    func testTheEditorDraftMakesTheScheduleItShows() throws {
        let now = date(17, 2, 30)
        let project = Project(name: "App", primaryRoot: try folder("app"))
        var draft = ScheduleDraft(now: now, calendar: seoul, place: .project(project.id), harness: .claudeCode,
                                  accountID: "account-1", modelChoice: NewTaskModelChoice(model: nil, permissionMode: "plan"),
                                  startsInNewWorktree: true)
        XCTAssertEqual(draft.problem(now: now, calendar: seoul), L10n.string("Write what each run asks."))
        draft.prompt = "  Check the nightly build.\nThen report.  "
        XCTAssertNil(draft.problem(now: now, calendar: seoul))
        XCTAssertEqual(draft.nextRun(now: now, calendar: seoul), date(17, 9), "Daily at nine by default")

        let made = draft.schedule(projects: [project], existing: nil, now: now, calendar: seoul)
        XCTAssertEqual(made.name, "Check the nightly build.", "Named after the instructions when left empty")
        XCTAssertEqual(made.prompt, "Check the nightly build.\nThen report.")
        XCTAssertEqual(made.destination.projectID, project.id)
        XCTAssertEqual(made.destination.workspacePath, ProjectSidebarPresentation.normalizedPath(for: project.primaryRoot))
        XCTAssertTrue(made.destination.startsInNewWorktree)
        XCTAssertEqual(made.destination.accountID, "account-1")
        XCTAssertEqual(made.destination.modelChoice?.permissionMode, "plan")

        draft.kind = .interval
        draft.intervalHours = 3
        guard case let .interval(hours, anchor, days) = draft.trigger(now: now, calendar: seoul) else {
            return XCTFail("An interval")
        }
        XCTAssertEqual(hours, 3)
        XCTAssertEqual(anchor, date(17, 0), "Counted from midnight, as cron's */3 hours are")
        XCTAssertEqual(days, [])
        XCTAssertEqual(draft.nextRun(now: now, calendar: seoul), date(17, 3))
        draft.intervalHours = 0
        XCTAssertEqual(draft.problem(now: now, calendar: seoul), L10n.string("Schedules run at most once an hour."))
        draft.kind = .weekly
        draft.days = []
        XCTAssertEqual(draft.problem(now: now, calendar: seoul), L10n.string("Choose at least one day."))
        draft.kind = .once
        draft.onceAt = date(17, 1)
        XCTAssertEqual(draft.problem(now: now, calendar: seoul), L10n.string("Choose a time that has not passed."))
        draft.kind = .daily
        draft.mode = .continueTask
        XCTAssertEqual(draft.problem(now: now, calendar: seoul), L10n.string("Choose the task to continue."))
        let target = UUID()
        draft.targetTaskID = target
        let continuing = draft.schedule(projects: [project], existing: made, now: now, calendar: seoul, targetHarness: .codex)
        XCTAssertEqual(continuing.id, made.id, "Editing keeps the schedule")
        XCTAssertEqual(continuing.destination.mode, .continueTask)
        XCTAssertEqual(continuing.destination.targetTaskID, target)
        XCTAssertEqual(continuing.destination.harness, .codex, "The continued task's harness")
        XCTAssertNil(continuing.destination.workspacePath)

        let reopened = ScheduleDraft(editing: continuing, now: now, calendar: seoul)
        XCTAssertEqual(reopened.mode, .continueTask)
        XCTAssertEqual(reopened.targetTaskID, target)
        XCTAssertEqual(reopened.kind, .daily)

        let checks = ScheduledTask(name: "Checks", prompt: "Check the queue.", trigger: .weekly(
            days: ScheduleWeekday.weekdays, times: [ScheduleTime(hour: 9, minute: 55), ScheduleTime(hour: 13, minute: 55)]),
                                   destination: ScheduleDestination(harness: .claudeCode))
        let editing = ScheduleDraft(editing: checks, now: now, calendar: seoul)
        XCTAssertEqual(editing.kind, .weekly)
        XCTAssertEqual(editing.times, [ScheduleTime(hour: 9, minute: 55), ScheduleTime(hour: 13, minute: 55)])
        XCTAssertEqual(editing.schedule(projects: [], existing: checks, now: now, calendar: seoul).trigger, checks.trigger,
                       "Saving keeps every time")
        XCTAssertEqual(editing.nextRun(now: now, calendar: seoul), date(19, 9, 55), "Saturday night: Monday's first time")

        var adding = ScheduleDraft(now: now, calendar: seoul)
        adding.addTime()
        XCTAssertEqual(adding.times, [ScheduleTime(hour: 9, minute: 0), ScheduleTime(hour: 10, minute: 0)],
                       "Add time adds an hour after the latest")
        adding.times = [ScheduleTime(hour: 23, minute: 30), ScheduleTime(hour: 0, minute: 30)]
        adding.addTime()
        XCTAssertEqual(adding.times.last, ScheduleTime(hour: 1, minute: 30), "Past midnight, the first hour not taken")
        XCTAssertEqual(adding.trigger(now: now, calendar: seoul), .daily([
            ScheduleTime(hour: 0, minute: 30), ScheduleTime(hour: 1, minute: 30), ScheduleTime(hour: 23, minute: 30),
        ]), "Saved earliest first")
        for _ in 0..<3 { adding.removeTime(adding.timeRows[0].id) }
        XCTAssertEqual(adding.times, [ScheduleTime(hour: 1, minute: 30)], "The last time stays")

        var rows = ScheduleDraft(now: now, calendar: seoul)
        rows.addTime()
        rows.addTime()
        let ids = rows.timeRows.map(\.id)
        XCTAssertEqual(Set(ids).count, 3)
        rows.removeTime(ids[0])
        XCTAssertEqual(rows.timeRows.map(\.id), Array(ids[1...]))
        XCTAssertEqual(rows.times, [ScheduleTime(hour: 10, minute: 0), ScheduleTime(hour: 11, minute: 0)])
        rows.removeTime(ids[2])
        rows.addTime()
        XCTAssertFalse(ids.contains(rows.timeRows[1].id))
        rows.setTime(ScheduleTime(hour: 8, minute: 15), of: ids[1])
        XCTAssertEqual(rows.times, [ScheduleTime(hour: 8, minute: 15), ScheduleTime(hour: 11, minute: 0)])

        var full = ScheduleDraft(now: now, calendar: seoul, harness: .claudeCode)
        full.prompt = "Check the queue."
        for _ in 0..<30 { full.addTime() }
        XCTAssertEqual(full.times.count, 24, "Add time stops at 24 times")
        XCTAssertEqual(Set(full.times).count, 24, "Each of them once")
        XCTAssertNil(full.problem(now: now, calendar: seoul))
        full.times += [ScheduleTime(hour: 9, minute: 30)]
        XCTAssertEqual(full.problem(now: now, calendar: seoul), L10n.string("Schedules run at most once an hour."))
        full.times = []
        XCTAssertEqual(full.problem(now: now, calendar: seoul), L10n.string("Choose a time."))

        full.times = [ScheduleTime(hour: 9, minute: 0), ScheduleTime(hour: 9, minute: 30)]
        XCTAssertEqual(full.problem(now: now, calendar: seoul), L10n.string("Schedules run at most once an hour."))
        full.times = [ScheduleTime(hour: 0, minute: 15), ScheduleTime(hour: 23, minute: 0)]
        XCTAssertNil(full.problem(now: now, calendar: seoul))
        full.addTime()
        XCTAssertEqual(full.times.last, ScheduleTime(hour: 2, minute: 0), "0:00 and 1:00 are less than an hour from 0:15")
        XCTAssertNil(full.problem(now: now, calendar: seoul))
    }

    func testTheQuitConfirmationSaysSchedulesWaitForYardlet() {
        let running = SessionRecord(harness: .claudeCode, workspaceURL: root, runtimeExecutableURL: URL(filePath: "/usr/bin/true"),
                                    title: "Long refactor", status: .running)
        let line = L10n.format("%lld scheduled tasks do not run while Yardlet is closed.", Int64(2))
        XCTAssertTrue(QuitConfirmation(active: [running], continuing: [], enabledSchedules: 2).message.hasSuffix(line))
        XCTAssertFalse(QuitConfirmation(active: [running], continuing: []).message.contains(line))
    }

    func testScheduleTimesReadInTheTimeZoneAndLocaleOfNow() throws {
        let original = NSTimeZone.default
        defer { NSTimeZone.default = original }
        func calendar(in zone: String) throws -> Calendar {
            var calendar = Calendar.current
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            return calendar
        }
        let date = Date(timeIntervalSince1970: 1_600_000_000)
        let now = Date(timeIntervalSince1970: 1_792_158_000)
        NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: "Asia/Seoul"))
        let inSeoul = ScheduleText.moment(date, relativeTo: now, calendar: .autoupdatingCurrent)
        XCTAssertEqual(inSeoul, ScheduleText.moment(date, relativeTo: now, calendar: try calendar(in: "Asia/Seoul")))
        NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let inNewYork = ScheduleText.moment(date, relativeTo: now, calendar: .autoupdatingCurrent)
        XCTAssertNotEqual(inNewYork, inSeoul)
        XCTAssertEqual(inNewYork, ScheduleText.moment(date, relativeTo: now, calendar: try calendar(in: "America/New_York")))

        let formatters = ScheduleDateFormatters.shared
        let kept = formatters.formatter(.time, calendar: .autoupdatingCurrent)
        XCTAssertTrue(kept === formatters.formatter(.time, calendar: .autoupdatingCurrent))
        NotificationCenter.default.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        XCTAssertFalse(kept === formatters.formatter(.time, calendar: .autoupdatingCurrent),
                       "A locale change makes the formatters again")
    }

    func testImportingTheSameScheduleTwiceAddsItOnce() {
        let clock = Clock(date(16, 20))
        let center = ScheduledTaskCenter()
        center.now = { clock.now }
        let origin = ScheduleOrigin(app: .claudeApp, sourceID: "morning-check")
        let item = ScheduledTask(name: "Morning", prompt: "Go.", trigger: .once(date(17, 9, 30)),
                                 destination: ScheduleDestination(harness: .claudeCode), origin: origin)
        let past = ScheduledTask(name: "Yesterday", prompt: "Go.", trigger: .once(date(15, 9)),
                                 destination: ScheduleDestination(harness: .claudeCode),
                                 origin: ScheduleOrigin(app: .claudeApp, sourceID: "yesterday"))
        XCTAssertEqual(center.add(imported: [item, past]).count, 2)
        XCTAssertEqual(center.add(imported: [item]).count, 0)
        XCTAssertEqual(center.schedules.count, 2)
        XCTAssertTrue(center.isImported(origin))
        let imported = try? XCTUnwrap(center.schedules.first { $0.origin == origin })
        XCTAssertEqual(imported?.state.scanFloor, date(16, 20), "Nothing before the import runs late")
        XCTAssertTrue(imported?.isEnabled == true)
        let ended = center.schedules.first { $0.origin?.sourceID == "yesterday" }
        XCTAssertEqual(ended?.isEnabled, false)
        XCTAssertEqual(ended?.state.stopReason, .expired, "A past one-off comes in ended, never to run")
    }

    func testBrowserProfileSurvivesEncodingAndOldSchedulesDecodeWithoutIt() throws {
        var destination = ScheduleDestination(harness: .claudeCode)
        destination.browserProfile = "temporary"
        let withProfile = ScheduledTask(name: "P", prompt: "Go.", trigger: .once(date(17, 9)),
                                        destination: destination)
        let file = root.appending(path: ".yardlet/schedules-bp.json")
        let center = ScheduledTaskCenter(repository: FileScheduledTaskRepository(fileURL: file))
        center.now = { self.date(16, 20) }
        center.create(withProfile)
        let reloaded = ScheduledTaskCenter(repository: FileScheduledTaskRepository(fileURL: file))
        XCTAssertEqual(reloaded.schedules.first?.destination.browserProfile, "temporary",
                       "browserProfile survives a round trip")

        let old = """
        {"version":1,"schedules":[{"id":"00000000-0000-0000-0000-000000000001","name":"Old",\
        "prompt":"Go.","trigger":{"once":"2026-10-17T00:00:00Z"},"destination":{"harness":"claude_code"},\
        "isEnabled":true,"createdAt":"2026-10-16T11:00:00Z","state":{}}]}
        """
        try Data(old.utf8).write(to: file)
        let loaded = ScheduledTaskCenter(repository: FileScheduledTaskRepository(fileURL: file))
        XCTAssertNil(loaded.schedules.first?.destination.browserProfile,
                     "a schedule saved before browserProfile was added decodes without it")
    }

    func testTheEditorDraftRoundTripsBrowserProfile() throws {
        let now = date(17, 2, 30)
        var destination = ScheduleDestination(harness: .claudeCode)
        destination.browserProfile = UUID().uuidString
        let schedule = ScheduledTask(name: "With profile", prompt: "Check.", trigger: .daily(ScheduleTime(hour: 9, minute: 0)),
                                     destination: destination)
        let draft = ScheduleDraft(editing: schedule, now: now, calendar: seoul)
        XCTAssertEqual(draft.browserProfile, destination.browserProfile)
        let rebuilt = draft.schedule(projects: [], existing: schedule, now: now, calendar: seoul)
        XCTAssertEqual(rebuilt.destination.browserProfile, destination.browserProfile,
                       "the editor preserves the browser profile through a round trip")
    }

    func testANewTaskRunAppliesTheSchedulesBrowserProfile() async throws {
        let adapter = SuggestionRecordingAdapter()
        let clock = Clock(date(16, 20))
        let model = makeModel(adapter: adapter, clock: clock)
        let project = model.projects.ensureProject(forRoot: try folder("profiles"))
        let profiles = BrowserTaskProfiles(root: try folder("browser"))
        XCTAssertNotNil(profiles.shareEarlierProfiles(setAside: try folder("aside")) { _ in [] })
        model.scheduledTasks.browserProfiles = profiles
        let named = try XCTUnwrap(profiles.addNamedProfile(name: "Work"))

        var destination = ScheduleDestination(
            harness: .openCode,
            workspacePath: ProjectSidebarPresentation.normalizedPath(for: project.primaryRoot),
            projectID: project.id)
        destination.browserProfile = named.id.uuidString
        model.scheduledTasks.create(ScheduledTask(
            name: "Named run", prompt: "Go.", trigger: .daily(ScheduleTime(hour: 9, minute: 0)),
            destination: destination))

        clock.now = date(17, 9, 0, 30)
        await model.scheduledTasks.checkDue()
        let run = try XCTUnwrap(model.scheduledTasks.schedules.first?.state.runs.first)
        XCTAssertEqual(run.outcome, .started)
        let taskID = try XCTUnwrap(run.taskID)
        XCTAssertEqual(profiles.effectiveChoice(for: taskID), .named(named.id),
                       "the run's task inherits the schedule's named profile")

        var tempDest = destination
        tempDest.browserProfile = "temporary"
        model.scheduledTasks.create(ScheduledTask(
            name: "Temp run", prompt: "Go temp.", trigger: .daily(ScheduleTime(hour: 10, minute: 0)),
            destination: tempDest))
        clock.now = date(17, 10, 0, 30)
        await model.scheduledTasks.checkDue()
        let tempSchedule = try XCTUnwrap(model.scheduledTasks.schedules.first { $0.name == "Temp run" })
        let tempRun = try XCTUnwrap(tempSchedule.state.runs.first)
        XCTAssertEqual(tempRun.outcome, .started)
        let tempTaskID = try XCTUnwrap(tempRun.taskID)
        XCTAssertEqual(profiles.effectiveChoice(for: tempTaskID), .temporary,
                       "a temporary browser profile is applied to the run's task")

        var sharedDest = destination
        sharedDest.browserProfile = nil
        model.scheduledTasks.create(ScheduledTask(
            name: "Shared run", prompt: "Go shared.", trigger: .daily(ScheduleTime(hour: 11, minute: 0)),
            destination: sharedDest))
        clock.now = date(17, 11, 0, 30)
        await model.scheduledTasks.checkDue()
        let sharedSchedule = try XCTUnwrap(model.scheduledTasks.schedules.first { $0.name == "Shared run" })
        let sharedRun = try XCTUnwrap(sharedSchedule.state.runs.first)
        XCTAssertEqual(sharedRun.outcome, .started)
        let sharedTaskID = try XCTUnwrap(sharedRun.taskID)
        XCTAssertEqual(profiles.effectiveChoice(for: sharedTaskID), .shared,
                       "a nil browser profile falls back to shared")
        await model.shutdown()
    }

    func testADeletedNamedProfileFallsBackToSharedInExecution() async throws {
        let adapter = SuggestionRecordingAdapter()
        let clock = Clock(date(16, 20))
        let model = makeModel(adapter: adapter, clock: clock)
        let project = model.projects.ensureProject(forRoot: try folder("profiles2"))
        let profiles = BrowserTaskProfiles(root: try folder("browser2"))
        XCTAssertNotNil(profiles.shareEarlierProfiles(setAside: try folder("aside2")) { _ in [] })
        model.scheduledTasks.browserProfiles = profiles
        let named = try XCTUnwrap(profiles.addNamedProfile(name: "Gone"))
        let deletedID = named.id
        profiles.removeNamedProfile(deletedID)

        var destination = ScheduleDestination(
            harness: .openCode,
            workspacePath: ProjectSidebarPresentation.normalizedPath(for: project.primaryRoot),
            projectID: project.id)
        destination.browserProfile = deletedID.uuidString
        model.scheduledTasks.create(ScheduledTask(
            name: "Deleted profile", prompt: "Go.", trigger: .daily(ScheduleTime(hour: 9, minute: 0)),
            destination: destination))

        clock.now = date(17, 9, 0, 30)
        await model.scheduledTasks.checkDue()
        let run = try XCTUnwrap(model.scheduledTasks.schedules.first?.state.runs.first)
        XCTAssertEqual(run.outcome, .started)
        let taskID = try XCTUnwrap(run.taskID)
        XCTAssertEqual(profiles.effectiveChoice(for: taskID), .shared,
                       "a deleted named profile UUID falls back to shared")
        await model.shutdown()
    }

    func testCreateTaskFailureRollsBackBrowserProfileChoice() async throws {
        let reason = "OpenCode could not start: the stand-in refused."
        let clock = Clock(date(16, 20))
        let model = makeModel(adapter: SuggestionRecordingAdapter(startFailure: reason), clock: clock)
        let project = model.projects.ensureProject(forRoot: try folder("rollback"))
        let profiles = BrowserTaskProfiles(root: try folder("browser3"))
        XCTAssertNotNil(profiles.shareEarlierProfiles(setAside: try folder("aside3")) { _ in [] })
        model.scheduledTasks.browserProfiles = profiles
        let named = try XCTUnwrap(profiles.addNamedProfile(name: "Grandparent"))
        let grandparent = UUID()
        profiles.choose(.named(named.id), for: grandparent)

        var destination = ScheduleDestination(
            harness: .openCode,
            workspacePath: ProjectSidebarPresentation.normalizedPath(for: project.primaryRoot),
            projectID: project.id)
        destination.browserProfile = "temporary"
        destination.parentTaskID = grandparent
        model.scheduledTasks.create(ScheduledTask(
            name: "Failing", prompt: "Go.", trigger: .daily(ScheduleTime(hour: 9, minute: 0)),
            destination: destination))

        clock.now = date(17, 9, 0, 30)
        await model.scheduledTasks.checkDue()
        let run = try XCTUnwrap(model.scheduledTasks.schedules.first?.state.runs.first)
        XCTAssertEqual(run.outcome, .failed)
        let taskID = try XCTUnwrap(run.taskID)
        XCTAssertEqual(profiles.effectiveChoice(for: taskID), .shared,
                       "forgetChoice rolls back the browser profile after createTask failure")

        let hypotheticalChild = UUID()
        profiles.parentOf = { [taskID, grandparent] id in
            id == hypotheticalChild ? taskID : (id == taskID ? grandparent : nil)
        }
        XCTAssertEqual(profiles.effectiveChoice(for: hypotheticalChild), .named(named.id),
                       "forgetChoice also clears sharedChildren, so a child of the failed task inherits from the grandparent")
        await model.shutdown()
    }

    func testCreateScheduleToolInheritsCallersBrowserProfile() async throws {
        let clock = Clock(date(16, 20))
        let model = makeModel(clock: clock)
        let project = model.projects.ensureProject(forRoot: try folder("inherit"))
        let profiles = BrowserTaskProfiles(root: try folder("browser4"))
        XCTAssertNotNil(profiles.shareEarlierProfiles(setAside: try folder("aside4")) { _ in [] })
        model.scheduledTasks.browserProfiles = profiles
        let named = try XCTUnwrap(profiles.addNamedProfile(name: "Research"))
        let callerTask = try await model.store.createSession(
            harness: .openCode, workspaceURL: project.primaryRoot,
            runtimeExecutableURL: URL(filePath: "/usr/bin/true"), title: "Caller", projectID: project.id)
        profiles.choose(.named(named.id), for: callerTask.id)

        let result = await model.callScheduleTool(
            named: ScheduleToolCatalog.create,
            arguments: .object([
                "prompt": .string("Check the queue."),
                "cronExpression": .string("0 9 * * *"),
            ]),
            callerID: callerTask.id)
        XCTAssertFalse(result.isError, "\(result)")
        let schedule = try XCTUnwrap(model.scheduledTasks.schedules.last)
        XCTAssertEqual(schedule.destination.browserProfile, named.id.uuidString,
                       "create_schedule inherits the caller's named profile via effectiveChoice")

        profiles.choose(.temporary, for: callerTask.id)
        let result2 = await model.callScheduleTool(
            named: ScheduleToolCatalog.create,
            arguments: .object([
                "prompt": .string("Check the nightly build."),
                "cronExpression": .string("0 22 * * *"),
            ]),
            callerID: callerTask.id)
        XCTAssertFalse(result2.isError, "\(result2)")
        let schedule2 = try XCTUnwrap(model.scheduledTasks.schedules.last)
        XCTAssertEqual(schedule2.destination.browserProfile, "temporary",
                       "create_schedule inherits the caller's temporary profile")

        profiles.choose(.shared, for: callerTask.id)
        let result3 = await model.callScheduleTool(
            named: ScheduleToolCatalog.create,
            arguments: .object([
                "prompt": .string("Morning sweep."),
                "cronExpression": .string("0 8 * * *"),
            ]),
            callerID: callerTask.id)
        XCTAssertFalse(result3.isError, "\(result3)")
        let schedule3 = try XCTUnwrap(model.scheduledTasks.schedules.last)
        XCTAssertNil(schedule3.destination.browserProfile,
                     "shared callers leave browserProfile nil")
        await model.shutdown()
    }

    func testUpdateScheduleToolPreservesBrowserProfile() async throws {
        let clock = Clock(date(16, 20))
        let model = makeModel(clock: clock)
        let project = model.projects.ensureProject(forRoot: try folder("update"))
        let profiles = BrowserTaskProfiles(root: try folder("browser5"))
        XCTAssertNotNil(profiles.shareEarlierProfiles(setAside: try folder("aside5")) { _ in [] })
        model.scheduledTasks.browserProfiles = profiles
        let named = try XCTUnwrap(profiles.addNamedProfile(name: "Deploy"))

        var destination = ScheduleDestination(
            harness: .openCode,
            workspacePath: ProjectSidebarPresentation.normalizedPath(for: project.primaryRoot),
            projectID: project.id)
        destination.browserProfile = named.id.uuidString
        model.scheduledTasks.create(ScheduledTask(
            name: "Nightly", prompt: "Run checks.", trigger: .daily(ScheduleTime(hour: 22, minute: 0)),
            destination: destination))
        let scheduleID = try XCTUnwrap(model.scheduledTasks.schedules.first?.id)

        let callerTask = try await model.store.createSession(
            harness: .openCode, workspaceURL: project.primaryRoot,
            runtimeExecutableURL: URL(filePath: "/usr/bin/true"), title: "Editor", projectID: project.id)
        let result = await model.callScheduleTool(
            named: ScheduleToolCatalog.update,
            arguments: .object([
                "scheduleId": .string(scheduleID.uuidString),
                "prompt": .string("Run the nightly checks thoroughly."),
            ]),
            callerID: callerTask.id)
        XCTAssertFalse(result.isError, "\(result)")
        let updated = try XCTUnwrap(model.scheduledTasks.schedule(id: scheduleID))
        XCTAssertEqual(updated.destination.browserProfile, named.id.uuidString,
                       "updating prompt preserves the existing browserProfile")
        XCTAssertEqual(updated.prompt, "Run the nightly checks thoroughly.")
        await model.shutdown()
    }

    func testRunAgentInheritsBrowserProfileThroughParentOf() throws {
        let profiles = BrowserTaskProfiles(root: try folder("browser6"))
        XCTAssertNotNil(profiles.shareEarlierProfiles(setAside: try folder("aside6")) { _ in [] })
        let named = try XCTUnwrap(profiles.addNamedProfile(name: "Agent"))

        let parent = UUID()
        let runAgent = UUID()
        profiles.parentOf = { $0 == runAgent ? parent : nil }
        profiles.choose(.named(named.id), for: parent)

        XCTAssertEqual(profiles.effectiveChoice(for: runAgent), .named(named.id),
                       "a run_agent child inherits the parent's named profile through parentOf")
        XCTAssertNil(profiles.profile(for: runAgent),
                     "effectiveChoice does not record a choice for the run_agent session")

        let grandchild = UUID()
        profiles.parentOf = {
            switch $0 {
            case runAgent: return parent
            case grandchild: return runAgent
            default: return nil
            }
        }
        XCTAssertEqual(profiles.effectiveChoice(for: grandchild), .named(named.id),
                       "a grandchild inherits through the chain")
    }

    func testExplicitSharedOnParentOverridesGrandparentNamedProfile() throws {
        let profiles = BrowserTaskProfiles(root: try folder("browser7"))
        XCTAssertNotNil(profiles.shareEarlierProfiles(setAside: try folder("aside7")) { _ in [] })
        let named = try XCTUnwrap(profiles.addNamedProfile(name: "Override"))

        let grandparent = UUID(), parent = UUID(), child = UUID()
        profiles.parentOf = { [parent: grandparent, child: parent][$0] }
        profiles.choose(.named(named.id), for: grandparent)
        profiles.choose(.shared, for: parent)

        XCTAssertEqual(profiles.effectiveChoice(for: child), .shared,
                       "explicit shared on a parent stops named profile inheritance from the grandparent")
    }

    func testRemoteBridgeEditPreservesBrowserProfile() async throws {
        let clock = Clock(date(16, 20))
        let model = makeModel(clock: clock)
        let project = model.projects.ensureProject(forRoot: try folder("remote"))
        let profiles = BrowserTaskProfiles(root: try folder("browser8"))
        XCTAssertNotNil(profiles.shareEarlierProfiles(setAside: try folder("aside8")) { _ in [] })
        model.scheduledTasks.browserProfiles = profiles
        let named = try XCTUnwrap(profiles.addNamedProfile(name: "Remote"))

        var destination = ScheduleDestination(
            harness: .openCode,
            workspacePath: ProjectSidebarPresentation.normalizedPath(for: project.primaryRoot),
            projectID: project.id)
        destination.browserProfile = named.id.uuidString
        model.scheduledTasks.create(ScheduledTask(
            name: "Remote editable", prompt: "Check the queue.",
            trigger: .daily(ScheduleTime(hour: 9, minute: 0)),
            destination: destination))
        let scheduleID = try XCTUnwrap(model.scheduledTasks.schedules.first?.id)

        let bridge = AppModelRemoteBridge(model: model)
        let list = try await bridge.scheduledTasks().get()
        let data = try XCTUnwrap(list.first?.definition)
        var supplied = try JSONDecoder().decode(ScheduledTask.self, from: data)
        supplied.name = "Remotely edited"
        let saved = try await bridge.saveScheduledTask(
            scheduleID: scheduleID.uuidString,
            definition: JSONEncoder().encode(supplied),
            settings: [:], confirmed: false).get()
        XCTAssertEqual(saved, scheduleID.uuidString)
        let actual = try XCTUnwrap(model.scheduledTasks.schedule(id: scheduleID))
        XCTAssertEqual(actual.name, "Remotely edited")
        XCTAssertEqual(actual.destination.browserProfile, named.id.uuidString,
                       "a remote edit preserves the host's browserProfile")
        await model.shutdown()
    }

    func testScheduleExecutionDoesNotInheritParentNamedProfile() async throws {
        let adapter = SuggestionRecordingAdapter()
        let clock = Clock(date(16, 20))
        let model = makeModel(adapter: adapter, clock: clock)
        let project = model.projects.ensureProject(forRoot: try folder("override"))
        let profiles = BrowserTaskProfiles(root: try folder("browser9"))
        XCTAssertNotNil(profiles.shareEarlierProfiles(setAside: try folder("aside9")) { _ in [] })
        model.scheduledTasks.browserProfiles = profiles
        let named = try XCTUnwrap(profiles.addNamedProfile(name: "Parent"))
        let parentTask = try await model.store.createSession(
            harness: .openCode, workspaceURL: project.primaryRoot,
            runtimeExecutableURL: URL(filePath: "/usr/bin/true"), title: "Parent", projectID: project.id)
        profiles.choose(.named(named.id), for: parentTask.id)
        profiles.parentOf = { [weak model] id in
            model?.store.sessions.first { $0.id == id }?.startedFromTaskID
        }

        var nilDest = ScheduleDestination(
            harness: .openCode,
            workspacePath: ProjectSidebarPresentation.normalizedPath(for: project.primaryRoot),
            projectID: project.id)
        nilDest.browserProfile = nil
        nilDest.parentTaskID = parentTask.id
        model.scheduledTasks.create(ScheduledTask(
            name: "Nil profile", prompt: "Go.", trigger: .daily(ScheduleTime(hour: 9, minute: 0)),
            destination: nilDest))

        let deletedID = UUID()
        var deletedDest = nilDest
        deletedDest.browserProfile = deletedID.uuidString
        model.scheduledTasks.create(ScheduledTask(
            name: "Deleted profile", prompt: "Go.", trigger: .daily(ScheduleTime(hour: 10, minute: 0)),
            destination: deletedDest))

        clock.now = date(17, 9, 0, 30)
        await model.scheduledTasks.checkDue()
        let nilRun = try XCTUnwrap(model.scheduledTasks.schedules.first { $0.name == "Nil profile" }?.state.runs.first)
        let nilTaskID = try XCTUnwrap(nilRun.taskID)
        XCTAssertEqual(profiles.effectiveChoice(for: nilTaskID), .shared,
                       "nil browserProfile chooses shared even when parentOf leads to a named profile")

        clock.now = date(17, 10, 0, 30)
        await model.scheduledTasks.checkDue()
        let deletedRun = try XCTUnwrap(model.scheduledTasks.schedules.first { $0.name == "Deleted profile" }?.state.runs.first)
        let deletedTaskID = try XCTUnwrap(deletedRun.taskID)
        XCTAssertEqual(profiles.effectiveChoice(for: deletedTaskID), .shared,
                       "a deleted named UUID falls back to shared instead of inheriting from parentOf")
        await model.shutdown()
    }

    func testCreateScheduleToolInheritsFromAncestorWithoutDirectChoice() async throws {
        let clock = Clock(date(16, 20))
        let model = makeModel(clock: clock)
        let project = model.projects.ensureProject(forRoot: try folder("ancestor"))
        let profiles = BrowserTaskProfiles(root: try folder("browser10"))
        XCTAssertNotNil(profiles.shareEarlierProfiles(setAside: try folder("aside10")) { _ in [] })
        model.scheduledTasks.browserProfiles = profiles
        let named = try XCTUnwrap(profiles.addNamedProfile(name: "Ancestor"))

        let parentTask = try await model.store.createSession(
            harness: .openCode, workspaceURL: project.primaryRoot,
            runtimeExecutableURL: URL(filePath: "/usr/bin/true"), title: "Parent", projectID: project.id)
        profiles.choose(.named(named.id), for: parentTask.id)

        let childTask = try await model.store.createSession(
            harness: .openCode, workspaceURL: project.primaryRoot,
            runtimeExecutableURL: URL(filePath: "/usr/bin/true"), title: "Child", projectID: project.id)
        profiles.parentOf = { [parent = parentTask.id, child = childTask.id] id in
            id == child ? parent : nil
        }

        XCTAssertEqual(profiles.effectiveChoice(for: childTask.id), .named(named.id),
                       "the child inherits from its parent before create_schedule")

        let result = await model.callScheduleTool(
            named: ScheduleToolCatalog.create,
            arguments: .object([
                "prompt": .string("Inherited check."),
                "cronExpression": .string("0 9 * * *"),
            ]),
            callerID: childTask.id)
        XCTAssertFalse(result.isError, "\(result)")
        let schedule = try XCTUnwrap(model.scheduledTasks.schedules.last)
        XCTAssertEqual(schedule.destination.browserProfile, named.id.uuidString,
                       "create_schedule inherits the ancestor's named profile through effectiveChoice without a direct choice on the child")
        await model.shutdown()
    }

    func testRunAgentInheritsThroughModelSessionToolsRuns() async throws {
        let clock = Clock(date(16, 20))
        let model = makeModel(clock: clock)
        let project = model.projects.ensureProject(forRoot: try folder("agent"))
        let profiles = BrowserTaskProfiles(root: try folder("browser11"))
        XCTAssertNotNil(profiles.shareEarlierProfiles(setAside: try folder("aside11")) { _ in [] })
        model.scheduledTasks.browserProfiles = profiles
        let named = try XCTUnwrap(profiles.addNamedProfile(name: "Agent"))

        let parentTask = try await model.store.createSession(
            harness: .openCode, workspaceURL: project.primaryRoot,
            runtimeExecutableURL: URL(filePath: "/usr/bin/true"), title: "Host", projectID: project.id)
        profiles.choose(.named(named.id), for: parentTask.id)

        let run = AgentRun(callerID: parentTask.id, hostTaskID: parentTask.id, harness: .openCode,
                           prompt: "Check", workspaceURL: project.primaryRoot, depth: 1)
        model.sessionTools.add(run)

        profiles.parentOf = { [weak model] id in
            if let parent = model?.store.sessions.first(where: { $0.id == id })?.startedFromTaskID {
                return parent
            }
            return model?.sessionTools.runs[id]?.hostTaskID
        }

        XCTAssertEqual(profiles.effectiveChoice(for: run.id), .named(named.id),
                       "a run_agent child inherits the parent's named profile through sessionTools.runs")
        XCTAssertNil(profiles.profile(for: run.id),
                     "effectiveChoice does not record a choice for the run_agent session")

        let grandchild = AgentRun(callerID: run.id, hostTaskID: parentTask.id, harness: .openCode,
                                  prompt: "Sub", workspaceURL: project.primaryRoot, depth: 2)
        model.sessionTools.add(grandchild)
        XCTAssertEqual(profiles.effectiveChoice(for: grandchild.id), .named(named.id),
                       "a grandchild inherits through the chain via sessionTools.runs")
        await model.shutdown()
    }
}

extension ScheduledTaskTests {
    fileprivate struct ClaudeAccounts {
        let store: ProviderConnectionStore
        let cli: URL
        let connections: [String: ProviderConnection]

        subscript(_ name: String) -> ProviderConnection? { connections[name] }

        @MainActor func read(_ name: String, used: Double, resetsIn hours: Double = 4) {
            guard let connection = connections[name] else { return }
            let now = Date()
            store.publish(HarnessAccountSnapshot(id: name, harness: .claudeCode, providerID: nil, state: .signedIn,
                accountLabel: "\(name)@example.test", detail: "", credentialOwner: "", checkedAt: now,
                usage: [AccountUsageMetric(id: "claude:session:", label: "5 hour limit", usedFraction: used, detail: "",
                    resetsAt: now.addingTimeInterval(hours * 3600), evidence: .exactQuota, windowMinutes: 300)],
                canLogin: false, canLogout: false), for: connection)
        }
    }

    fileprivate func claudeAccounts(shared: [String], separate: [String]) throws -> ClaudeAccounts {
        let native = try folder("claude-native")
        try FileManager.default.createDirectory(at: native.appending(path: "projects"), withIntermediateDirectories: true)
        let store = ProviderConnectionStore()
        store.usesFixtureSnapshots = true
        store.defaultLoginEnvironment = ["CLAUDE_CONFIG_DIR": native.path]
        store.publishDefaults([HarnessAccountSnapshot(id: "claude-code", harness: .claudeCode, providerID: nil,
            state: .signedOut, accountLabel: nil, detail: "", credentialOwner: "", checkedAt: Date(), usage: [],
            canLogin: true, canLogout: false)])
        var connections: [String: ProviderConnection] = [:]
        for name in shared + separate {
            let home = try folder("claude-\(name)")
            if shared.contains(name) {
                try FileManager.default.createSymbolicLink(at: home.appending(path: "projects"),
                                                           withDestinationURL: native.appending(path: "projects"))
            } else {
                try FileManager.default.createDirectory(at: home.appending(path: "projects"), withIntermediateDirectories: true)
            }
            let connection = ProviderConnection(id: name, name: name, harness: .claudeCode, providerID: nil,
                                                homePath: home.path, credentialSelector: nil)
            try store.save(connection)
            connections[name] = connection
        }
        let cli = root.appending(path: "claude-fixture")
        try Data("#!/bin/sh\necho '{\"loggedIn\":true}'\n".utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        return ClaudeAccounts(store: store, cli: cli, connections: connections)
    }
}

private extension Result where Failure == AppModel.ScheduleStartFailure {
    var failureMessage: String? {
        if case let .failure(failure) = self { return failure.message }
        return nil
    }
}

final class ScheduleNotificationRecorder: SystemNotificationCenter {
    private(set) var posts: [SystemNotification] = []
    func authorization() async -> SystemNotificationAuthorization { .authorized }
    func requestAuthorization() async -> Bool { true }
    func post(title: String, body: String, identifier: String) async {}
    func post(_ notification: SystemNotification) async { posts.append(notification) }
}

final class SchedulePostingNotifications: SystemNotificationCenter {
    var whilePosting: ((SystemNotification) async -> Void)?
    func authorization() async -> SystemNotificationAuthorization { .authorized }
    func requestAuthorization() async -> Bool { true }
    func post(title: String, body: String, identifier: String) async {}
    func post(_ notification: SystemNotification) async { await whilePosting?(notification) }
}
