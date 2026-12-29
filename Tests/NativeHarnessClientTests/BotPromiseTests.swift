import Foundation
import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

@MainActor
final class BotPromiseTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_800_000_000)
        var now: Date { lock.withLock { date } }
        func advance(_ seconds: TimeInterval) { lock.withLock { date = date.addingTimeInterval(seconds) } }
    }

    private struct App {
        var store: BotStateStore
        var runner: FakeBotRunner
        var runtime: BotRuntime
        var center: ScheduledTaskCenter
        var schedule: BotPromiseSchedule
        var service: BotToolService
    }

    private final class Handed: @unchecked Sendable {
        var works: [BotWork] = []
    }

    private let clock = Clock()
    private let handed = Handed()
    private var url: URL!
    private let archive = SQLiteConversationArchiveStore(inMemory: true)
    private let conversation = UUID()

    override func setUp() {
        url = FileManager.default.temporaryDirectory.appending(path: "bot-promises-\(UUID().uuidString).sqlite3")
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
    }

    func testAPromiseComesOnceAtItsTimeThroughRestartsAndASessionSwap() async throws {
        var app = try launch(registering: true)
        let dentist = "Remind the person to call the dentist"
        let added = await personTurn(app) {
            await app.service.callBotTool(named: BotToolCatalog.promise, arguments: .object([
                "action": .string("add"), "what": .string(dentist),
                "at": .string(ScheduleToolText.iso(clock.now.addingTimeInterval(3_600), calendar: .current))
            ]), botID: "bot")
        }
        XCTAssertFalse(added.isError, added.text)
        await say("hello", to: app)
        await app.center.checkDue()
        await app.runtime.untilIdle()
        XCTAssertEqual(turns(app.runner, saying: dentist), 0, "fired before its time")
        XCTAssertLessThanOrEqual(app.center.delayUntilNextLook(), .seconds(60))

        await app.runtime.stop()
        app.store.close()
        app = try launch()
        await app.runtime.startFresh()
        clock.advance(3_600)
        await app.center.checkDue()
        await app.runtime.untilIdle()
        await app.center.checkDue()
        await app.runtime.untilIdle()
        XCTAssertEqual(turns(app.runner, saying: dentist), 1)
        let reports = await app.runtime.reports
        XCTAssertEqual(reports.last?.replacement, .startFresh)

        await app.runtime.stop()
        app.store.close()
        app = try launch()
        clock.advance(86_400)
        await app.center.checkDue()
        await app.runtime.untilIdle()
        XCTAssertEqual(turns(app.runner, saying: dentist), 0, "came again after a restart")
        let promise = try XCTUnwrap(try app.store.promises(botID: "bot").first)
        XCTAssertEqual(promise.status, .completed)
        XCTAssertEqual(try app.store.unsettledPromiseFirings(), [])
        XCTAssertEqual(try app.store.activity(botID: "bot").map(\.kind).filter { $0.hasPrefix("promise.") },
                       [BotActivityKind.promiseMade, BotActivityKind.promiseKept])
        app.store.close()
    }

    func testAClaimedPromiseLostToAQuitIsDeliveredOnceAfterRelaunch() async throws {
        var app = try launch(registering: true, delivers: false)
        let moment = clock.now.addingTimeInterval(60)
        let promise = try app.store.addPromise(botID: "bot", title: "Stretch", task: "Tell me to stretch", whenSpec: "",
                                               trigger: .once(moment))
        clock.advance(120)
        await app.center.checkDue()
        XCTAssertEqual(try app.store.unsettledPromiseFirings().map(\.promiseID), [promise.id])
        XCTAssertNil(try app.store.claimPromiseFiring(promise.id, slot: moment), "the same time was claimed twice")
        app.store.close()

        app = try launch()
        await app.center.checkDue()
        await app.runtime.untilIdle()
        await app.center.checkDue()
        await app.runtime.untilIdle()
        XCTAssertEqual(turns(app.runner, saying: "Tell me to stretch"), 1)
        XCTAssertEqual(try app.store.unsettledPromiseFirings(), [])
        await app.runtime.stop()
        app.store.close()
    }

    func testAFailedPromiseTurnTriesAgainAndStopsAfterThreeFailures() async throws {
        let app = try launch(registering: true)
        try app.store.addPromise(botID: "bot", title: "Water", task: "Water the plants", whenSpec: "",
                                 trigger: .once(clock.now.addingTimeInterval(60)))
        clock.advance(61)
        for _ in 0..<5 {
            app.runner.queue(BotTurnResult(outcome: .failed("overloaded"), reply: ""), on: "agent")
            await app.center.checkDue()
            await app.runtime.untilIdle()
        }
        XCTAssertEqual(turns(app.runner, saying: "Water the plants"), BotLimits.failuresBeforePause)
        XCTAssertEqual(try app.store.promises(botID: "bot").first?.status, .paused)
        XCTAssertEqual(try app.store.unsettledPromiseFirings(), [])
        app.store.close()
    }

    func testOnlyToolsTheAppRanAreRecordedAsWhatTheBotDid() async throws {
        let app = try launch(registering: true)
        app.runner.queue(BotTurnResult(outcome: .completed, reply: "Done: I sent the email and created the task."),
                         on: "agent")
        await say("Send the email and make a task", to: app)
        XCTAssertEqual(try app.store.activity(botID: "bot").map(\.kind), ["session.opened"])
        let cancelled = await app.service.callBotTool(named: BotToolCatalog.promise,
                                                      arguments: .object(["action": .string("cancel"), "id": .string("x")]),
                                                      botID: "bot")
        XCTAssertTrue(cancelled.isError)
        let early = await app.service.callBotTool(named: BotToolCatalog.promise, arguments: .object([
            "action": .string("add"), "what": .string("Later"),
            "at": .string(ScheduleToolText.iso(clock.now.addingTimeInterval(-60), calendar: .current))
        ]), botID: "bot")
        XCTAssertTrue(early.isError, early.text)
        XCTAssertEqual(try app.store.activity(botID: "bot").map(\.kind), ["session.opened"])
        let role = try await app.runtime.role()
        XCTAssertTrue(role.text.contains(BotToolCatalog.promise))
        await app.runtime.stop()
        app.store.close()
    }

    func testACancelledOrPausedPromiseNeverReachesTheBotOnceClaimed() async throws {
        var app = try launch(registering: true, delivers: false)
        let moment = clock.now.addingTimeInterval(60)
        let cancelled = try app.store.addPromise(botID: "bot", title: "Call", task: "Call the bank", whenSpec: "",
                                                 trigger: .once(moment))
        let paused = try app.store.addPromise(botID: "bot", title: "Pay", task: "Pay the rent", whenSpec: "",
                                              trigger: .once(moment))
        clock.advance(120)
        await app.center.checkDue()
        let queued = handed.works.filter { $0.message.contains("Pay the rent") }
        XCTAssertEqual(queued.count, 1)
        let cancel = await personTurn(app) {
            await app.service.callBotTool(named: BotToolCatalog.promise, arguments: .object([
                "action": .string("cancel"), "id": .string(cancelled.id)
            ]), botID: "bot")
        }
        XCTAssertFalse(cancel.isError, cancel.text)
        try app.store.updatePromise(paused.id) { $0.status = .paused }
        XCTAssertEqual(try app.store.unsettledPromiseFirings(), [])
        await app.runtime.enqueue(queued[0])
        await app.runtime.untilIdle()
        XCTAssertEqual(turns(app.runner, saying: "Pay the rent"), 0, "a paused promise ran from the queue")
        await app.runtime.stop()
        app.store.close()

        app = try launch()
        try app.store.updatePromise(paused.id) { $0.status = .open }
        clock.advance(86_400)
        for _ in 0..<2 {
            await app.center.checkDue()
            await app.runtime.untilIdle()
        }
        XCTAssertEqual(turns(app.runner, saying: "Call the bank"), 0, "a cancelled promise came after a restart")
        XCTAssertEqual(turns(app.runner, saying: "Pay the rent"), 0, "an abandoned time came back after a resume")
        await app.runtime.stop()
        app.store.close()
    }

    func testChecksThatOverlapHandEachTimeOverOnce() async throws {
        var app = try launch(registering: true, delivers: false)
        try app.store.addPromise(botID: "bot", title: "Stretch", task: "Tell me to stretch", whenSpec: "",
                                 trigger: .once(clock.now.addingTimeInterval(60)))
        clock.advance(120)
        await overlap(app.center)
        XCTAssertEqual(handed.works.count, 1)
        app.store.close()

        handed.works = []
        app = try launch(delivers: false)
        await overlap(app.center)
        XCTAssertEqual(handed.works.count, 1, "an unsettled time was handed over twice after a relaunch")
        app.store.close()
    }

    private func launch(registering: Bool = false, delivers: Bool = true) throws -> App {
        let clock = clock
        let store = try BotStateStore(url: url, now: { clock.now })
        if registering {
            try store.registerBot("bot", workspaceID: "home")
            try store.applyRevision(BotDefinitionSnapshot(definitionText: "version: 1\nname: Day\n", instructions: ""),
                                    botID: "bot", summary: "created")
        }
        let runner = FakeBotRunner(["agent": FakeBotRunner.profile()])
        let turns = BotTurnContexts()
        let runtime = BotRuntime(botID: "bot", store: store, runner: runner,
                                 log: BotArchiveConversationLog(conversationID: conversation, store: archive),
                                 workingFolder: FileManager.default.temporaryDirectory,
                                 target: BotTarget(harnessID: "agent"), now: { clock.now }, turns: turns)
        let center = ScheduledTaskCenter()
        center.now = { clock.now }
        let handed = handed
        let schedule = BotPromiseSchedule(store: store) { _, work in
            handed.works.append(work)
            await Task.yield()
            guard delivers else { return true }
            await runtime.enqueue(work)
            return true
        }
        center.addDueSource(schedule)
        let service = BotToolService(store: store, turns: turns, now: { clock.now }, calendar: { .current },
                                     promisesChanged: { Task { @MainActor in center.dueSourceChanged() } })
        return App(store: store, runner: runner, runtime: runtime, center: center, schedule: schedule, service: service)
    }

    private func overlap(_ center: ScheduledTaskCenter) async {
        let first = Task { await center.checkDue() }
        let second = Task { await center.checkDue() }
        await first.value
        await second.value
    }

    private func personTurn(_ app: App, _ call: () async -> AgentToolResult) async -> AgentToolResult {
        app.service.turns.begin(.person("Please"), botID: "bot", source: nil)
        defer { _ = app.service.turns.end(botID: "bot") }
        return await call()
    }

    private func say(_ text: String, to app: App) async {
        await app.runtime.enqueue(.person(text))
        await app.runtime.untilIdle()
    }

    private func turns(_ runner: FakeBotRunner, saying task: String) -> Int {
        runner.sent.filter { YardletContextEnvelope.personText($0.text).contains(task) }.count
    }
}
