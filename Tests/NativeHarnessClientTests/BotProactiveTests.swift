import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class BotProactiveTests: XCTestCase {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_800_000_000)
        var now: Date { lock.withLock { date } }
        func advance(_ seconds: TimeInterval) { lock.withLock { date = date.addingTimeInterval(seconds) } }
    }

    final class Notices: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [BotProactiveNotice] = []
        var all: [BotProactiveNotice] { lock.withLock { items } }
        func add(_ notice: BotProactiveNotice) { lock.withLock { items.append(notice) } }
    }

    final class Quota: BotQuotaAdvisor, @unchecked Sendable {
        private let lock = NSLock()
        private var value: Double?
        var left: Double? {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
        func fractionLeft(for target: BotTarget) async -> Double? { left }
    }

    private struct App {
        var store: BotStateStore
        var runner: FakeBotRunner
        var runtime: BotRuntime
        var center: ScheduledTaskCenter
    }

    private let clock = Clock()
    private let notices = Notices()
    private let quota = Quota()
    private var url: URL!
    private let archive = SQLiteConversationArchiveStore(inMemory: true)
    private let conversation = UUID()

    override func setUp() {
        url = FileManager.default.temporaryDirectory.appending(path: "bot-proactive-\(UUID().uuidString).sqlite3")
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
    }

    func testAWakeWithNothingToSayIsRecordedButNeverShown() async throws {
        let app = try await launch(registering: true)
        try app.store.addPromise(botID: "bot", title: "Inbox", task: "Look for anything urgent", whenSpec: "",
                                 trigger: .once(clock.now.addingTimeInterval(60)))
        clock.advance(61)
        app.runner.queue(BotTurnResult(outcome: .completed, reply: " \(BotProactive.quietReply)\n"), on: "agent")
        await app.center.checkDue()
        await app.runtime.untilIdle()
        let reports = await app.runtime.reports
        XCTAssertEqual(reports.map(\.quiet), [true])
        let quietItems = try await archive.loadItems(for: conversation)
        XCTAssertTrue(quietItems.isEmpty, "a quiet check reached the conversation")
        XCTAssertEqual(try app.store.activity(botID: "bot").filter { $0.kind == BotActivityKind.checkedNothing }
            .map(\.summary), [BotProactive.checkedNothing])
        XCTAssertEqual(try app.store.promises(botID: "bot").first?.status, .completed)

        app.runner.queue(BotTurnResult(outcome: .completed, reply: BotProactive.quietReply), on: "agent")
        await app.runtime.enqueue(.person("Anything new?"))
        await app.runtime.untilIdle()
        let answered = await app.runtime.reports
        XCTAssertEqual(answered.last?.quiet, false, "the person's own message must always be answered")
        let answeredItems = try await archive.loadItems(for: conversation)
        XCTAssertFalse(answeredItems.isEmpty)
        await app.runtime.stop()
        app.store.close()
    }

    func testPromisesMissedWhileClosedComeAsOneSummaryAndNeverTwice() async throws {
        var app = try await launch(registering: true, delivers: false)
        let water = try app.store.addPromise(botID: "bot", title: "Water", task: "Water the plants", whenSpec: "",
                                             trigger: .once(clock.now.addingTimeInterval(60)))
        let call = try app.store.addPromise(botID: "bot", title: "Call", task: "Call the bank", whenSpec: "",
                                            trigger: .once(clock.now.addingTimeInterval(600)))
        clock.advance(3 * 3_600)
        await app.center.checkDue()
        XCTAssertEqual(Set(try app.store.unsettledPromiseFirings().map(\.promiseID)), [water.id, call.id])
        app.store.close()

        app = try await launch()
        for _ in 0..<3 {
            await app.center.checkDue()
            await app.runtime.untilIdle()
        }
        let summaries = app.runner.sent.filter { $0.text.contains("Yardlet was closed or asleep") }
        XCTAssertEqual(summaries.count, 1)
        XCTAssertTrue(summaries[0].text.contains("Water the plants") && summaries[0].text.contains("Call the bank"))
        XCTAssertEqual(app.runner.sent.count, 1, "a missed promise also came on its own")
        XCTAssertEqual(try app.store.promises(botID: "bot").map(\.status), [.completed, .completed])
        XCTAssertEqual(try app.store.unsettledPromiseFirings(), [])
        await app.runtime.stop()
        app.store.close()
    }

    func testAPromiseThatFailsThreeTimesOrLosesItsTargetPausesAndAsksOnce() async throws {
        let app = try await launch(registering: true, missing: ["gone"])
        try app.store.addPromise(botID: "bot", title: "Water", task: "Water the plants", whenSpec: "",
                                 trigger: .once(clock.now.addingTimeInterval(60)))
        let orphan = try app.store.addPromise(botID: "bot", title: "Follow up", task: "Ask the task how it went",
                                              whenSpec: "", scheduledTaskID: "gone",
                                              trigger: .once(clock.now.addingTimeInterval(60)))
        clock.advance(61)
        for _ in 0..<5 {
            app.runner.queue(BotTurnResult(outcome: .failed("overloaded"), reply: ""), on: "agent")
            await app.center.checkDue()
            await app.runtime.untilIdle()
        }
        let paused = notices.all.compactMap { notice -> (String, BotProactiveNotice.PauseReason)? in
            if case let .promisePaused(promise, reason) = notice { return (promise.title, reason) }
            return nil
        }
        XCTAssertEqual(paused.map(\.0).sorted(), ["Follow up", "Water"])
        XCTAssertEqual(paused.first { $0.0 == "Follow up" }?.1, .targetMissing)
        XCTAssertEqual(paused.first { $0.0 == "Water" }?.1, .repeatedFailures)
        XCTAssertEqual(try app.store.promise(orphan.id)?.status, .paused)
        XCTAssertFalse(app.runner.sent.contains { $0.text.contains("Ask the task how it went") })
        XCTAssertEqual(try app.store.activity(botID: "bot").filter { $0.kind == BotActivityKind.promisePaused }.count, 2)
        await app.runtime.stop()
        app.store.close()
    }

    func testADigestLeftUnopenedForAWeekAsksOnceWhetherToSendLess() async throws {
        let app = try await launch(registering: true)
        try app.store.addPromise(botID: "bot", title: "Morning digest", task: "Summarize the news", whenSpec: "",
                                 trigger: .interval(hours: 24, anchor: clock.now.addingTimeInterval(60),
                                                    days: ScheduleWeekday.everyDay))
        clock.advance(61)
        for _ in 0..<10 {
            await app.center.checkDue()
            await app.runtime.untilIdle()
            clock.advance(86_400)
        }
        let asked = notices.all.filter { if case .digestUnopened = $0 { true } else { false } }
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(app.runner.sent.filter { $0.text.contains("Summarize the news") }.count, 10)

        try app.store.registerBot("reader", workspaceID: "home")
        try app.store.recordDigest(botID: "reader", source: "promise:read", title: "Read")
        clock.advance(BotLimits.unopenedDigestWindow + 60)
        try app.store.markConversationRead(botID: "reader")
        XCTAssertTrue(try app.store.unopenedDigests(botID: "reader", olderThan: BotLimits.unopenedDigestWindow).isEmpty)
        await app.runtime.stop()
        app.store.close()
    }

    func testDefinitionSchedulesRunOncePerTimeAndOnlyWhenTurnedOnForAnUnconfirmedAgent() async throws {
        let app = try await launch(registering: true, definition: """
            version: 1
            name: Day
            schedules:
              - name: Hourly
                when: every 1 hours
                enabled: true
                task: Check the build
              - name: Unasked
                when: every 1 hours
                task: Check something else
            """)
        let schedules = BotDefinitionSchedule(store: app.store, capabilities: { _ in FakeBotRunner.profile().capabilities }) {
            [runtime = app.runtime] _, work in
            await runtime.enqueue(work)
            return true
        }
        app.center.addDueSource(schedules)
        await app.center.checkDue()
        clock.advance(3_600)
        await app.center.checkDue()
        await app.runtime.untilIdle()
        await app.center.checkDue()
        await app.runtime.untilIdle()
        XCTAssertEqual(app.runner.sent.filter { $0.text.contains("Check the build") }.count, 1)
        XCTAssertFalse(app.runner.sent.contains { $0.text.contains("Check something else") })
        XCTAssertEqual(BotScheduleWhen.trigger("weekdays 11:00", anchor: clock.now),
                       .weekly(days: ScheduleWeekday.weekdays, times: [ScheduleTime(hour: 11, minute: 0)]))
        XCTAssertNil(BotScheduleWhen.trigger("sometimes", anchor: clock.now))
        await app.runtime.stop()
        app.store.close()
    }

    func testAFailedScheduleTriesAgainAfterAPauseAndStopsAfterThreeFailures() async throws {
        let app = try await launch(registering: true, definition: """
            version: 1
            name: Day
            schedules:
              - name: Hourly
                when: every 1 hours
                enabled: true
                task: Check the build
            """)
        let schedules = BotDefinitionSchedule(store: app.store, capabilities: { _ in FakeBotRunner.profile().capabilities }) {
            [runtime = app.runtime] _, work in
            await runtime.enqueue(work)
            return true
        }
        app.center.addDueSource(schedules)
        await app.center.checkDue()
        clock.advance(3_600)
        for _ in 0..<3 { app.runner.queue(BotTurnResult(outcome: .failed("down"), reply: ""), on: "agent") }
        await app.center.checkDue()
        await app.runtime.untilIdle()
        await app.center.checkDue()
        await app.runtime.untilIdle()
        XCTAssertEqual(app.runner.sent.filter { $0.text.contains("Check the build") }.count, 1, "retried with no pause")
        for _ in 0..<2 {
            clock.advance(BotLimits.retryAfterFailure)
            await app.center.checkDue()
            await app.runtime.untilIdle()
            await app.center.checkDue()
            await app.runtime.untilIdle()
        }
        XCTAssertEqual(app.runner.sent.filter { $0.text.contains("Check the build") }.count, 3)
        XCTAssertEqual(try app.store.scheduleState(botID: "bot", key: BotDefinitionSchedule.key(
            try BotDefinitionDocument.parse(try XCTUnwrap(app.store.activeRevision(botID: "bot")).snapshot.definitionText)
                .get().definition.schedules[0])).paused, true)
        await app.runtime.stop()
        app.store.close()
    }

    func testABotThatNeverSpeaksFirstStaysQuietOnItsOwn() async throws {
        let app = try await launch(registering: true, definition: """
            version: 1
            name: Day
            speaks_first: never
            access:
              mail: [Personal]
            schedules:
              - name: Hourly
                when: every 1 hours
                enabled: true
                task: Check the build
            events:
              - when: mail.received
                enabled: true
            """)
        _ = try app.store.addPromise(botID: "bot", title: "Remind", task: "Remind me", whenSpec: "",
                                     trigger: .once(clock.now.addingTimeInterval(60)))
        let schedules = BotDefinitionSchedule(store: app.store, capabilities: { _ in FakeBotRunner.profile().capabilities }) {
            [runtime = app.runtime] _, work in
            await runtime.enqueue(work)
            return true
        }
        app.center.addDueSource(schedules)
        await app.center.checkDue()
        clock.advance(3_600)
        await app.center.checkDue()
        await app.runtime.untilIdle()
        XCTAssertTrue(app.runner.sent.isEmpty, "a bot that never speaks first woke on its own")
        let events = BotEventWakes(store: app.store, capabilities: { _ in FakeBotRunner.profile().capabilities }) { _, _ in true }
        XCTAssertTrue(events.registrations("bot").isEmpty)
        await app.runtime.stop()
        app.store.close()
    }

    func testNearTheLimitCleanupStopsFirstThenWakesWhileThePersonIsStillAnswered() async throws {
        XCTAssertFalse(BotPacing.allows(.tidy, left: 0.2))
        XCTAssertTrue(BotPacing.allows(.schedule, left: 0.2))
        XCTAssertFalse(BotPacing.allows(.schedule, left: 0.05))
        XCTAssertTrue(BotPacing.allows(.chat, left: 0))
        XCTAssertTrue(BotPacing.allows(.tidy, left: nil))

        let app = try await launch(registering: true)
        quota.left = 0.05
        try app.store.addPromise(botID: "bot", title: "Water", task: "Water the plants", whenSpec: "",
                                 trigger: .once(clock.now.addingTimeInterval(60)))
        clock.advance(61)
        await app.center.checkDue()
        await app.runtime.enqueue(.person("Hello"))
        await app.runtime.untilIdle()
        XCTAssertEqual(app.runner.sent.count, 1)
        XCTAssertTrue(app.runner.sent[0].text.contains("Hello"))
        XCTAssertTrue(try app.store.unsettledPromiseFirings().isEmpty, "a wake was claimed near the limit")

        quota.left = 0.5
        clock.advance(BotLimits.quotaRecheck)
        await app.center.checkDue()
        await app.runtime.untilIdle()
        XCTAssertTrue(app.runner.sent.contains { $0.text.contains("Water the plants") })
        await app.runtime.stop()
        app.store.close()
    }

    func testThisWeeksUsageIsSplitIntoChatSchedulesAndCleanup() async throws {
        let app = try await launch(registering: true)
        try app.store.recordUsage(botID: "bot", category: .chat, usage: BotTurnUsage(inputTokens: 999, outputTokens: 1))
        clock.advance(BotLimits.usageWindow + 60)
        app.runner.queue(BotTurnResult(outcome: .completed, reply: "hi",
                                       usage: BotTurnUsage(inputTokens: 100, outputTokens: 50, costUSD: 0.01)), on: "agent")
        await app.runtime.enqueue(.person("Hello"))
        await app.runtime.untilIdle()
        try app.store.addPromise(botID: "bot", title: "Water", task: "Water the plants", whenSpec: "",
                                 trigger: .once(clock.now.addingTimeInterval(60)))
        clock.advance(61)
        app.runner.queue(BotTurnResult(outcome: .completed, reply: "done",
                                       usage: BotTurnUsage(inputTokens: 30, outputTokens: 20)), on: "agent")
        await app.center.checkDue()
        await app.runtime.untilIdle()
        try app.store.recordUsage(botID: "bot", category: .tidy, usage: BotTurnUsage(inputTokens: 40, outputTokens: 10))

        let week = try app.store.weeklyUsage(botID: "bot")
        XCTAssertEqual(week.categories[.chat]?.tokens, 150)
        XCTAssertEqual(week.categories[.schedule]?.tokens, 50)
        XCTAssertEqual(week.categories[.tidy]?.tokens, 50)
        XCTAssertEqual(week.categories[.chat]?.costUSD, 0.01)
        XCTAssertNil(week.categories[.schedule]?.costUSD)
        XCTAssertEqual(week.share(of: .chat), 0.6, accuracy: 0.0001)
        await app.runtime.stop()
        app.store.close()
    }

    private func launch(registering: Bool = false, delivers: Bool = true, missing: Set<String> = [],
                        definition: String = "version: 1\nname: Day\n") async throws -> App {
        let clock = clock
        let store = try BotStateStore(url: url, now: { clock.now })
        if registering {
            try store.registerBot("bot", workspaceID: "home")
            try store.applyRevision(BotDefinitionSnapshot(definitionText: definition, instructions: ""),
                                    botID: "bot", summary: "created")
        }
        let runner = FakeBotRunner(["agent": FakeBotRunner.profile()])
        let runtime = BotRuntime(botID: "bot", store: store, runner: runner,
                                 log: BotArchiveConversationLog(conversationID: conversation, store: archive),
                                 workingFolder: FileManager.default.temporaryDirectory,
                                 target: BotTarget(harnessID: "agent"), now: { clock.now }, turns: BotTurnContexts())
        let notices = notices
        await runtime.setNotify { notices.add($0) }
        let center = ScheduledTaskCenter()
        center.now = { clock.now }
        let schedule = BotPromiseSchedule(store: store, quota: quota, target: { _ in BotTarget(harnessID: "agent") },
                                          targetExists: { $0.scheduledTaskID.map { !missing.contains($0) } ?? true },
                                          notify: { notices.add($0) }) { _, work in
            guard delivers else { return true }
            await runtime.enqueue(work)
            return true
        }
        center.addDueSource(schedule)
        return App(store: store, runner: runner, runtime: runtime, center: center)
    }
}
