import AppKit
import Foundation
import SwiftTerm
import SwiftUI
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class RestartResumeTests: XCTestCase {

    func testTheQuitRecordsClaudeAndCodexTurnsByTheSameRules() {
        let claude = task(.claudeCode, status: .running)
        let waiting = task(.claudeCode, status: .waitingForApproval)
        let codex = task(.codex, status: .running)
        let codexWaiting = task(.codex, status: .waitingForApproval)
        let claudeQueued = task(.claudeCode, status: .running)
        let codexQueued = task(.codex, status: .running)
        let claudeUnseenTwice = task(.claudeCode, status: .running)
        let codexUnseenOnce = task(.codex, status: .running)
        let antigravity = task(.antigravityCLI, status: .running)
        let openCode = task(.openCode, status: .waitingForApproval)
        let candidates: [RestartResumePolicy.Candidate] = [
            .init(session: claude),
            .init(session: waiting),
            .init(session: task(.claudeCode, status: .ready)),
            .init(session: task(.claudeCode, status: .completed)),
            .init(session: task(.claudeCode, status: .failed)),
            .init(session: task(.claudeCode, status: .running, providerSessionID: nil)),
            .init(session: claudeQueued, hasQueuedMessages: true),
            .init(session: task(.claudeCode, status: .running), stoppedByPerson: true),
            .init(session: claudeUnseenTwice, unseenContinuations: 2),
            .init(session: task(.claudeCode, status: .running), unseenContinuations: 3),
            .init(session: codex),
            .init(session: codexWaiting),
            .init(session: task(.codex, status: .running), isSubagentThread: true),
            .init(session: codexQueued, hasQueuedMessages: true),
            .init(session: task(.codex, status: .running), stoppedByPerson: true),
            .init(session: codexUnseenOnce, unseenContinuations: 1),
            .init(session: task(.codex, status: .running), unseenContinuations: 3),
            .init(session: task(.codex, status: .ready)),
            .init(session: task(.codex, status: .completed)),
            .init(session: antigravity),
            .init(session: task(.antigravityCLI, status: .running), stoppedByPerson: true),
            .init(session: task(.antigravityCLI, status: .running, providerSessionID: nil)),
            .init(session: task(.cursorAgent, status: .running)),
            .init(session: openCode),
            .init(session: task(.kimiCode, status: .ready)),
        ]

        let entries = RestartResumePolicy.entries(for: candidates, isOn: true)
        XCTAssertEqual(entries.map(\.sessionID), [claude.id, waiting.id, claudeQueued.id, claudeUnseenTwice.id,
                                                  codex.id, codexWaiting.id, codexQueued.id, codexUnseenOnce.id,
                                                  antigravity.id, openCode.id],
            "Any quit continues Claude Code, Codex and ACP agent tasks alike; subagent threads, stopped turns, a third unseen continuation and other harnesses aside")
        XCTAssertEqual(entries.map(\.wasWaitingForApproval), [false, true, false, false, false, true, false, false, false, true])
        XCTAssertEqual(entries.map(\.sendsQueuedMessages), [nil, nil, true, nil, nil, nil, true, nil, nil, nil],
            "A task with waiting messages sends the first of them as its next turn")
        XCTAssertEqual(entries.map(\.unseenContinuations), [nil, nil, nil, 2, nil, nil, nil, 1, nil, nil],
            "A turn Yardlet continued unseen is written down again with how many times in a row it has been")
        XCTAssertEqual(entries.map(\.interruptedAt), Array(repeating: nil, count: 10), "Cut off by this quit")
        XCTAssertEqual(RestartResumePolicy.harnesses, [.claudeCode, .codex, .antigravityCLI, .openCode, .kimiCode, .grokBuild, .hermes, .kiroCLI])
        XCTAssertEqual(entries.first?.lastActiveAt, claude.updatedAt, "Each keeps its last activity for the launch's order")
        XCTAssertEqual(entries.first?.providerSessionID, claude.providerSessionID)
        XCTAssertEqual(entries.first?.connection, claude.connection)
        XCTAssertEqual(entries[4].providerSessionID, codex.providerSessionID)

        XCTAssertTrue(RestartResumePolicy.entries(for: candidates, isOn: false).isEmpty,
            "The setting off writes nothing down")
    }

    func testTheRecordIsKeptInYardletsPreferencesAndAnEmptyOneIsRemoved() throws {
        let defaults = try XCTUnwrap(MainThreadRecordProbe(suiteName: testDefaultsSuite("NativeHarnessClientTests.RestartResume")))
        let entry = RestartResumeRecord.Entry(sessionID: UUID(), harness: .claudeCode, providerSessionID: "p",
            connection: nil, wasWaitingForApproval: false)
        let record = RestartResumeRecord(trigger: .update, recordedAt: Date(timeIntervalSince1970: 1_000), entries: [entry])
        record.save(to: defaults)
        XCTAssertEqual(RestartResumeRecord.load(from: defaults), record)
        RestartResumeRecord(trigger: .quit, recordedAt: Date(), entries: []).save(to: defaults)
        StateFileWriter.shared.flush()
        XCTAssertNil(defaults.object(forKey: RestartResumeRecord.preferenceKey), "Nothing to continue leaves no record")
        record.save(to: defaults)
        RestartResumeRecord.remove(from: defaults)
        XCTAssertNil(RestartResumeRecord.load(from: defaults))
        XCTAssertEqual(defaults.touchedOnMain, [],
            "Kept while Yardlet runs, the record is set off the main thread, and so is the setting read: either can wait on cfprefsd")
        XCTAssertTrue(RestartResumePreference.isOn(in: defaults), "On unless turned off, as both apps behave")
        defaults.set(false, forKey: RestartResumePreference.key)
        XCTAssertFalse(RestartResumePreference.isOn(in: defaults))
    }

    func testTheLaunchContinuesEveryCutOffTaskMostRecentFirstAndThoseWaitingOnThePersonWhenOpened() {
        let recordedAt = Date(timeIntervalSince1970: 1_000_000)
        let claude = (0..<5).map { index in
            task(.claudeCode, status: .ready, updatedAt: recordedAt.addingTimeInterval(Double(index)))
        }
        let codex = [1.5, 3.5].map { offset in
            task(.codex, status: .ready, updatedAt: recordedAt.addingTimeInterval(offset))
        }
        let waiting = task(.claudeCode, status: .ready, updatedAt: recordedAt.addingTimeInterval(10))
        let codexWaiting = task(.codex, status: .ready, updatedAt: recordedAt.addingTimeInterval(11))
        let sessions = claude + codex + [waiting, codexWaiting]
        for trigger in [RestartTrigger.quit, .update] {
            let record = RestartResumeRecord(trigger: trigger, recordedAt: recordedAt, entries:
                sessions.map { entry(for: $0, waiting: $0.id == waiting.id || $0.id == codexWaiting.id) })

            let soon = RestartResumePolicy.plan(for: record, sessions: sessions, now: recordedAt.addingTimeInterval(60), isOn: true)
            XCTAssertEqual(soon.atLaunch, [claude[4].id, codex[1].id, claude[3].id, claude[2].id, codex[0].id,
                                           claude[1].id, claude[0].id],
                "Every one of both, the most recent first, rather than four and the rest when opened (\(trigger))")
            let deadline = recordedAt.addingTimeInterval(RestartResumePolicy.maxAge)
            XCTAssertEqual(soon.whenOpened, [waiting.id: deadline, codexWaiting.id: deadline],
                "The ones that waited on the person continue when opened within the day")
            XCTAssertEqual(Set(soon.entries.keys), Set(sessions.map(\.id)))
            XCTAssertEqual(Set(soon.entries.values.map(\.interruptedAt)), [recordedAt],
                "Each keeps when its turn was cut off, for a later quit to carry over")

            var recorded = record.entries
            for index in recorded.indices {
                recorded[index].lastActiveAt = sessions.first { $0.id == recorded[index].sessionID }?.updatedAt
            }
            let restored = sessions.reversed().enumerated().map { offset, session in
                var session = session
                session.updatedAt = recordedAt.addingTimeInterval(3_600 + Double(offset))
                return session
            }
            let relaunched = RestartResumePolicy.plan(
                for: RestartResumeRecord(trigger: trigger, recordedAt: recordedAt, entries: recorded),
                sessions: restored, now: recordedAt.addingTimeInterval(60), isOn: true)
            XCTAssertEqual(relaunched.atLaunch, soon.atLaunch)

            let later = RestartResumePolicy.plan(for: record, sessions: sessions, now: recordedAt.addingTimeInterval(20 * 60), isOn: true)
            XCTAssertEqual(later, soon, "Codex no longer gives up after the Codex app's 15 minutes")

            let nextDay = RestartResumePolicy.plan(for: record, sessions: sessions, now: recordedAt.addingTimeInterval(25 * 60 * 60), isOn: true)
            XCTAssertEqual(nextDay, RestartResumePolicy.Plan(), "Both give up after a day, as the Claude app")

            XCTAssertEqual(RestartResumePolicy.plan(for: record, sessions: sessions, now: recordedAt, isOn: false),
                RestartResumePolicy.Plan(), "The setting off continues nothing")

            let idle = task(.claudeCode, status: .ready, updatedAt: recordedAt.addingTimeInterval(20))
            let sendingQueue: Set<UUID> = [waiting.id, idle.id]
            let queued = RestartResumePolicy.plan(for: record, sessions: sessions + [idle], sendingQueue: sendingQueue,
                                                  now: recordedAt.addingTimeInterval(60), isOn: true)
            XCTAssertEqual(queued.atLaunch, [idle.id, waiting.id] + soon.atLaunch)
            XCTAssertEqual(queued.whenOpened, [codexWaiting.id: deadline])
            let queuedNextDay = RestartResumePolicy.plan(for: record, sessions: sessions + [idle], sendingQueue: sendingQueue,
                                                         now: recordedAt.addingTimeInterval(25 * 60 * 60), isOn: true)
            XCTAssertEqual(queuedNextDay, RestartResumePolicy.Plan(atLaunch: [idle.id, waiting.id]))
            XCTAssertEqual(RestartResumePolicy.plan(for: nil, sessions: [idle], sendingQueue: [idle.id], isOn: false),
                           RestartResumePolicy.Plan(), "Nor does it send with the setting off")
        }
    }

    func testTheLaunchContinuesOnlyTasksStillAsTheQuitLeftThem() {
        let recordedAt = Date()
        let moved = task(.claudeCode, status: .ready)
        var changedConversation = task(.claudeCode, status: .ready)
        var changedAccount = task(.claudeCode, status: .ready)
        let running = task(.claudeCode, status: .running)
        let record = RestartResumeRecord(trigger: .quit, recordedAt: recordedAt, entries:
            [moved, changedConversation, changedAccount, running].map { entry(for: $0) }
            + [entry(for: task(.claudeCode, status: .ready))])
        changedConversation.providerSessionID = "another"
        changedAccount.connection = ProviderConnection(id: "other", name: "Other", harness: .claudeCode,
            providerID: nil, homePath: "/tmp/other", credentialSelector: nil)
        let plan = RestartResumePolicy.plan(for: record, sessions: [moved, changedConversation, changedAccount, running],
            now: recordedAt, isOn: true)
        XCTAssertEqual(plan.atLaunch, [moved.id], "A changed conversation, account, a running task and a missing one stay")
        XCTAssertTrue(plan.whenOpened.isEmpty)
    }

    func testAQuitCarriesOverWhatTheLastLaunchHadNotContinuedYet() {
        let firstQuit = Date(timeIntervalSince1970: 1_000_000)
        let now = firstQuit.addingTimeInterval(120)
        let inLine = task(.claudeCode, status: .ready)
        let waitingOnPerson = task(.codex, status: .ready)
        let runningAgain = task(.claudeCode, status: .running)
        let stale = task(.claudeCode, status: .ready)
        let cutNow = task(.codex, status: .running)
        func carried(_ session: SessionRecord, at interruptedAt: Date, waiting: Bool = false,
                     unseen: Int? = nil) -> RestartResumeRecord.Entry {
            var entry = entry(for: session, waiting: waiting)
            entry.interruptedAt = interruptedAt
            entry.unseenContinuations = unseen
            return entry
        }
        let stillToContinue = [
            carried(inLine, at: firstQuit, unseen: 1),
            carried(waitingOnPerson, at: firstQuit, waiting: true),
            carried(runningAgain, at: firstQuit),
            carried(stale, at: now.addingTimeInterval(-RestartResumePolicy.maxAge)),
            carried(task(.claudeCode, status: .ready), at: firstQuit),
        ]
        let candidates = [inLine, waitingOnPerson, runningAgain, stale, cutNow].map { RestartResumePolicy.Candidate(session: $0) }

        let entries = RestartResumePolicy.entries(for: candidates, stillToContinue: stillToContinue, now: now, isOn: true)
        XCTAssertEqual(entries.map(\.sessionID), [runningAgain.id, cutNow.id, inLine.id, waitingOnPerson.id],
            "The turns cut off now, then those not continued yet; a day old or gone, they go")
        XCTAssertEqual(entries.map(\.interruptedAt), [nil, nil, firstQuit, firstQuit])
        XCTAssertEqual(entries[3].wasWaitingForApproval, true, "One that waits on the person still does")
        XCTAssertEqual(entries[2].unseenContinuations, 1, "The count goes with it")
        XCTAssertTrue(RestartResumePolicy.entries(for: candidates, stillToContinue: stillToContinue, now: now, isOn: false).isEmpty)

        let record = RestartResumeRecord(trigger: .update, recordedAt: now, entries: entries)
        let ready = [inLine, waitingOnPerson, runningAgain, cutNow].map { session in
            var session = session
            session.status = .ready
            session.completionState = .interrupted
            return session
        }
        let plan = RestartResumePolicy.plan(for: record, sessions: ready, now: now.addingTimeInterval(60), isOn: true)
        XCTAssertEqual(Set(plan.atLaunch), [inLine.id, runningAgain.id, cutNow.id])
        XCTAssertEqual(plan.whenOpened, [waitingOnPerson.id: firstQuit.addingTimeInterval(RestartResumePolicy.maxAge)])
        XCTAssertEqual(plan.entries[cutNow.id]?.interruptedAt, now)
        let late = RestartResumePolicy.plan(for: record, sessions: ready,
            now: firstQuit.addingTimeInterval(RestartResumePolicy.maxAge + 1), isOn: true)
        XCTAssertEqual(Set(late.atLaunch), [runningAgain.id, cutNow.id], "The first quit's day is over for those it cut off")
        XCTAssertTrue(late.whenOpened.isEmpty)
    }

    func testTheLineStartsAFewAtATimeInOrder() {
        let ids = (0..<5).map { _ in UUID() }
        var line = RestartResumeLine(limit: 2)
        line.append(ids)
        line.append([ids[0]])
        XCTAssertEqual(line.waiting, ids, "A task is in line once")
        XCTAssertEqual(line.next(), ids[0])
        XCTAssertEqual(line.next(), ids[1])
        XCTAssertNil(line.next(), "No more than the limit start at once")
        XCTAssertEqual(line.starting, [ids[0], ids[1]])

        XCTAssertTrue(line.finishStarting(ids[1]))
        XCTAssertFalse(line.finishStarting(ids[1]))
        XCTAssertEqual(line.next(), ids[2], "A free place goes to the next in line")
        XCTAssertTrue(line.removeWaiting(ids[4]), "Opened first, it leaves the line")
        XCTAssertFalse(line.removeWaiting(ids[2]), "One already starting is not waiting")
        XCTAssertNil(line.next())
        line.finishStarting(ids[0])
        XCTAssertEqual(line.next(), ids[3])
        XCTAssertNil(line.next())
        XCTAssertTrue(line.waiting.isEmpty)
        XCTAssertEqual(RestartResumeLine().limit, 4, "Four at once, as the Claude app's launch pass")
    }

    func testTheCLIBringsBackTheSessionJobsOfTheRecordsItResumes() throws {
        let now = Date()
        let made = now.addingTimeInterval(-3_600)
        func pinned(_ date: Date) -> String {
            let parts = Calendar.current.dateComponents([.minute, .hour, .day, .month], from: date)
            return "\(parts.minute!) \(parts.hour!) \(parts.day!) \(parts.month!) *"
        }
        func job(_ call: String, _ id: String, cron: String = "7,22,37,52 * * * *", recurring: Bool = true,
                 durable: Bool = false, error: Bool = false, at date: Date) -> [[String: Any]] {
            [jobCall(call, input: ["cron": cron, "prompt": "Check the inbox", "recurring": recurring], at: date),
             jobResult(call, ["id": id, "humanSchedule": cron, "recurring": recurring, "durable": durable], error: error, at: date)]
        }
        func carried(_ id: String, daysAgo: Double) -> [String: Any] {
            ["id": id, "cron": "0 9 * * *", "prompt": "Morning", "recurring": true,
             "createdAt": (now.timeIntervalSince1970 - daysAgo * 86_400) * 1_000]
        }
        let note: [String: Any] = ["type": "session_cron_carry", "ended": ["noted"],
                                   "tasks": [carried("carried", daysAgo: 2), carried("carried-aged", daysAgo: 9)]]
        let carryNote: [String: Any] = ["type": "attachment", "timestamp": Self.timestamp(made), "attachment": note]
        let records = try savedRecords(
            job("c1", "recent", at: now.addingTimeInterval(-6 * 86_400))
                + job("c2", "aged", at: now.addingTimeInterval(-8 * 86_400))
                + job("c3", "deleted", at: made) + [jobCall("c4", name: "CronDelete", input: ["id": "deleted"], at: made)]
                + job("c5", "durable", durable: true, at: made)
                + job("c6", "failed", error: true, at: made)
                + job("c7", "ahead", cron: pinned(now.addingTimeInterval(86_400)), recurring: false, at: made)
                + job("c8", "passed", cron: pinned(now.addingTimeInterval(-1_800)), recurring: false,
                      at: now.addingTimeInterval(-7_200))
                + job("c9", "noted", at: made) + [carryNote],
            conversation: UUID().uuidString.lowercased()
        ).compactMap { ClaudeSubagentTranscriptReader.parseLine(Data($0.utf8)) }
        XCTAssertEqual(ClaudeSessionJobs.broughtBack(from: records, now: now).map(\.id), ["recent", "ahead", "carried"])
        XCTAssertEqual(ClaudeSessionJobs.broughtBack(from: records.filter(ClaudeSessionJobs.reads), now: now),
                       ClaudeSessionJobs.broughtBack(from: records, now: now))

        func wakeup(_ call: String, in seconds: TimeInterval, at date: Date) -> [[String: Any]] {
            [jobCall(call, name: "ScheduleWakeup", input: ["delaySeconds": seconds, "prompt": "/loop check", "reason": "r",
                                                          "noop": true], at: date),
             jobResult(call, ["scheduledFor": (date.timeIntervalSince1970 + seconds) * 1_000,
                              "clampedDelaySeconds": seconds, "wasClamped": false], at: date)]
        }
        let started = now.addingTimeInterval(-600)
        let reported = now.addingTimeInterval(240)
        let running = try savedRecords(
            [jobCall("h1", input: ["cron": "0 * * * *", "prompt": "Hourly", "recurring": true], at: started),
             jobResult("h1", ["id": "80000000", "humanSchedule": "Every hour", "recurring": true,
                              "nextFireAt": now.addingTimeInterval(-60).timeIntervalSince1970 * 1_000], at: started),
             jobCall("q1", input: ["cron": "*/15 * * * *", "prompt": "Quarter", "recurring": true], at: started),
             jobResult("q1", ["id": "quarter", "humanSchedule": "Every 15 minutes", "recurring": true,
                              "nextFireAt": reported.timeIntervalSince1970 * 1_000], at: started)]
                + wakeup("w0", in: 3_000, at: started.addingTimeInterval(-60)) + wakeup("w1", in: 900, at: now.addingTimeInterval(-300)),
            conversation: UUID().uuidString.lowercased()
        ).compactMap { ClaudeSubagentTranscriptReader.parseLine(Data($0.utf8)) }
        let held = ClaudeSessionJobs.held(in: running, now: now, runningSince: started)
        XCTAssertEqual(held.map(\.id), ["80000000", "quarter", "w1"], "the later wakeup takes the earlier one's place")
        XCTAssertEqual(held.last?.kind, .wakeup)
        func seconds(_ date: Date?) -> TimeInterval { date?.timeIntervalSince1970 ?? 0 }
        XCTAssertEqual(seconds(held.last?.nextRun(after: now)?.date), seconds(now.addingTimeInterval(600)), accuracy: 0.01)
        XCTAssertEqual(seconds(held[1].nextRun(after: now)?.date), seconds(reported), accuracy: 0.01)
        XCTAssertEqual(held[1].nextRun(after: now)?.isReported, true)
        let hour = Calendar.current.dateInterval(of: .hour, for: now)!.start
        let computed = hour.addingTimeInterval(900) > now ? hour.addingTimeInterval(900) : hour.addingTimeInterval(4_500)
        XCTAssertEqual(held[0].nextRun(after: now)?.date, computed, "a reported run that passed is worked out again")
        XCTAssertEqual(held[0].nextRun(after: now)?.isReported, false)
        XCTAssertEqual(seconds(held[0].endsAt), seconds(started.addingTimeInterval(7 * 86_400)), accuracy: 0.01)
        XCTAssertEqual(ClaudeSessionJobs.held(in: running, now: now, runningSince: nil).map(\.id), ["80000000", "quarter"],
                       "a wakeup lives in the process that armed it")
        let stop: [String: Any] = ["type": "user", "timestamp": Self.timestamp(now),
                                   "message": ["role": "user", "content": "[Request interrupted by user]"] as [String: Any]]
        let stopped = running + (try savedRecords([stop], conversation: "c")).compactMap {
            ClaudeSubagentTranscriptReader.parseLine(Data($0.utf8))
        }
        XCTAssertEqual(ClaudeSessionJobs.held(in: stopped, now: now, runningSince: started).map(\.id), ["80000000", "quarter"])
        for read in [running, stopped] {
            XCTAssertEqual(ClaudeSessionJobs.held(in: read.filter(ClaudeSessionJobs.reads), now: now, runningSince: started),
                           ClaudeSessionJobs.held(in: read, now: now, runningSince: started))
        }

        XCTAssertEqual(ClaudeCron("*/15 9-17 * * 1-5")?.minutes, [0, 15, 30, 45])
        XCTAssertEqual(ClaudeCron("0 0 * * 7")?.daysOfWeek, [0], "7 is Sunday too")
        XCTAssertNil(ClaudeCron("60 * * * *"))
        XCTAssertNil(ClaudeCron("* * * *"))
    }

    func testClaudeIsSentTheClaudeAppsOwnWordsAsAnAutomaticMessage() throws {
        let frame = ClaudeProtocol.restartContinuation(sessionID: "s1")
        XCTAssertEqual(frame["type"]?.stringValue, "user")
        XCTAssertEqual(frame["message"]?["content"]?.stringValue,
            "The app was quit while you were working. Please continue from where you left off.")
        XCTAssertEqual(frame["origin"]?["kind"]?.stringValue, "auto-continuation")
        XCTAssertEqual(frame["session_id"]?.stringValue, "s1")
        XCTAssertNil(frame["uuid"], "Not a queued follow-up")
        XCTAssertNil(frame["priority"])

        XCTAssertEqual(RestartContinuation.claudeRetry, "Try again")
        XCTAssertEqual(ClaudeProtocol.restartContinuation(sessionID: "s1", after: .connection)["message"]?["content"]?
            .stringValue, "Try again")
        XCTAssertEqual(ClaudeProtocol.restartContinuation(sessionID: "s1", after: .sleep)["message"]?["content"]?
            .stringValue, "My computer went to sleep while you were working. Please continue from where you left off.")
        XCTAssertEqual(ClaudeProtocol.restartContinuation(sessionID: "s1", after: .connection)["origin"]?["kind"]?
            .stringValue, "auto-continuation")

        func result(_ text: String, status: JSONValue? = nil, reason: String? = "api_error", kind: String? = nil) -> JSONValue {
            var object: [String: JSONValue] = ["type": .string("result"), "subtype": .string("success"),
                                               "is_error": .bool(true), "result": .string(text)]
            if let reason { object["terminal_reason"] = .string(reason) }
            if let status { object["api_error_status"] = status }
            if let kind { object["api_error"] = .string(kind) }
            return .object(object)
        }
        let cuts: [(JSONValue, TurnCut?)] = [
            (result("API Error: Can't reach the API server — check your internet or DNS (ENOTFOUND)"), .connection),
            (result("API Error: No internet route — check your connection or VPN (ENETUNREACH)"), .connection),
            (result("API Error: Connection dropped (ECONNRESET)"), .connection),
            (result("API Error: Unable to connect to API. Check your internet connection", status: .null), .connection),
            (result("API Error: Request timed out. Check your internet connection and proxy settings"), .connection),
            (result("API Error: Connection to the API was lost (EPIPE). This is usually temporary — try again."), .connection),
            (result("API Error: Connection lost while your computer was asleep"), .sleep),
            (result("API Error: Connection lost while your computer was asleep", kind: "computer_slept"), .sleep),
            (result("API Error: Your computer went to sleep mid-response. The response above may be incomplete.",
                    kind: "computer_slept"), .sleep),
            (result("API Error: Your computer went to sleep before a response was produced. Try again.",
                    kind: "computer_slept"), .sleep),
            (result("API Error: Connection lost mid-response. The response above may be incomplete.",
                    kind: "connection_failed"), .connection),
            (result("API Error: Connection lost before a response was produced. Try again."), .connection),
            (result("API Error: The response stopped arriving. The response above may be incomplete.",
                    kind: "stream_idle_timeout"), nil),
            (result("API Error: The response stalled before a response was produced. Try again.",
                    kind: "stream_idle_timeout"), nil),
            (result("API Error: Server error mid-response. The response above may be incomplete."), nil),
            (result("API Error: Part of the response never arrived. The response above may be incomplete."), nil),
            (result("API Error: The response stream was malformed. The response above may be incomplete."), nil),
            (result("API Error: Unable to connect to API", reason: nil), .connection),
            (result("API Error: Unable to connect to API: SSL certificate has expired"), nil),
            (result("API Error: 500 Internal server error", status: .number(500)), nil),
            (result("API Error: Connection dropped (ECONNRESET)", status: .number(529)), nil),
            (result("Failed to authenticate. API Error: 401"), nil),
            (result("Claude AI usage limit reached", reason: "api_error"), nil),
            (result("", reason: "aborted_streaming"), nil),
            (result("Request timed out", reason: "aborted_tools"), nil),
        ]
        for (frame, cut) in cuts {
            XCTAssertEqual(ClaudeProtocol.turnCut(ofResult: frame), cut, "\(frame)")
        }
        let maxTurns = JSONValue.object(["type": .string("result"), "subtype": .string("error_max_turns"),
                                         "is_error": .bool(true), "terminal_reason": .string("max_turns")])
        let retryable: [(JSONValue, Bool)] = [
            (result("API Error: Connection dropped (ECONNRESET)"), true),
            (result("API Error: Unable to connect to API: SSL certificate has expired", status: .null), true),
            (result("API Error: Connection dropped (ECONNRESET)", reason: nil), true),
            (result("API Error: 500 Internal server error", status: .number(500)), true),
            (result("API Error: Repeated 529 Overloaded errors", status: .number(529)), true),
            (result("API Error: 429 Too many requests"), true),
            (result("API Error: Server error mid-response. The response above may be incomplete."), true),
            (result("Failed to authenticate. API Error: 401"), false),
            (result("API Error: 403 Request not allowed", status: .number(403)), false),
            (result("Prompt is too long", status: .number(400)), false),
            (result("Something broke", reason: nil), false),
            (result("", reason: "aborted_streaming"), false),
            (maxTurns, false),
        ]
        for (frame, transient) in retryable {
            XCTAssertEqual(ClaudeProtocol.endsTurnOnTransientError(frame), transient, "\(frame)")
        }
        func codexError(_ info: JSONValue) -> JSONValue { .object(["message": .string("x"), "codexErrorInfo": info]) }
        XCTAssertTrue(CodexTurnErrorPresentation.isConnectionCut(codexError(.object([
            "responseStreamDisconnected": .object(["httpStatusCode": .null])]))))
        XCTAssertTrue(CodexTurnErrorPresentation.isConnectionCut(codexError(.object(["httpConnectionFailed": .object([:])]))))
        XCTAssertFalse(CodexTurnErrorPresentation.isConnectionCut(codexError(.object([
            "responseStreamDisconnected": .object(["httpStatusCode": .number(429)])]))), "The server's own answer")
        for other in ["serverOverloaded", "usageLimitExceeded", "unauthorized", "internalServerError", "sandboxError", "other"] {
            XCTAssertFalse(CodexTurnErrorPresentation.isConnectionCut(codexError(.string(other))), other)
        }
    }

    func testTheContinuationReadsAsTheAppsNoticeNotThePersonsMessage() throws {
        func record(_ content: JSONValue, origin: String?) -> JSONValue {
            var object: [String: JSONValue] = ["type": .string("user"),
                "message": .object(["role": .string("user"), "content": content])]
            if let origin { object["origin"] = .object(["kind": .string(origin)]) }
            return .object(object)
        }
        let text = JSONValue.string(RestartContinuation.claudeText)
        XCTAssertTrue(ClaudeSubagentTranscriptReader.isClaudesOwnNotice(record(text, origin: "auto-continuation")))
        XCTAssertTrue(ClaudeSubagentTranscriptReader.isClaudesOwnNotice(record(text, origin: nil)))
        XCTAssertTrue(ClaudeSubagentTranscriptReader.isClaudesOwnNotice(record(.array([
            .object(["type": .string("text"), "text": text])]), origin: "auto-continuation")))
        XCTAssertFalse(ClaudeSubagentTranscriptReader.isClaudesOwnNotice(record(text, origin: "human")),
            "The person's own message stays theirs")
        XCTAssertFalse(ClaudeSubagentTranscriptReader.isClaudesOwnNotice(record(.string("Fix the CI failure"),
            origin: "auto-continuation")), "Other automatic messages keep their words")
        XCTAssertTrue(ClaudeSubagentTranscriptReader.isClaudesOwnNotice(record(.string("<task-notification/>"),
            origin: "task-notification")))
    }

    func testCodexStartsTheAppsEmptyUpdateTurnOnlyOnACutOffTurnThroughBothRoutes() async throws {
        for routed in [false, true] {
            let transport = FakeCodexTransport(responses: codexResponses(latest: "interrupted"))
            let adapter = codexAdapter(transport: transport, routed: routed)
            let handle = try await adapter.createSession(.init(localSessionID: UUID(), workspaceURL: URL(filePath: "/tmp"), initialPrompt: nil))
            let continuing = try XCTUnwrap(adapter as? any HarnessInterruptedTurnContinuing)
            let started = try await continuing.continueInterruptedTurn(in: handle, after: .quit)
            XCTAssertTrue(started)
            let requests = await transport.requests
            let start = try XCTUnwrap(requests.first { $0.method == "turn/start" })
            XCTAssertEqual(start.params["threadId"], .string("original"))
            XCTAssertEqual(start.params["input"], .array([]), "No words of Yardlet's own reach the model")
            XCTAssertEqual(start.params["turnTrigger"], .string("app_update_resume"))
            let active = await (adapter as? any CodexComposerProviding)?.activeTurnID(for: handle)
            XCTAssertEqual(active, "continued")
            await adapter.close(handle)
        }
        for (routed, latest, runtime) in [(false, "completed", "idle"), (true, "completed", "idle"),
                                          (false, "failed", "idle"), (true, "interrupted", "active")] {
            let transport = FakeCodexTransport(responses: codexResponses(latest: latest, runtime: runtime))
            let adapter = codexAdapter(transport: transport, routed: routed)
            let handle = try await adapter.createSession(.init(localSessionID: UUID(), workspaceURL: URL(filePath: "/tmp"), initialPrompt: nil))
            let continuing = try XCTUnwrap(adapter as? any HarnessInterruptedTurnContinuing)
            let started = try await continuing.continueInterruptedTurn(in: handle, after: .quit)
            XCTAssertFalse(started, "A turn that ended, or a thread still running, is left as it is (\(latest), \(runtime))")
            let starts = await transport.requests.filter { $0.method == "turn/start" }
            XCTAssertTrue(starts.isEmpty)
            await adapter.close(handle)
        }
    }

    func testAClaudeTurnCutByAQuitContinuesAtTheNextLaunchWithANotice() async throws {
        let fixture = try ClaudeFixture()
        let cut = fixture.session(title: "Cut off", status: .running, updatedAt: Date())
        let finished = fixture.session(title: "Finished", status: .completed, updatedAt: Date().addingTimeInterval(-60))
        try fixture.save(savedRecords([["type": "system", "subtype": "init"]], conversation: cut.providerSessionID!), for: cut)
        let repository = InMemorySessionRepository(sessions: [cut, finished])

        let before = fixture.model(store: SessionStore(sessions: [cut, finished], repository: repository))
        before.recordWorkForRestart(trigger: .quit)
        let record = try XCTUnwrap(RestartResumeRecord.load(from: fixture.defaults))
        XCTAssertEqual(record.trigger, .quit)
        XCTAssertEqual(record.entries.map(\.sessionID), [cut.id], "The finished task is not written down")
        await before.shutdown()

        let after = try await fixture.relaunch(repository: repository)
        XCTAssertEqual(after.store.sessions.first { $0.id == cut.id }?.status, .ready, "A relaunch leaves no turn running")
        await after.continueWorkInterruptedByRestart()
        let transport = try XCTUnwrap(fixture.transports.all.last)
        let sent = await transport.sentValues
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?["message"]?["content"]?.stringValue, RestartContinuation.claudeText)
        XCTAssertEqual(sent.first?["origin"]?["kind"]?.stringValue, "auto-continuation")
        let configuration = await transport.configuration
        XCTAssertEqual(configuration?.providerSessionID, cut.providerSessionID, "The same conversation is resumed")
        XCTAssertEqual(configuration?.resumesExistingSession, true)
        XCTAssertEqual(after.store.sessions.first { $0.id == cut.id }?.status, .running)
        XCTAssertEqual(after.store.sessions.first { $0.id == finished.id }?.status, .completed)
        XCTAssertEqual(after.restartResumeNoticeSessionIDs, [cut.id])
        XCTAssertFalse(after.transcriptBySessionID[cut.id]?.contains {
            if case .user = $0.content { return true }
            return false
        } ?? false, "The continuation is not shown as something the person sent")

        await after.send(HarnessUserInput(text: "Also update the docs"), to: try XCTUnwrap(after.store.sessions.first { $0.id == cut.id }))
        XCTAssertTrue(after.restartResumeNoticeSessionIDs.isEmpty)
        await after.shutdown()
    }

    func testAMessageCutOffBeforeClaudeStartedGoesOutItselfInPlaceOfAContinuation() async throws {
        let fixture = try ClaudeFixture()
        let task = fixture.session(title: "Starting", status: .ready, updatedAt: Date())
        let repository = InMemorySessionRepository(sessions: [task])
        let before = fixture.model(store: SessionStore(sessions: [task], repository: repository))
        fixture.transports.holdsInitialize = true
        let sending = Task { await before.send(HarnessUserInput(text: "Build the release"), to: task) }
        try await waitUntil { !fixture.transports.all.isEmpty }
        before.recordWorkForRestart(trigger: .quit)
        await before.shutdown()
        sending.cancel()

        fixture.transports.holdsInitialize = false
        let after = try await fixture.relaunch(repository: repository)
        after.followUps.load(for: [task.id])
        await after.continueWorkInterruptedByRestart()
        let transport = try XCTUnwrap(fixture.transports.all.last)
        try await waitUntil { await !transport.sentValues.isEmpty }
        let sent = await transport.sentValues
        XCTAssertEqual(sent.map { $0["message"]?["content"]?.stringValue }, ["Build the release"])
        XCTAssertTrue(after.followUps.queue(for: task.id).isEmpty)
        await after.shutdown()
    }

    func testANewTasksFirstMessageGoesOutAfterAQuitBeforeTheAgentStarted() async throws {
        for keepsFirstMessage in [true, false] {
            let fixture = try ClaudeFixture()
            let repository = InMemorySessionRepository(sessions: [])
            let before = fixture.model(store: SessionStore(sessions: [], repository: repository))
            fixture.transports.holdsInitialize = true
            let id = UUID()
            let starting = Task {
                await before.createSession(
                    id: id, harness: .claudeCode, workspaceURL: fixture.root, runtimeExecutableURL: fixture.cli,
                    title: "New", initialPrompt: "Build the release", connection: fixture.connection,
                    sentByPerson: true, keepsFirstMessage: keepsFirstMessage)
            }
            try await waitUntil { await fixture.transports.all.last?.hasHeldInitialize == true }
            let queue = UserDefaultsCodexQueueRepository(defaults: fixture.defaults)
            StateFileWriter.shared.flush()
            XCTAssertEqual(queue.loadOutgoing(for: id).map(\.item.draft.text), keepsFirstMessage ? ["Build the release"] : [])
            before.recordWorkForRestart(trigger: .quit)
            await before.shutdown()
            fixture.transports.holdsInitialize = false
            await fixture.transports.all.last?.answerHeldInitialize()
            let created = await starting.value
            XCTAssertEqual(created?.id, id)
            StateFileWriter.shared.flush()

            let after = try await fixture.relaunch(repository: repository)
            after.followUps.load(for: [id])
            XCTAssertEqual(after.followUps.queue(for: id).map(\.state), [.pending])
            await after.continueWorkInterruptedByRestart()
            let transport = try XCTUnwrap(fixture.transports.all.last)
            try await waitUntil { await !transport.sentValues.isEmpty }
            let sent = await transport.sentValues
            XCTAssertEqual(sent.map { $0["message"]?["content"]?.stringValue }, ["Build the release"])
            XCTAssertTrue(after.followUps.queue(for: id).isEmpty)
            await after.shutdown()
        }
    }

    func testCommandOutputOnItsWayIsNotTakenForATurnToContinue() throws {
        let fixture = try ClaudeFixture()
        let task = fixture.session(title: "Shell", status: .running, updatedAt: Date())
        let model = fixture.model(store: SessionStore(sessions: [task], repository: InMemorySessionRepository(sessions: [task])))
        XCTAssertEqual(model.tasksContinuingAfterRestart(), [task.id])
        model.continuations.startingShellOutput.insert(task.id)
        XCTAssertTrue(model.tasksContinuingAfterRestart().isEmpty)
        model.recordWorkForRestart(trigger: .quit)
        XCTAssertNil(RestartResumeRecord.load(from: fixture.defaults).flatMap(\.entries.first))
        model.continuations.startingShellOutput.remove(task.id)
        XCTAssertEqual(model.tasksContinuingAfterRestart(), [task.id])
    }

    func testAMessageThatMayHaveArrivedIsNeitherSentAgainNorReplacedByAContinuation() async throws {
        for isSaved in [false, true] {
            let fixture = try ClaudeFixture()
            let cut = fixture.session(title: "Cut off", status: .running, updatedAt: Date())
            let repository = InMemorySessionRepository(sessions: [cut])
            let handedAt = Date()
            let message = OutgoingMessage(item: QueuedFollowUp(draft: CodexComposerDraft("Build the release")), handedAt: handedAt)
            UserDefaultsCodexQueueRepository(defaults: fixture.defaults).saveOutgoing([message], for: cut.id)
            if isSaved {
                try fixture.save(savedRecords([["type": "user", "timestamp": Self.timestamp(handedAt.addingTimeInterval(1)),
                                                "message": ["role": "user", "content": "Build the release"]]],
                                              conversation: cut.providerSessionID!), for: cut)
            } else {
                RestartResumeRecord(trigger: .quit, recordedAt: Date(), entries: [entry(for: cut)]).save(to: fixture.defaults)
            }
            StateFileWriter.shared.flush()
            let after = try await fixture.relaunch(repository: repository)
            after.followUps.load(for: [cut.id])
            await after.continueWorkInterruptedByRestart()
            if isSaved {
                let sent = await fixture.transports.all.last?.sentValues.map { $0["message"]?["content"]?.stringValue }
                XCTAssertEqual(sent, [RestartContinuation.claudeText])
                XCTAssertTrue(after.followUps.queue(for: cut.id).isEmpty)
            } else {
                XCTAssertTrue(fixture.transports.all.isEmpty)
                XCTAssertEqual(after.followUps.queue(for: cut.id).map(\.state), [.failed])
            }
            await after.shutdown()
        }
    }

    func testTheSettingOffContinuesNothing() async throws {
        let fixture = try ClaudeFixture()
        let cut = fixture.session(title: "Cut off", status: .running, updatedAt: Date())
        let jobs = fixture.session(title: "Inbox", status: .ready, updatedAt: Date())
        try fixture.save(savedRecords(sessionJob(at: Date()), conversation: jobs.providerSessionID!), for: jobs)
        let repository = InMemorySessionRepository(sessions: [cut, jobs])
        fixture.defaults.set(false, forKey: RestartResumePreference.key)
        let before = fixture.model(store: SessionStore(sessions: [cut, jobs], repository: repository))
        before.recordWorkForRestart(trigger: .update)
        XCTAssertNil(RestartResumeRecord.load(from: fixture.defaults))
        await before.shutdown()

        RestartResumeRecord(trigger: .quit, recordedAt: Date(), entries: [entry(for: cut)]).save(to: fixture.defaults)
        let after = try await fixture.relaunch(repository: repository)
        await after.continueWorkInterruptedByRestart()
        XCTAssertNil(RestartResumeRecord.load(from: fixture.defaults))
        XCTAssertTrue(fixture.transports.all.isEmpty, "No provider is started")
        XCTAssertTrue(after.restartResumeNoticeSessionIDs.isEmpty)
        await after.shutdown()
    }

    func testAnIdleClaudeTaskWithASessionJobStartsAgainAfterTheCutOffTurnsWithNothingSent() async throws {
        let fixture = try ClaudeFixture()
        let now = Date()
        let cut = fixture.session(title: "Cut off", status: .running, updatedAt: now)
        let jobs = fixture.session(title: "Inbox", status: .ready, updatedAt: now.addingTimeInterval(-60))
        let cancelled = fixture.session(title: "Cancelled", status: .ready, updatedAt: now.addingTimeInterval(-120))
        try fixture.save(savedRecords(sessionJob(at: now.addingTimeInterval(-3_600)),
                                      conversation: jobs.providerSessionID!), for: jobs)
        try fixture.save(savedRecords(sessionJob(at: now.addingTimeInterval(-3_600))
            + [jobCall("delete", name: "CronDelete", input: ["id": "inbox"], at: now.addingTimeInterval(-1_800))],
            conversation: cancelled.providerSessionID!), for: cancelled)
        let sessions = [cut, jobs, cancelled]
        let repository = InMemorySessionRepository(sessions: sessions)
        let before = fixture.model(store: SessionStore(sessions: sessions, repository: repository))
        before.recordWorkForRestart(trigger: .update)
        XCTAssertEqual(RestartResumeRecord.load(from: fixture.defaults)?.entries.map(\.sessionID), [cut.id])
        await before.shutdown()

        let after = try await fixture.relaunch(repository: repository)
        await after.continueWorkInterruptedByRestart()
        var started: [String?] = []
        for transport in fixture.transports.all { started.append(await transport.configuration?.providerSessionID) }
        XCTAssertEqual(started, [cut.providerSessionID, jobs.providerSessionID],
                       "The cut-off turn first, then the task with a job; a cancelled job brings nothing back")
        let relaunched = try await fixture.transport(for: jobs.providerSessionID!)
        let configuration = await relaunched.configuration
        XCTAssertEqual(configuration?.resumesExistingSession, true, "Its own conversation is resumed")
        let sent = await relaunched.sentValues
        XCTAssertTrue(sent.isEmpty, "Nothing is sent: the CLI brings its jobs back itself")
        XCTAssertEqual(after.store.sessions.first { $0.id == jobs.id }?.status, .ready)
        XCTAssertEqual(after.restartResumeNoticeSessionIDs, [cut.id], "Only a continued turn says it was continued")

        try await waitUntil { after.sessionJobs(of: jobs.id).map(\.id) == ["inbox"] }
        XCTAssertEqual(after.scheduledSessionJobs.map(\.session.id), [jobs.id])
        XCTAssertTrue(after.sessionJobs(of: cancelled.id).isEmpty, "A task whose CLI is not running holds none")

        let cutTransport = try await fixture.transport(for: cut.providerSessionID!)
        try fixture.save(savedRecords([jobCall("made", input: ["cron": "0 9 * * *", "prompt": "Morning", "recurring": true],
                                               at: Date()),
                                       jobResult("made", ["id": "morning", "humanSchedule": "Every day at 9:00 AM",
                                                          "recurring": true], at: Date())],
                                      conversation: cut.providerSessionID!), for: cut)
        try await finishTurn(on: cutTransport, calling: "CronCreate", input: ["cron": "0 9 * * *", "prompt": "Morning"])
        try await waitUntil { after.sessionJobs(of: cut.id).map(\.id) == ["morning"] }
        await after.send(HarnessUserInput(text: "Stop checking the inbox"),
                         to: try XCTUnwrap(after.store.sessions.first { $0.id == jobs.id }))
        try fixture.save(savedRecords(sessionJob(at: now.addingTimeInterval(-3_600))
            + [jobCall("stop", name: "CronDelete", input: ["id": "inbox"], at: Date())],
            conversation: jobs.providerSessionID!), for: jobs)
        try await finishTurn(on: relaunched, calling: "CronDelete", input: ["id": "inbox"])
        try await waitUntil { after.sessionJobs(of: jobs.id).isEmpty }
        XCTAssertEqual(after.scheduledSessionJobs.map(\.session.id), [cut.id])
        await after.shutdown()
    }

    func testTheMemorySaverEndsIdleCLIsAndTheNextMessageResumesTheConversation() async throws {
        let fixture = try ClaudeFixture()
        let now = Date()
        let tasks = (0..<6).map { index in
            fixture.session(title: "Task \(index)", status: .ready, updatedAt: now.addingTimeInterval(-600 + 60 * Double(index)))
        }
        for task in tasks {
            try fixture.save(savedRecords([["type": "system", "subtype": "init"]], conversation: task.providerSessionID!), for: task)
        }
        let store = SessionStore(sessions: tasks, repository: InMemorySessionRepository(sessions: tasks))
        store.selectedSessionID = tasks[5].id
        let model = fixture.model(store: store)
        for task in tasks { await model.resume(task) }
        XCTAssertEqual(tasks.filter { model.isAttached($0.id) }.count, 6)
        try await store.updateSession(id: tasks[0].id, status: .running)
        let memory: UInt64 = 16 << 30
        func attached() -> [Bool] { tasks.map { model.isAttached($0.id) } }

        fixture.defaults.set(false, forKey: MemorySaverPreference.key)
        await model.checkHarnessMemory(now: now.addingTimeInterval(4 * 3_600), pressure: .critical, physicalMemory: memory)
        XCTAssertEqual(attached(), Array(repeating: true, count: 6), "Off, nothing ends")
        fixture.defaults.set(true, forKey: MemorySaverPreference.key)

        await model.checkHarnessMemory(now: now.addingTimeInterval(120), pressure: .warning, physicalMemory: memory)
        XCTAssertEqual(attached(), [true, false, false, false, true, true],
                       "The longest idle end until three run; the one in a turn and the one on screen stay")
        await model.checkHarnessMemory(now: now.addingTimeInterval(150), pressure: .warning, physicalMemory: memory)
        XCTAssertEqual(attached(), [true, false, false, false, true, true], "One warning sweep a minute")
        await model.checkHarnessMemory(now: now.addingTimeInterval(160), pressure: .critical, physicalMemory: memory)
        XCTAssertEqual(attached(), [true, false, false, false, false, true],
                       "A rise to critical sweeps at once and ends every idle one")

        let ended = try await fixture.transport(for: tasks[1].providerSessionID!)
        let stops = await ended.stopCount
        XCTAssertEqual(stops, 1)
        let idle = try XCTUnwrap(model.store.sessions.first { $0.id == tasks[1].id })
        XCTAssertEqual(idle.status, .ready, "Ended to save memory, not failed")
        await model.send(HarnessUserInput(text: "Next step"), to: idle)
        var processes: [FakeClaudeTransport] = []
        for transport in fixture.transports.all where await transport.configuration?.providerSessionID == idle.providerSessionID {
            processes.append(transport)
        }
        XCTAssertEqual(processes.count, 2)
        let resumed = try XCTUnwrap(processes.last)
        let configuration = await resumed.configuration
        XCTAssertEqual(configuration?.resumesExistingSession, true, "The same conversation resumes")
        let sent = await resumed.sentValues
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(model.isAttached(idle.id))
        await model.shutdown()
    }

    func testTheMemorySaverLimitsIdleRuntimesAndGoesFurtherUnderPressure() {
        let now = Date()
        let memory: UInt64 = 48 << 30
        func runtimes(_ kind: HarnessMemorySaver.Kind, _ count: Int, idle: TimeInterval = 600,
                      keptBy: String? = nil) -> [HarnessMemorySaver.Runtime] {
            (0..<count).map { index in
                .init(task: UUID(), kind: kind, idleSince: now.addingTimeInterval(-idle - Double(count - index) / 10),
                      keptBy: keptBy)
            }
        }
        let kept = runtimes(.claudeProcess, 4, keptBy: "turn")
        let claude = runtimes(.claudeProcess, 14)
        let codex = runtimes(.codexThread, 12)
        let acp = runtimes(.acpSession, 13)
        let all = kept + claude + codex + acp
        func releases(_ pressure: MacLoad.MemoryPressure?, _ runtimes: [HarnessMemorySaver.Runtime] = all) -> Set<UUID> {
            Set(HarnessMemorySaver.releases(runtimes, now: now, pressureSweep: pressure, physicalMemory: memory))
        }
        XCTAssertEqual(releases(nil), Set(claude.prefix(4).map(\.task) + codex.prefix(2).map(\.task) + acp.prefix(9).map(\.task)),
                       "Claude and Codex keep 10; ACP keeps 4")
        XCTAssertEqual(releases(.warning), Set(claude.prefix(10).map(\.task) + codex.prefix(7).map(\.task)
                                               + acp.prefix(11).map(\.task)),
                       "A warning leaves 8 CLIs running, 4 of them kept, 5 idle Codex threads, and 2 ACP sessions")
        XCTAssertEqual(releases(.critical), Set(claude.map(\.task) + codex.map(\.task) + acp.map(\.task)),
                       "Critical takes every idle one")
        let unseen = runtimes(.acpSession, 1, idle: 4 * 3_600)
        XCTAssertEqual(releases(nil, unseen), Set(unseen.map(\.task)), "An ACP session unseen for hours is released too")
        let justEnded = runtimes(.claudeProcess, 2, idle: 0)
        XCTAssertEqual(releases(.critical, kept + justEnded), [], "Nor a kept one, nor one whose turn just ended")
        let manyJustEnded = runtimes(.claudeProcess, 12, idle: 0) + runtimes(.codexThread, 12, idle: 0)
        for pressure in [nil, MacLoad.MemoryPressure.warning, .critical] {
            XCTAssertEqual(releases(pressure, manyJustEnded), [], "The limit of 10 waits for a turn that just ended too")
        }
        XCTAssertEqual(releases(.warning, kept + runtimes(.claudeProcess, 8, idle: 30)), [],
                       "A warning waits for a minute idle")

        var last: (at: Date, pressure: MacLoad.MemoryPressure)? = (now, .warning)
        XCTAssertNil(HarnessMemorySaver.pressureSweep(.normal, now: now, last: nil))
        XCTAssertNil(HarnessMemorySaver.pressureSweep(.warning, now: now.addingTimeInterval(30), last: last))
        XCTAssertEqual(HarnessMemorySaver.pressureSweep(.critical, now: now.addingTimeInterval(30), last: last), .critical,
                       "A rise does not wait out the minute")
        XCTAssertEqual(HarnessMemorySaver.pressureSweep(.warning, now: now.addingTimeInterval(60), last: last), .warning)
        last = (now, .critical)
        XCTAssertNil(HarnessMemorySaver.pressureSweep(.warning, now: now.addingTimeInterval(20), last: last))
        XCTAssertNil(HarnessMemorySaver.pressureSweep(.critical, now: now.addingTimeInterval(30), last: last))
        XCTAssertEqual(HarnessMemorySaver.pressureSweep(.critical, now: now.addingTimeInterval(60), last: last), .critical)
    }

    func testTheMemorySaverKeepsTheCLIOfATaskThatStillHasWork() async throws {
        let fixture = try ClaudeFixture()
        let now = Date()
        let tasks = (0..<6).map { fixture.session(title: "Task \($0)", status: .ready, updatedAt: now) }
        try fixture.save(savedRecords(sessionJob(at: now.addingTimeInterval(-60)), conversation: tasks[3].providerSessionID!),
                         for: tasks[3])
        var child = fixture.session(title: "Child", status: .running, updatedAt: now)
        child.parentTaskID = tasks[4].id
        let sessions = tasks + [child]
        let store = SessionStore(sessions: sessions, repository: InMemorySessionRepository(sessions: sessions))
        store.selectedSessionID = child.id
        let model = fixture.model(store: store)
        for task in tasks { await model.resume(task) }
        try await store.updateSession(id: tasks[0].id, status: .waitingForApproval)
        model.followUps.append(QueuedFollowUp(draft: CodexComposerDraft(inputs: [.text("Then this")])), to: tasks[1].id)
        let shell = try await fixture.transport(for: tasks[2].providerSessionID!)
        func frame(_ text: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }
        await shell.emit(try frame(#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_dev","name":"Bash","input":{"command":"npm run dev","run_in_background":true}}]}}"#))
        await shell.emit(try frame(#"{"type":"system","subtype":"task_started","task_id":"bdev","tool_use_id":"toolu_dev","description":"npm run dev","task_type":"local_bash","is_backgrounded":true}"#))
        await shell.emit(try frame(#"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_dev","content":"Running in the background"}]}}"#))
        await shell.emit(try frame(#"{"type":"result","subtype":"success","is_error":false,"result":"Started.","session_id":"s"}"#))
        let shellHome = FileManager.default.temporaryDirectory.appending(path: "restart-resume-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: shellHome, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: shellHome) }
        let terminal = model.taskWorkspaces.state(for: tasks[5].id)
            .terminal(in: shellHome, launch: .isolatedZsh(in: shellHome), taskID: tasks[5].id)
        defer { terminal.stop() }
        _ = terminal.view {
            LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300),
                                     font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                                     options: TerminalOptions(cursorStyle: .steadyBlock, scrollback: 100))
        }
        func keeps() -> [String?] {
            tasks.map { task in model.store.sessions.first { $0.id == task.id }.flatMap(model.memorySaverKeeps) }
        }
        try await waitUntil { keeps() == ["turn", "queued", "background", "schedule", "children", nil] }

        await model.checkHarnessMemory(now: now.addingTimeInterval(4 * 3_600), pressure: .critical, physicalMemory: 16 << 30)
        XCTAssertEqual(tasks.map { model.isAttached($0.id) }, [true, true, true, true, true, false])
        XCTAssertTrue(terminal.isRunning)
        await model.shutdown()
    }

    func testATaskInAWindowNobodySeesGoesByTheSaversLimitsAndComesBack() async throws {
        let fixture = try ClaudeFixture(), now = Date()
        let task = fixture.session(title: "Shown", status: .ready, updatedAt: now)
        let store = SessionStore(sessions: [task], repository: InMemorySessionRepository(sessions: [task]))
        store.selectedSessionID = task.id
        let model = fixture.model(store: store)
        await model.resume(task)
        await model.checkHarnessMemory(now: now.addingTimeInterval(4 * 3_600), pressure: .critical, physicalMemory: 16 << 30)
        XCTAssertEqual(model.memorySaverKeeps(task), "on screen")
        XCTAssertTrue(model.isAttached(task.id))

        model.splitWindows.isSeen = { _ in false }
        XCTAssertNil(model.memorySaverKeeps(task))
        XCTAssertEqual(model.sessionToolOnScreenIDs(), [task.id])
        await model.checkHarnessMemory(now: now.addingTimeInterval(5 * 3_600), pressure: .normal, physicalMemory: 16 << 30)
        XCTAssertTrue(model.isAttached(task.id), "It was seen until this look")
        await model.checkHarnessMemory(now: now.addingTimeInterval(9 * 3_600), pressure: .normal, physicalMemory: 16 << 30)
        XCTAssertFalse(model.isAttached(task.id))

        model.splitWindows.isSeen = { _ in true }
        await model.send(HarnessUserInput(text: "Go on"), to: task)
        XCTAssertTrue(model.isAttached(task.id))
        await model.shutdown()
    }

    func testWhatHoldsATaskForAnAccountMoveAndForTheMemorySaver() async throws {
        struct Holds: Equatable {
            var move: AccountMoveBlocker?
            var moveAfterTurn: AccountMoveBlocker?
            var keep: String?
            init(_ move: AccountMoveBlocker?, _ moveAfterTurn: AccountMoveBlocker?, _ keep: String?) {
                (self.move, self.moveAfterTurn, self.keep) = (move, moveAfterTurn, keep)
            }
        }
        let alone: [(thing: String, holds: Holds)] = [
            ("Nothing", Holds(nil, nil, nil)),
            ("Side chat", Holds(nil, nil, "side chat")),
            ("Turn", Holds(.turn, .turn, "turn")),
            ("Approval", Holds(.turn, .turn, "turn")),
            ("Codex turn", Holds(nil, nil, "turn")),
            ("Shell command", Holds(.shellCommand, .shellCommand, "turn")),
            ("Session tool approval", Holds(.request, .request, "question")),
            ("Queued message", Holds(.messages, nil, "queued")),
            ("Message on its way", Holds(.messages, .messages, "queued")),
            ("Shell output", Holds(.messages, nil, "queued")),
            ("Background command", Holds(.backgroundWork, .backgroundWork, "background")),
            ("Session job", Holds(nil, nil, "schedule")),
            ("Server", Holds(nil, nil, "processes")),
            ("Agent", Holds(.agents, .agents, "children")),
            ("Its child waits for room", Holds(nil, nil, "children")),
            ("Its child works", Holds(nil, nil, "children")),
            ("Waits for room as a child", Holds(.otherChange, .otherChange, nil)),
            ("Starts as a child", Holds(.otherChange, .otherChange, nil)),
            ("Edit", Holds(.edit, .edit, "changing")),
            ("Account switch", Holds(.otherChange, .otherChange, "changing")),
            ("Conversation change", Holds(.otherChange, .otherChange, "changing")),
            ("Runtime starting", Holds(.otherChange, .otherChange, "changing")),
            ("Cut-off turn", Holds(.otherChange, .otherChange, "continuing")),
            ("Continue after limit", Holds(nil, nil, "continuing")),
        ]
        let piles: [(task: String, steps: [(thing: String, holds: Holds)])] = [
            ("Side chat with a message", [("Queued message", Holds(.messages, nil, "side chat"))]),
            ("Session job and a server", [("Session job", Holds(nil, nil, "schedule")),
                                          ("Server", Holds(nil, nil, "schedule"))]),
            ("Piled for a move", [
                ("Background command", Holds(.backgroundWork, .backgroundWork, "background")),
                ("Agent", Holds(.agents, .agents, "background")),
                ("Starts as a child", Holds(.otherChange, .otherChange, "background")),
                ("Edit", Holds(.edit, .edit, "background")),
                ("Session tool approval", Holds(.request, .request, "question")),
                ("Shell command", Holds(.shellCommand, .shellCommand, "turn")),
                ("Queued message", Holds(.messages, .shellCommand, "turn")),
                ("Turn", Holds(.turn, .turn, "turn")),
            ]),
            ("Piled for the memory saver", [
                ("Continue after limit", Holds(nil, nil, "continuing")),
                ("Edit", Holds(.edit, .edit, "changing")),
                ("Agent", Holds(.edit, .edit, "children")),
                ("Server", Holds(.edit, .edit, "processes")),
                ("Background command", Holds(.edit, .edit, "background")),
                ("Queued message", Holds(.messages, .edit, "queued")),
                ("Session tool approval", Holds(.messages, .request, "question")),
                ("Turn", Holds(.turn, .turn, "turn")),
            ]),
        ]

        let fixture = try ClaudeFixture()
        let now = Date()
        var tasks = Dictionary(uniqueKeysWithValues: (alone.map(\.thing) + piles.map(\.task)).map {
            ($0, fixture.session(title: $0, status: .ready, updatedAt: now))
        })
        tasks["Codex turn"] = SessionRecord(harness: .codex, workspaceURL: fixture.root, runtimeExecutableURL: fixture.cli,
            title: "Codex turn", status: .ready, updatedAt: now, providerSessionID: "thread")
        var child = fixture.session(title: "Child", status: .running, updatedAt: now)
        child.parentTaskID = tasks["Its child works"]?.id
        for title in ["Session job", "Session job and a server"] {
            let task = try XCTUnwrap(tasks[title])
            try fixture.save(savedRecords(sessionJob(at: now.addingTimeInterval(-60)), conversation: task.providerSessionID!),
                             for: task)
        }
        let sideChats = ["Side chat", "Side chat with a message"]
        let sessions = tasks.filter { !sideChats.contains($0.key) }.map(\.value) + [child]
        let store = SessionStore(sessions: sessions, repository: InMemorySessionRepository(sessions: sessions))
        let model = fixture.model(store: store)
        model.continuations.connectionResumeSleep = { _ in try await Task.sleep(for: .seconds(3_600)) }
        for title in sideChats {
            tasks[title] = try await store.createSession(harness: .claudeCode, workspaceURL: fixture.root,
                runtimeExecutableURL: fixture.cli, title: title, selectsSession: false, connection: fixture.connection,
                isTemporary: true)
        }
        store.selectedSessionID = nil

        var servers: [UUID: [TaskServerPort]] = [:]
        var approvals: [Task<Bool, Never>] = []
        var starts: [Task<Void, Never>] = []
        func add(_ thing: String, to title: String) async throws {
            let task = try XCTUnwrap(store.sessions.first { $0.id == tasks[title]?.id }, title)
            let id = task.id
            switch thing {
            case "Nothing", "Side chat", "Its child works": break
            case "Turn": try await store.updateSession(id: id, status: .running)
            case "Approval": try await store.updateSession(id: id, status: .waitingForApproval)
            case "Codex turn":
                let turn = CodexTurnState(id: "turn", status: .inProgress, itemsView: .full, items: [], raw: .null)
                model.codexPresentations[id] = CodexTaskState(thread: CodexThreadState(id: "thread", preview: "",
                    status: .notLoaded, turns: [turn], raw: .null))
            case "Shell command":
                model.runShellCommand("sleep 30", in: task)
                try await waitUntil { model.runningShellCommandBySessionID[id] != nil }
            case "Session tool approval":
                let request = PermissionRequest(id: "approval-\(id)", title: "Start a task", detail: nil, command: nil)
                approvals.append(Task { await model.sessionTools.ask(request, in: id, onChange: {}) })
                try await waitUntil { !model.heldRequests(in: id).isEmpty }
            case "Queued message":
                model.followUps.append(QueuedFollowUp(draft: CodexComposerDraft(inputs: [.text("Then this")])), to: id)
            case "Message on its way":
                let message = QueuedFollowUp(draft: CodexComposerDraft(inputs: [.text("This one")]))
                model.followUps.append(message, to: id)
                XCTAssertTrue(model.followUps.claim(message.id))
            case "Shell output":
                try await store.updateSession(id: id, status: .running)
                model.runShellCommand("true", in: task)
                try await waitUntil { model.pendingShellDeliveries[id]?.isEmpty == false }
                try await store.updateSession(id: id, status: .ready)
            case "Background command":
                model.transcripts[id] = (model.transcriptBySessionID[id] ?? []) + [TranscriptEntry(content: .activity(
                    HarnessActivity(id: "dev-\(id)", kind: "Bash", title: "npm run dev", isBackground: true,
                                    subtask: HarnessSubtaskReference(taskID: "b-\(id)", taskType: "local_bash")),
                    state: .running))]
            case "Session job":
                await model.resume(task)
                try await waitUntil { !model.sessionJobs(of: id).isEmpty }
            case "Server":
                servers[id] = [TaskServerPort(port: 5173, processID: 1, processName: "node")]
                model.resourceMonitor.applyServers(servers)
            case "Agent":
                let run = AgentRun(callerID: id, hostTaskID: id, harness: .claudeCode, prompt: "Survey",
                                   workspaceURL: fixture.root, depth: 1)
                run.state = .running
                model.sessionTools.add(run)
            case "Its child waits for room":
                model.sessionTools.enqueue(.init(id: UUID(), callerID: id, firstMessage: nil, start: { _ in }))
            case "Waits for room as a child":
                model.sessionTools.enqueue(.init(id: id, callerID: UUID(), firstMessage: nil, start: { _ in }))
            case "Starts as a child": model.sessionTools.starting.insert(id)
            case "Edit":
                model.composerDrafts.tasks.draft(for: id).editState = ConversationEditState(session: task, targetID: "t",
                    previousID: nil, originalText: "Earlier", draft: TaskDraftSnapshot(), entries: [])
            case "Account switch": XCTAssertTrue(model.beginAccountSwitch(of: id))
            case "Conversation change": XCTAssertTrue(model.beginConversationChange(of: id))
            case "Runtime starting":
                fixture.transports.holdsInitialize = true
                starts.append(Task { await model.resume(task) })
                try await waitUntil {
                    for transport in fixture.transports.all where await transport.hasHeldInitialize {
                        if await transport.configuration?.providerSessionID == task.providerSessionID { return true }
                    }
                    return false
                }
                fixture.transports.holdsInitialize = false
            case "Cut-off turn": model.continuations.acceptTurnCut(.connection, for: id, at: now)
            case "Continue after limit":
                model.continuations.setUsageLimitAutoContinue(true, resetsAt: now.addingTimeInterval(5 * 3_600), for: task)
            default: XCTFail("No way to add \(thing)")
            }
        }
        func holds(_ title: String) throws -> Holds {
            let task = try XCTUnwrap(store.sessions.first { $0.id == tasks[title]?.id }, title)
            return Holds(model.accountMoveBlocker(of: task), model.accountMoveBlocker(of: task, heldMessagesGoAfter: true),
                         model.memorySaverKeeps(task))
        }

        for (thing, expected) in alone {
            try await add(thing, to: thing)
            XCTAssertEqual(try holds(thing), expected, thing)
        }
        let noMoveChosen: Set = ["Turn", "Approval", "Codex turn", "Account switch", "Conversation change", "Runtime starting",
                                 "Waits for room as a child", "Starts as a child", "Cut-off turn"]
        let sendsWait: Set = ["Message on its way", "Edit", "Account switch", "Conversation change"]
        let continuationsWait: Set = ["Turn", "Approval", "Edit", "Account switch", "Conversation change"]
        let waitingToGo: Set = ["Queued message", "Message on its way", "Shell output"]
        let atWork: Set = ["Turn", "Approval", "Queued message", "Message on its way", "Waits for room as a child",
                           "Starts as a child"]
        let changing = "that task is changing (an account switch or an edit); try again shortly."
        let turnedBack = ["Edit": "the person is editing a message in that task.", "Account switch": changing,
                          "Conversation change": changing]
        let refusing: [String: (actions: Bool, runtime: Bool, conversation: Bool)] = [
            "Account switch": (true, true, false), "Conversation change": (true, false, true)]
        for (thing, _) in alone {
            let task = try XCTUnwrap(store.sessions.first { $0.id == tasks[thing]?.id }, thing)
            XCTAssertEqual(model.canMoveAutomatically(task), !noMoveChosen.contains(thing), thing)
            XCTAssertEqual(model.firstBlocker(of: task, among: TaskBlocker.holdingOffSends) != nil,
                           sendsWait.contains(thing), "Sends, \(thing)")
            XCTAssertEqual(model.firstBlocker(of: task, among: TaskBlocker.holdingOffContinuations) != nil,
                           continuationsWait.contains(thing), "Continuations, \(thing)")
            XCTAssertEqual(model.firstBlocker(of: task, among: TaskBlocker.holdingOffSessionJobRelaunches) != nil,
                           continuationsWait.union(waitingToGo).contains(thing), "Session job relaunches, \(thing)")
            XCTAssertEqual(model.firstBlocker(of: task, among: TaskBlocker.keepingTaskAtWork) != nil,
                           atWork.contains(thing), "At work, \(thing)")
            XCTAssertEqual(model.firstBlocker(of: task, among: TaskBlocker.turningBackTaskMessages)?.turnsBackTaskMessage,
                           turnedBack[thing], "Task messages, \(thing)")
            let refused = refusing[thing] ?? (false, false, false)
            XCTAssertEqual(model.isHeld(task, by: TaskBlocker.holdingOffActions), refused.actions, "Actions, \(thing)")
            XCTAssertEqual(model.isHeld(task, by: TaskBlocker.holdingOffRuntimeUse), refused.runtime, "Runtime use, \(thing)")
            XCTAssertEqual(model.isHeld(task, by: TaskBlocker.holdingOffConversationUse), refused.conversation,
                           "Conversation use, \(thing)")
        }
        for (title, steps) in piles {
            for (thing, expected) in steps {
                try await add(thing, to: title)
                XCTAssertEqual(try holds(title), expected, "\(title), then \(thing)")
            }
        }

        for title in ["Shell command", "Piled for a move"] {
            model.stopShellCommand(in: try XCTUnwrap(tasks[title]))
        }
        for id in tasks.values.map(\.id) { model.sessionTools.refuseApprovals(in: id) }
        for approval in approvals { _ = await approval.value }
        for transport in fixture.transports.all { await transport.answerHeldInitialize() }
        for start in starts { await start.value }
        await model.shutdown()
    }

    func testNextMessageSuggestionsFollowTheTasksOnScreen() async throws {
        let fixture = try ClaudeFixture()
        let tasks = ["Shown", "Idle", "Working", "Own"].map { fixture.session(title: $0, status: .ready, updatedAt: Date()) }
        let store = SessionStore(sessions: tasks, repository: InMemorySessionRepository(sessions: tasks))
        store.selectedSessionID = tasks[0].id
        let model = fixture.model(store: store)
        model.noteMemorySaverScreen()
        func processes(_ task: SessionRecord) async -> [(asked: Bool, sent: Int, stopped: Bool, paused: [Bool])] {
            var found: [(Bool, Int, Bool, [Bool])] = []
            for transport in fixture.transports.all where await transport.configuration?.providerSessionID == task.providerSessionID {
                let requests = await transport.requestedValues.compactMap { $0["request"] }
                found.append((requests.first?["promptSuggestions"] == .bool(true), await transport.sentValues.count,
                              await transport.stopCount > 0,
                              requests.filter { $0["subtype"]?.stringValue == "set_prompt_suggestions_paused" }
                                  .compactMap { $0["paused"]?.boolValue }))
            }
            return found
        }
        func asked(_ task: SessionRecord) async -> [Bool] { await processes(task).map(\.asked) }

        await model.resume(tasks[0])
        await model.resume(tasks[1])
        await model.send(HarnessUserInput(text: "From another task"), to: tasks[2])
        await model.sendPersonsMessage(HarnessUserInput(text: "From the phone"), to: tasks[3])
        var launched: [[Bool]] = []
        for task in tasks { launched.append(await asked(task)) }
        XCTAssertEqual(launched, [[true], [false], [false], [true]],
                       "On screen or the person's own message asks; off screen otherwise does not")

        store.selectedSessionID = tasks[1].id
        try await waitUntil { await asked(tasks[1]) == [false, true] }
        var idle = await processes(tasks[1])
        XCTAssertEqual(idle.map(\.sent), [0, 0], "Started again with no turn")
        XCTAssertEqual(idle.map(\.stopped), [true, false], "The first CLI ended, the new one runs")
        try await waitUntil { await processes(tasks[0]).map(\.paused) == [[true]] }

        store.selectedSessionID = tasks[2].id
        try await waitUntil { await processes(tasks[1]).last?.paused == [true] }
        let stillWorking = await asked(tasks[2])
        XCTAssertEqual(stillWorking, [false], "A CLI in a turn keeps it")
        let working = try await fixture.transport(for: tasks[2].providerSessionID!)
        await working.emit(try JSONDecoder().decode(JSONValue.self, from: Data(
            #"{"type":"result","subtype":"success","is_error":false,"result":"Done.","session_id":"s"}"#.utf8)))
        try await waitUntil { await asked(tasks[2]) == [false, true] }
        let afterTurn = await processes(tasks[2])
        XCTAssertEqual(afterTurn.map(\.sent), [1, 0], "Only the message that started the turn was ever sent")

        store.selectedSessionID = tasks[0].id
        try await waitUntil { await processes(tasks[0]).map(\.paused) == [[true, false]] }
        idle = await processes(tasks[1])
        XCTAssertEqual(idle.count, 2, "Leaving the screen starts nothing again")
        let own = await asked(tasks[3])
        XCTAssertEqual(own, [true])
        await model.shutdown()
    }

    private func finishTurn(on transport: FakeClaudeTransport, calling tool: String, input: [String: Any]) async throws {
        let call: [String: Any] = ["type": "tool_use", "id": "toolu_\(tool)", "name": tool, "input": input]
        let answer: [String: Any] = ["type": "tool_result", "tool_use_id": "toolu_\(tool)", "content": "Done."]
        for frame: [String: Any] in [
            ["type": "assistant", "parent_tool_use_id": NSNull(), "session_id": "s",
             "message": ["role": "assistant", "content": [call]] as [String: Any]],
            ["type": "user", "parent_tool_use_id": NSNull(), "session_id": "s",
             "message": ["role": "user", "content": [answer]] as [String: Any]],
            ["type": "result", "subtype": "success", "is_error": false, "result": "Done.", "session_id": "s"]
        ] {
            let data = try JSONSerialization.data(withJSONObject: frame)
            try await transport.emit(JSONDecoder().decode(JSONValue.self, from: data))
        }
    }

    func testATurnWaitingOnThePersonContinuesWhenOpenedAndAQuestionIsAskedAgain() async throws {
        let fixture = try ClaudeFixture()
        let other = fixture.session(title: "Other", status: .ready, updatedAt: Date())
        let waiting = fixture.session(title: "Needs approval", status: .waitingForApproval, updatedAt: Date().addingTimeInterval(-60))
        let asking = fixture.session(title: "Asks", status: .waitingForApproval, updatedAt: Date().addingTimeInterval(-120))
        let repository = InMemorySessionRepository(sessions: [other, waiting, asking])
        let before = fixture.model(store: SessionStore(sessions: [other, waiting, asking], repository: repository))
        let questions = [
            PermissionQuestion(question: "Which layout?", header: "Layout", options: [.init(label: "Side by side"),
                .init(label: "Stacked")], allowsCustomAnswer: true),
            PermissionQuestion(question: "Which checks run?", header: "Checks", options: [.init(label: "Unit"),
                .init(label: "UI")], allowsMultipleSelections: true, allowsCustomAnswer: true),
            PermissionQuestion(question: "Anything else?", options: [.init(label: "No")], allowsCustomAnswer: true),
        ]
        let question = PermissionRequest(id: "perm-question", title: "Claude has questions", detail: nil, command: nil,
                                         structured: .questions(questions), toolCallID: "toolu_ask")
        await before.accept(HarnessEventEnvelope(localSessionID: asking.id, sequence: 1,
                                                 payload: .permissionRequested(question)))
        before.recordWorkForRestart(trigger: .update)
        let entries = try XCTUnwrap(RestartResumeRecord.load(from: fixture.defaults)?.entries)
        XCTAssertEqual(entries.first { $0.sessionID == waiting.id }?.wasWaitingForApproval, true)
        XCTAssertNil(entries.first { $0.sessionID == waiting.id }?.question, "An approval is not a question")
        XCTAssertEqual(entries.first { $0.sessionID == asking.id }?.question, question)
        await before.shutdown()

        let after = try await fixture.relaunch(repository: repository, selecting: other.id)
        await after.continueWorkInterruptedByRestart()
        XCTAssertTrue(fixture.transports.all.isEmpty, "Nothing runs before the person is there")
        XCTAssertTrue(after.continuesWhenOpened(waiting.id))
        XCTAssertFalse(after.continuesWhenOpened(asking.id), "The question is asked again, not continued")
        let card = try XCTUnwrap(after.heldRequests(in: asking.id).first)
        XCTAssertEqual(card.form, .choices(questions))
        XCTAssertEqual(card.state, .pending)
        let askingTask = try XCTUnwrap(after.store.sessions.first { $0.id == asking.id })
        XCTAssertEqual(askingTask.status, .ready)
        XCTAssertEqual(TaskAttentionProjection.waitingRequest(of: askingTask, detail: after.taskAttentionDetails[asking.id]),
                       .input, "It waits for the person's answer, in the sidebar, the Dock and list_tasks")
        after.recordWorkForRestart(trigger: .quit)
        XCTAssertEqual(RestartResumeRecord.load(from: fixture.defaults)?.entries.first { $0.sessionID == asking.id }?.question,
                       question)

        after.store.selectedSessionID = asking.id
        XCTAssertFalse(after.isAttached(asking.id))
        let steps = try XCTUnwrap(card.form?.questionSteps.map(\.id))
        let remote = await AppModelRemoteBridge(model: after).perform(.answerQuestion(taskID: asking.id.uuidString,
            requestID: card.id, answers: [
                RemoteQuestionAnswer(questionId: steps[0], options: ["Side by side"]),
                RemoteQuestionAnswer(questionId: steps[1], options: ["UI", "Unit"], text: "lint"),
                RemoteQuestionAnswer(questionId: steps[2], skipped: true),
            ]))
        XCTAssertNil(remote)
        try await waitUntil { await fixture.transports.all.last?.sentValues.isEmpty == false }
        let answer = await fixture.transports.all.last?.sentValues.first
        XCTAssertEqual(answer?["message"]?["content"]?.stringValue,
                       "Which layout?\nSide by side\n\nWhich checks run?\nUnit, UI, lint",
                       "The person's message names each question it answers; the skipped one is left out")
        XCTAssertNil(answer?["origin"], "The person's own message, not the app's")
        XCTAssertTrue(after.heldRequests(in: asking.id).isEmpty)
        XCTAssertEqual(after.store.sessions.first { $0.id == asking.id }?.status, .running)

        after.store.selectedSessionID = waiting.id
        try await waitUntil { after.store.sessions.first { $0.id == waiting.id }?.status == .running }
        try await waitUntil { await fixture.transports.all.count == 2 }
        try await waitUntil { await fixture.transports.all.last?.sentValues.isEmpty == false }
        let sent = await fixture.transports.all.last?.sentValues
        XCTAssertEqual(sent?.first?["message"]?["content"]?.stringValue, RestartContinuation.claudeText)
        XCTAssertFalse(after.continuesWhenOpened(waiting.id))
        let continued = await fixture.continuedConversations()
        XCTAssertEqual(continued, [waiting.providerSessionID ?? ""], "Only the approval's turn is continued")
        await after.shutdown()
    }

    func testAQuitBeforeTheRecordIsReadKeepsIt() async throws {
        let fixture = try ClaudeFixture()
        let cut = fixture.session(title: "Cut off", status: .ready, updatedAt: Date())
        let repository = InMemorySessionRepository(sessions: [cut])
        RestartResumeRecord(trigger: .update, recordedAt: Date(), entries: [entry(for: cut)]).save(to: fixture.defaults)
        let early = fixture.model(store: SessionStore(repository: repository))
        early.recordWorkForRestart(trigger: .quit)
        XCTAssertEqual(RestartResumeRecord.load(from: fixture.defaults)?.entries.map(\.sessionID), [cut.id])
        await early.shutdown()
    }

    func testAStoppedTurnIsNotContinuedAgainAndAnUnseenOneIsCounted() async throws {
        let fixture = try ClaudeFixture()
        let shown = fixture.session(title: "Shown", status: .ready, updatedAt: Date())
        let cut = fixture.session(title: "Cut off", status: .running, updatedAt: Date().addingTimeInterval(-60))
        let repository = InMemorySessionRepository(sessions: [shown, cut])
        RestartResumeRecord(trigger: .update, recordedAt: Date(), entries: [entry(for: cut)]).save(to: fixture.defaults)
        let after = try await fixture.relaunch(repository: repository, selecting: shown.id)
        await after.continueWorkInterruptedByRestart()
        XCTAssertEqual(after.store.sessions.first { $0.id == cut.id }?.status, .running)

        after.recordWorkForRestart(trigger: .update)
        XCTAssertEqual(RestartResumeRecord.load(from: fixture.defaults)?.entries.map(\.unseenContinuations), [1])

        after.store.selectedSessionID = cut.id
        after.recordWorkForRestart(trigger: .update)
        XCTAssertEqual(RestartResumeRecord.load(from: fixture.defaults)?.entries.map(\.sessionID), [cut.id])
        XCTAssertEqual(RestartResumeRecord.load(from: fixture.defaults)?.entries.map(\.unseenContinuations), [nil])

        await after.interrupt(try XCTUnwrap(after.store.sessions.first { $0.id == cut.id }))
        XCTAssertEqual(after.store.sessions.first { $0.id == cut.id }?.status, .running)
        after.recordWorkForRestart(trigger: .update)
        XCTAssertNil(RestartResumeRecord.load(from: fixture.defaults))
        XCTAssertTrue(after.restartResumeNoticeSessionIDs.isEmpty, "Stopping takes over from the notice")
        await after.shutdown()
    }

    func testCutOffTasksContinueInTurnWithFourStartingAtOnce() async throws {
        let fixture = try ClaudeFixture()
        let now = Date()
        let tasks = (0..<7).map { index in
            fixture.session(title: "Task \(index)", status: .running, updatedAt: now.addingTimeInterval(-60 * Double(index)))
        }
        let conversations = tasks.compactMap(\.providerSessionID)
        let shown = fixture.session(title: "Shown", status: .ready, updatedAt: now.addingTimeInterval(-3_600))
        let repository = InMemorySessionRepository(sessions: [shown] + tasks)
        let before = fixture.model(store: SessionStore(sessions: [shown] + tasks, repository: repository))
        before.recordWorkForRestart(trigger: .update)
        XCTAssertEqual(RestartResumeRecord.load(from: fixture.defaults)?.entries.count, 7)
        await before.shutdown()

        let after = try await fixture.relaunch(repository: repository, selecting: shown.id)
        let clock = ManualSleep()
        after.restartResumeSleep = { try await clock.sleep(for: $0) }
        await after.continueWorkInterruptedByRestart()
        var continued = await fixture.continuedConversations()
        XCTAssertEqual(continued, Array(conversations[0..<4]), "The four most recent start at once")
        XCTAssertEqual(after.restartResumeLine.waiting, Array(tasks[4...].map(\.id)), "The rest wait their turn, not to be opened")
        XCTAssertEqual(RestartResumeRecord.load(from: fixture.defaults)?.entries.map(\.sessionID).sorted { $0.uuidString < $1.uuidString },
                       tasks[4...].map(\.id).sorted { $0.uuidString < $1.uuidString },
                       "An exit now carries over those waiting, not those starting: one may be what stopped Yardlet")
        try await waitUntil { clock.waiting == 4 }
        XCTAssertEqual(clock.requested.first, RestartResumePolicy.startWindow)

        after.store.selectedSessionID = tasks[6].id
        try await waitUntil { await fixture.continuedConversations().count == 5 }
        continued = await fixture.continuedConversations()
        XCTAssertEqual(continued.last, conversations[6])
        XCTAssertEqual(after.restartResumeLine.waiting, [tasks[4].id, tasks[5].id])
        XCTAssertEqual(after.restartResumeLine.starting.count, 4, "Opened, it did not take a place in line")

        try await fixture.transport(for: conversations[1]).emit(textDelta("Picking up the build."))
        try await waitUntil { await fixture.continuedConversations().count == 6 }
        continued = await fixture.continuedConversations()
        XCTAssertEqual(continued.last, conversations[4])
        XCTAssertEqual(after.restartResumeLine.waiting, [tasks[5].id])
        try await waitUntil { clock.waiting == 4 }

        clock.elapseOldest()
        try await waitUntil { await fixture.continuedConversations().count == 7 }
        continued = await fixture.continuedConversations()
        XCTAssertEqual(continued.last, conversations[5])
        XCTAssertTrue(after.restartResumeLine.waiting.isEmpty)
        XCTAssertEqual(Set(continued), Set(conversations))
        for transport in fixture.transports.all {
            let continuations = await transport.sentValues.filter {
                $0["message"]?["content"]?.stringValue == RestartContinuation.claudeText
            }
            XCTAssertEqual(continuations.count, 1, "Each is asked once")
        }
        XCTAssertEqual(after.restartResumeNoticeSessionIDs, Set(tasks.map(\.id)))
        clock.elapseAll()
        await after.shutdown()
    }

    func testASecondQuitWritesDownTheContinuedAndTheWaitingTasks() async throws {
        let fixture = try ClaudeFixture()
        let now = Date()
        let tasks = (0..<6).map { index in
            fixture.session(title: "Task \(index)", status: .running, updatedAt: now.addingTimeInterval(-60 * Double(index)))
        }
        let approval = fixture.session(title: "Needs approval", status: .waitingForApproval,
                                       updatedAt: now.addingTimeInterval(-600))
        let all = tasks + [approval]
        let shown = fixture.session(title: "Shown", status: .ready, updatedAt: now.addingTimeInterval(-3_600))
        let repository = InMemorySessionRepository(sessions: [shown] + all)
        let first = fixture.model(store: SessionStore(sessions: [shown] + all, repository: repository))
        first.recordWorkForRestart(trigger: .update, now: now)
        await first.shutdown()

        let second = try await fixture.relaunch(repository: repository, selecting: shown.id)
        let clock = ManualSleep()
        second.restartResumeSleep = { try await clock.sleep(for: $0) }
        await second.continueWorkInterruptedByRestart(now: now.addingTimeInterval(60))
        XCTAssertEqual(fixture.transports.all.count, 4)
        XCTAssertEqual(second.tasksContinuingAfterRestart(), Set(all.map(\.id)))
        second.recordWorkForRestart(trigger: .update, now: now.addingTimeInterval(120))
        let record = try XCTUnwrap(RestartResumeRecord.load(from: fixture.defaults))
        XCTAssertEqual(Set(record.entries.map(\.sessionID)), Set(all.map(\.id)), "Nothing is left stopped")
        let entries = Dictionary(uniqueKeysWithValues: record.entries.map { ($0.sessionID, $0) })
        for task in tasks[0..<4] {
            XCTAssertEqual(entries[task.id]?.unseenContinuations, 1, "Continued once unseen")
            XCTAssertNil(entries[task.id]?.interruptedAt, "Cut off again by this quit")
        }
        for task in tasks[4...] + [approval] {
            XCTAssertEqual(entries[task.id]?.interruptedAt, now, "Still due a day after the first quit")
            XCTAssertNil(entries[task.id]?.unseenContinuations)
        }
        XCTAssertEqual(entries[approval.id]?.wasWaitingForApproval, true)
        clock.elapseAll()
        await second.shutdown()
        XCTAssertEqual(fixture.transports.all.count, 4, "A start window that passes as Yardlet quits begins nothing more")

        let third = try await fixture.relaunch(repository: repository, selecting: shown.id)
        let thirdClock = ManualSleep()
        third.restartResumeSleep = { try await thirdClock.sleep(for: $0) }
        await third.continueWorkInterruptedByRestart(now: now.addingTimeInterval(180))
        XCTAssertEqual(fixture.transports.all.count, 8)
        XCTAssertEqual(third.restartResumeLine.waiting, [tasks[4].id, tasks[5].id])
        XCTAssertTrue(third.continuesWhenOpened(approval.id))
        thirdClock.elapseAll()
        await third.shutdown()
    }

    func testAnUnseenTurnContinuesAfterThreeQuitsInARowAndThenStaysStopped() async throws {
        let fixture = try ClaudeFixture()
        let cut = fixture.session(title: "Cut off", status: .running, updatedAt: Date())
        let shown = fixture.session(title: "Shown", status: .ready, updatedAt: Date().addingTimeInterval(-3_600))
        let repository = InMemorySessionRepository(sessions: [shown, cut])
        let first = fixture.model(store: SessionStore(sessions: [shown, cut], repository: repository))
        first.recordWorkForRestart(trigger: .quit)
        await first.shutdown()

        let limit = RestartResumePolicy.unseenContinuationLimit
        XCTAssertEqual(limit, 3)
        for count in 1...limit {
            let launch = try await fixture.relaunch(repository: repository, selecting: shown.id)
            await launch.continueWorkInterruptedByRestart()
            XCTAssertEqual(fixture.transports.all.count, count, "Continued after quit \(count)")
            XCTAssertEqual(launch.store.sessions.first { $0.id == cut.id }?.status, .running)
            launch.recordWorkForRestart(trigger: .quit)
            let entries = RestartResumeRecord.load(from: fixture.defaults)?.entries ?? []
            if count < limit {
                XCTAssertEqual(entries.map(\.unseenContinuations), [count])
            } else {
                XCTAssertTrue(entries.isEmpty, "A fourth time in a row is not written down")
                XCTAssertTrue(launch.tasksContinuingAfterRestart().isEmpty)
            }
            await launch.shutdown()
        }
        let last = try await fixture.relaunch(repository: repository, selecting: shown.id)
        await last.continueWorkInterruptedByRestart()
        XCTAssertEqual(fixture.transports.all.count, limit, "It stays stopped")
        XCTAssertEqual(last.store.sessions.first { $0.id == cut.id }?.status, .ready)

        last.store.selectedSessionID = cut.id
        await last.send(HarnessUserInput(text: "Carry on"), to: try XCTUnwrap(last.store.sessions.first { $0.id == cut.id }))
        last.store.selectedSessionID = shown.id
        last.recordWorkForRestart(trigger: .quit)
        XCTAssertEqual(RestartResumeRecord.load(from: fixture.defaults)?.entries.map(\.unseenContinuations), [nil])
        await last.shutdown()
    }

    func testAForceQuitContinuesWhatRanAsAQuitWould() async throws {
        let fixture = try ClaudeFixture()
        let cut = fixture.session(title: "Cut off", status: .running, updatedAt: Date())
        let shown = fixture.session(title: "Shown", status: .ready, updatedAt: Date().addingTimeInterval(-3_600))
        let repository = InMemorySessionRepository(sessions: [shown, cut])
        RestartResumeRecord(trigger: .quit, recordedAt: Date(), entries: [entry(for: cut)]).save(to: fixture.defaults)
        func keptCounts() -> [Int?]? { RestartResumeRecord.load(from: fixture.defaults)?.entries.map(\.unseenContinuations) }

        for launch in 1...2 {
            let model = try await fixture.relaunch(repository: repository, selecting: shown.id)
            model.continuations.restartRecordDelay = .milliseconds(10)
            await model.continueWorkInterruptedByRestart()
            XCTAssertEqual(fixture.transports.all.count, launch, "Continued after force quit \(launch)")
            XCTAssertEqual(model.store.sessions.first { $0.id == cut.id }?.status, .running)
            await fixture.transports.all.last?.emit(textDelta("Picking up where I left off."))
            try await waitUntil { keptCounts() == [launch] }
            if launch == 2 {
                try await finishTurn(on: try XCTUnwrap(fixture.transports.all.last), calling: "Read", input: ["file_path": "README.md"])
                try await waitUntil { RestartResumeRecord.load(from: fixture.defaults) == nil }
            }
            await model.shutdown()
        }

        let last = try await fixture.relaunch(repository: repository, selecting: shown.id)
        await last.continueWorkInterruptedByRestart()
        XCTAssertEqual(fixture.transports.all.count, 2, "A turn that ended is not continued")
        XCTAssertTrue(last.restartResumeNoticeSessionIDs.isEmpty)
        await last.shutdown()
    }

    func testACodexThreadCutByAnyQuitContinuesWithTheAppsEmptyTurnUnlessStoppedOrAsking() async throws {
        let root = try directory()
        let executable = root.appending(path: "codex")
        try Data("#!/bin/sh\nprintf 'codex-cli 0.163.0\\n'\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let defaults = try suite()
        let session = SessionRecord(harness: .codex, workspaceURL: root, runtimeExecutableURL: executable,
            title: "Cut by a quit", status: .running, providerSessionID: "original", environmentScope: .yardlet)
        let repository = InMemorySessionRepository(sessions: [session])
        for trigger in [RestartTrigger.quit, .update] {
            let transport = FakeCodexTransport(responses: codexResponses(latest: "interrupted"))
            let adapter = codexAdapter(transport: transport, routed: true, executable: executable)
            func model(_ store: SessionStore) -> AppModel {
                AppModel(store: store, runtimeSelections: RuntimeSelectionStore(defaults: defaults),
                    registry: HarnessRegistry { _, _ in adapter },
                    codexQueueRepository: UserDefaultsCodexQueueRepository(defaults: defaults), preferences: defaults,
                    codexPendingRequestRepository: UserDefaultsCodexPendingServerRequestRepository(defaults: defaults),
                    codexTimelineItemRepository: UserDefaultsCodexTimelineItemRepository(defaults: defaults),
                    codexHistorySelectionRepository: UserDefaultsCodexHistorySelectionRepository(defaults: defaults),
                    transcriptRepository: UserDefaultsTranscriptRepository(defaults: defaults),
                    restoresIndexOnLaunch: false)
            }
            try await repository.upsert(session)
            let before = model(SessionStore(sessions: [session], repository: repository))
            XCTAssertEqual(before.tasksContinuingAfterRestart(), [session.id])
            before.recordWorkForRestart(trigger: trigger)
            XCTAssertEqual(RestartResumeRecord.load(from: defaults)?.entries.map(\.sessionID), [session.id],
                "Yardlet continues a Codex thread after any quit, not only an update (\(trigger))")
            await before.shutdown()
            let store = SessionStore(repository: repository)
            try await store.restore()
            let after = model(store)
            await after.continueWorkInterruptedByRestart()
            let starts = await transport.requests.filter { $0.method == "turn/start" }
            XCTAssertEqual(starts.count, 1)
            XCTAssertEqual(starts.first?.params["input"], .array([]), "Still the Codex app's empty turn")
            XCTAssertEqual(starts.first?.params["turnTrigger"], .string("app_update_resume"))
            XCTAssertEqual(after.restartResumeNoticeSessionIDs, [session.id])
            let continued = try XCTUnwrap(after.store.sessions.first)
            XCTAssertEqual(continued.status, .running)

            after.store.selectedSessionID = session.id
            XCTAssertEqual(after.tasksContinuingAfterRestart(), [session.id])
            await after.interrupt(continued)
            XCTAssertTrue(after.tasksContinuingAfterRestart().isEmpty, "A Codex turn the person stopped stays stopped")
            after.recordWorkForRestart(trigger: trigger)
            XCTAssertNil(RestartResumeRecord.load(from: defaults))
            await after.shutdown()
        }

        let askingDefaults = try suite()
        let asking = SessionRecord(harness: .codex, workspaceURL: root, runtimeExecutableURL: executable,
            title: "Asks", status: .running, providerSessionID: "original", environmentScope: .yardlet)
        let askingRepository = InMemorySessionRepository(sessions: [asking])
        let transport = FakeCodexTransport(responses: codexResponses(latest: "interrupted"))
        let relaunched = FakeCodexTransport(responses: codexResponses(latest: "interrupted"))
        func askingModel(_ store: SessionStore, _ transport: FakeCodexTransport) -> AppModel {
            let adapter = codexAdapter(transport: transport, routed: true, executable: executable)
            return AppModel(store: store, runtimeSelections: RuntimeSelectionStore(defaults: askingDefaults),
                registry: HarnessRegistry { _, _ in adapter },
                codexQueueRepository: UserDefaultsCodexQueueRepository(defaults: askingDefaults), preferences: askingDefaults,
                codexPendingRequestRepository: UserDefaultsCodexPendingServerRequestRepository(defaults: askingDefaults),
                codexTimelineItemRepository: UserDefaultsCodexTimelineItemRepository(defaults: askingDefaults),
                codexHistorySelectionRepository: UserDefaultsCodexHistorySelectionRepository(defaults: askingDefaults),
                transcriptRepository: UserDefaultsTranscriptRepository(defaults: askingDefaults),
                restoresIndexOnLaunch: false)
        }
        try await askingRepository.upsert(asking)
        let before = askingModel(SessionStore(sessions: [asking], repository: askingRepository), transport)
        await before.resume(asking)
        await transport.emit(method: "turn/started", params: .object(["threadId": .string("original"),
            "turn": .object(["id": .string("asking"), "status": .string("inProgress"), "items": .array([])])]))
        await transport.emitServerRequest(id: .string("input-1"), method: "item/tool/requestUserInput", params: .object([
            "threadId": .string("original"), "turnId": .string("asking"), "itemId": .string("item-ask"),
            "questions": .array([.object(["id": .string("q1"), "header": .string("Branch"),
                "question": .string("Which branch?"), "isOther": .bool(true),
                "options": .array([.object(["label": .string("main")]), .object(["label": .string("release")])])])])]))
        try await waitUntil {
            before.codexPresentationBySessionID[asking.id]?.serverRequestsByID.isEmpty == false
                && before.store.sessions.first?.status == .running
        }
        before.recordWorkForRestart(trigger: .update)
        let entry = try XCTUnwrap(RestartResumeRecord.load(from: askingDefaults)?.entries.first)
        XCTAssertEqual(entry.codexQuestion?.id, "s:input-1")
        XCTAssertFalse(entry.wasWaitingForApproval, "The turn ran while it asked; the question says it waits")
        await before.shutdown()

        let store = SessionStore(repository: askingRepository)
        try await store.restore()
        let after = askingModel(store, relaunched)
        await after.continueWorkInterruptedByRestart()
        let continuations = await relaunched.requests.filter { $0.method == "turn/start" }
        XCTAssertTrue(continuations.isEmpty, "No empty turn: the question waits for the person")
        let card = try XCTUnwrap(after.heldRequests(in: asking.id).first)
        XCTAssertEqual(card.id, "s:input-1")
        XCTAssertEqual(card.state, .pending)
        XCTAssertEqual(card.form, .freeText(CodexRequestResponseProjection.questions(entry.codexQuestion?.params)))
        let waitingTask = try XCTUnwrap(after.store.sessions.first)
        XCTAssertEqual(TaskAttentionProjection.waitingRequest(of: waitingTask, detail: after.taskAttentionDetails[asking.id]),
                       .input)
        await after.respondCodex(to: card.id, response: .toolUserInput(answers: ["q1": ["release"]]), in: waitingTask)
        var starts: [CodexRPCRequest] = []
        try await waitUntil {
            starts = await relaunched.requests.filter { $0.method == "turn/start" }
            return !starts.isEmpty
        }
        XCTAssertEqual(starts.count, 1)
        XCTAssertNotEqual(starts.first?.params["turnTrigger"], .string("app_update_resume"))
        XCTAssertEqual(starts.first?.params["input"]?.arrayValue?.first?["text"]?.stringValue, "Which branch?\nrelease",
                       "The person's message names the question it answers")
        XCTAssertTrue(after.heldRequests(in: asking.id).isEmpty)
        await after.shutdown()
    }

    private func antigravityModel(_ store: SessionStore, root: URL, executable: URL, defaults: UserDefaults,
                                  transports: ACPTransportLog, transcripts: UserDefaultsTranscriptRepository,
                                  restoresIndexOnLaunch: Bool = false,
                                  processMemoryReader: (@Sendable (Int32?) -> UInt64?)? = nil) -> AppModel {
        return AppModel(store: store, runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
            registry: HarnessRegistry { _, _ in
                YHPProviderCompatibilityAdapter(
                    adapter: ACPAdapter(kind: .antigravityCLI, executableURL: executable,
                                        transportFactory: { transports.make() },
                                        processMemoryReader: processMemoryReader),
                    manifest: HarnessProtocolCompatibilityManifest.acp(.antigravityCLI))
            },
            modelCatalogs: HarnessModelCatalogStore(locations: HarnessModelSettingsLocations(
                claudeConfigDirectory: root.appending(path: "claude"), codexHome: root.appending(path: "codex-home"),
                codexYardletHome: root.appending(path: "codex-yardlet")), environment: [:]),
            codexQueueRepository: UserDefaultsCodexQueueRepository(defaults: defaults), preferences: defaults,
            codexPendingRequestRepository: UserDefaultsCodexPendingServerRequestRepository(defaults: defaults),
            codexTimelineItemRepository: UserDefaultsCodexTimelineItemRepository(defaults: defaults),
            codexHistorySelectionRepository: UserDefaultsCodexHistorySelectionRepository(defaults: defaults),
            transcriptRepository: transcripts, restoresIndexOnLaunch: restoresIndexOnLaunch)
    }

    func testTheMemorySaverReleasesOnlyACPSessionsItsAgentCanLoadAgain() async throws {
        for loads in [true, false] {
            let transport = FakeACPTransport(canLoadSession: loads)
            let wrapped = YHPProviderCompatibilityAdapter(
                adapter: ACPAdapter(kind: .antigravityCLI, executableURL: URL(filePath: "/tmp/agy"),
                                    transportFactory: { transport }),
                manifest: HarnessProtocolCompatibilityManifest.acp(.antigravityCLI))
            _ = try await wrapped.createSession(
                CreateHarnessSessionRequest(localSessionID: UUID(), workspaceURL: try directory(), initialPrompt: nil))
            XCTAssertEqual((wrapped as any HarnessAdapter as? any HarnessReleasedSessionReopening)?.reopensReleasedSessions,
                           loads, "A session its agent cannot load again would be lost, so it stays")
        }
    }

    func testTheMemorySaverEndsIdleACPSessionsAndTheLastOneEndsTheirProcess() async throws {
        let root = try directory()
        let executable = root.appending(path: "agy")
        try Data("#!/bin/sh\nprintf '1.5.2\\n'\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let defaults = try suite()
        defaults.set(true, forKey: MemorySaverPreference.key)
        let now = Date()
        let tasks = ["acp-a", "acp-b"].map { id in
            SessionRecord(harness: .antigravityCLI, workspaceURL: root, runtimeExecutableURL: executable, title: id,
                          status: .ready, updatedAt: now.addingTimeInterval(-600), providerSessionID: id,
                          environmentScope: .native)
        }
        let transports = ACPTransportLog()
        let store = SessionStore(sessions: tasks, repository: InMemorySessionRepository(sessions: tasks))
        store.selectedSessionID = nil
        let model = antigravityModel(store, root: root, executable: executable, defaults: defaults, transports: transports,
                                     transcripts: UserDefaultsTranscriptRepository(defaults: defaults))
        for task in tasks { await model.resume(task) }
        XCTAssertEqual(tasks.map { model.isAttached($0.id) }, [true, true])
        let transport = try XCTUnwrap(transports.all.first)
        XCTAssertEqual(transports.all.count, 1, "One agy process serves both")

        await model.checkHarnessMemory(now: now.addingTimeInterval(4 * 3_600), pressure: .normal, physicalMemory: 16 << 30)
        XCTAssertEqual(tasks.map { model.isAttached($0.id) }, [false, false], "Unseen for hours, as Claude Code and Codex are")
        let stops = await transport.stopCount
        XCTAssertEqual(stops, 1, "The last session released ends the process, which is what frees its MCP servers")
        XCTAssertEqual(model.store.sessions.map(\.status), [.ready, .ready], "Ended to save memory, not failed")
        await model.shutdown()
    }

    func testSharedACPProcessRecyclesWhenAllSessionsIdleAndMemoryAboveThreshold() async throws {
        let root = try directory()
        let executable = root.appending(path: "agy")
        try Data("#!/bin/sh\nprintf '1.5.2\\n'\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let defaults = try suite()
        defaults.set(true, forKey: MemorySaverPreference.key)
        let now = Date()
        let tasks = ["recycle-a", "recycle-b"].map { id in
            SessionRecord(harness: .antigravityCLI, workspaceURL: root, runtimeExecutableURL: executable, title: id,
                          status: .ready, updatedAt: now.addingTimeInterval(-10), providerSessionID: id,
                          environmentScope: .native)
        }
        let transports = ACPTransportLog()
        let store = SessionStore(sessions: tasks, repository: InMemorySessionRepository(sessions: tasks))
        store.selectedSessionID = nil
        let model = antigravityModel(store, root: root, executable: executable, defaults: defaults, transports: transports,
                                     transcripts: UserDefaultsTranscriptRepository(defaults: defaults),
                                     processMemoryReader: { _ in 2 << 30 })
        model.harnessMemorySaverTiming = HarnessMemorySaver.Timing(acpRecycleIdleGuard: 5)
        for task in tasks { await model.resume(task) }
        let transport = try XCTUnwrap(transports.all.first)
        try await waitUntil { await transport.requestMethods.filter({ $0 == "session/load" }).count >= 2 }
        XCTAssertEqual(tasks.map { model.isAttached($0.id) }, [true, true])

        let checkTime = Date().addingTimeInterval(60)
        await model.checkHarnessMemory(now: checkTime, pressure: .normal, physicalMemory: 16 << 30)
        XCTAssertEqual(tasks.map { model.isAttached($0.id) }, [false, false],
                       "Both sessions detached by shared process recycling")
        let stops = await transport.stopCount
        XCTAssertEqual(stops, 1, "The shared process stops after all sessions are detached")

        let reloaded = try XCTUnwrap(model.store.sessions.first { $0.id == tasks[0].id })
        await model.send(HarnessUserInput(text: "Hello"), to: reloaded)
        let fresh = try XCTUnwrap(transports.all.last)
        try await waitUntil { await fresh.requestValues.contains { $0["method"]?.stringValue == "session/prompt" } }
        let loads = await fresh.requestValues.filter { $0["method"]?.stringValue == "session/load" }
            .compactMap { $0["params"]?["sessionId"]?.stringValue }
        XCTAssertTrue(loads.contains("recycle-a"), "The recycled session reloads on a fresh process")
        await fresh.completePrompt()
        try await waitUntil { model.store.sessions.first { $0.id == tasks[0].id }?.status == .ready }
        await model.shutdown()
    }

    func testSharedACPProcessDoesNotRecycleWhenMemoryBelowThreshold() async throws {
        let root = try directory()
        let executable = root.appending(path: "agy")
        try Data("#!/bin/sh\nprintf '1.5.2\\n'\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let defaults = try suite()
        defaults.set(true, forKey: MemorySaverPreference.key)
        let now = Date()
        let tasks = ["no-recycle-a", "no-recycle-b"].map { id in
            SessionRecord(harness: .antigravityCLI, workspaceURL: root, runtimeExecutableURL: executable, title: id,
                          status: .ready, updatedAt: now.addingTimeInterval(-600), providerSessionID: id,
                          environmentScope: .native)
        }
        let transports = ACPTransportLog()
        let store = SessionStore(sessions: tasks, repository: InMemorySessionRepository(sessions: tasks))
        store.selectedSessionID = nil
        let model = antigravityModel(store, root: root, executable: executable, defaults: defaults, transports: transports,
                                     transcripts: UserDefaultsTranscriptRepository(defaults: defaults),
                                     processMemoryReader: { _ in 1 << 29 })
        for task in tasks { await model.resume(task) }
        let transport = try XCTUnwrap(transports.all.first)
        try await waitUntil { await transport.requestMethods.filter({ $0 == "session/load" }).count >= 2 }
        XCTAssertEqual(tasks.map { model.isAttached($0.id) }, [true, true])

        await model.checkHarnessMemory(now: now.addingTimeInterval(600), pressure: .normal, physicalMemory: 16 << 30)
        XCTAssertEqual(tasks.map { model.isAttached($0.id) }, [true, true],
                       "Under the memory threshold, recycling does not detach sessions")
        await model.shutdown()
    }

    func testACPSessionsUseAShorterUnseenThresholdThanClaudeCodeAndCodex() {
        let now = Date()
        let memory: UInt64 = 48 << 30
        func runtime(_ kind: HarnessMemorySaver.Kind, idle: TimeInterval) -> HarnessMemorySaver.Runtime {
            .init(task: UUID(), kind: kind, idleSince: now.addingTimeInterval(-idle), keptBy: nil)
        }
        let acpAtTwentyMinutes = [runtime(.acpSession, idle: 20 * 60)]
        XCTAssertEqual(HarnessMemorySaver.releases(acpAtTwentyMinutes, now: now, pressureSweep: nil, physicalMemory: memory).count,
                       0, "An ACP session under 30 minutes is not released")
        let acpAtThirtyOneMinutes = [runtime(.acpSession, idle: 31 * 60)]
        XCTAssertEqual(HarnessMemorySaver.releases(acpAtThirtyOneMinutes, now: now, pressureSweep: nil, physicalMemory: memory).count,
                       1, "An ACP session over 30 minutes is released")
        let claudeAtThirtyOneMinutes = [runtime(.claudeProcess, idle: 31 * 60)]
        XCTAssertEqual(HarnessMemorySaver.releases(claudeAtThirtyOneMinutes, now: now, pressureSweep: nil, physicalMemory: memory).count,
                       0, "A Claude process at 31 minutes is not released (3 hour threshold)")
        let codexAtThirtyOneMinutes = [runtime(.codexThread, idle: 31 * 60)]
        XCTAssertEqual(HarnessMemorySaver.releases(codexAtThirtyOneMinutes, now: now, pressureSweep: nil, physicalMemory: memory).count,
                       0, "A Codex thread at 31 minutes is not released (3 hour threshold)")
    }

    func testACPIdleLoadedLimitIsFourAndWarningIsTwoWhileClaudeAndCodexKeepTen() {
        let now = Date()
        let memory: UInt64 = 48 << 30
        func runtimes(_ kind: HarnessMemorySaver.Kind, _ count: Int) -> [HarnessMemorySaver.Runtime] {
            (0..<count).map { .init(task: UUID(), kind: kind, idleSince: now.addingTimeInterval(-600 - Double(count - $0) / 10), keptBy: nil) }
        }
        let acp6 = runtimes(.acpSession, 6)
        let claude12 = runtimes(.claudeProcess, 12)
        let codex12 = runtimes(.codexThread, 12)
        let combined = acp6 + claude12 + codex12
        let released = Set(HarnessMemorySaver.releases(combined, now: now, pressureSweep: nil, physicalMemory: memory))
        XCTAssertEqual(released.intersection(Set(acp6.map(\.task))).count, 2, "ACP keeps 4, releases 2 of 6")
        XCTAssertEqual(released.intersection(Set(claude12.map(\.task))).count, 2, "Claude keeps 10, releases 2 of 12")
        XCTAssertEqual(released.intersection(Set(codex12.map(\.task))).count, 2, "Codex keeps 10, releases 2 of 12")

        let warningReleased = Set(HarnessMemorySaver.releases(combined, now: now, pressureSweep: .warning, physicalMemory: memory))
        XCTAssertEqual(warningReleased.intersection(Set(acp6.map(\.task))).count, 4, "Warning keeps 2 ACP")
        XCTAssertEqual(warningReleased.intersection(Set(codex12.map(\.task))).count, 7, "Warning keeps 5 Codex")
    }

    func testSharedACPProcessRecycleDecisionRequiresMemoryThresholdAndIdleGuard() {
        let now = Date()
        let timing = HarnessMemorySaver.Timing()
        let sessions = [UUID(), UUID()]
        let overThreshold = HarnessMemorySaver.SharedACPLaneStatus(
            sessions: sessions, memoryBytes: 2 << 30,
            latestIdleSince: now.addingTimeInterval(-180),
            hasOpeningSession: false, hasActiveAgentRun: false)
        XCTAssertTrue(HarnessMemorySaver.shouldRecycleLane(overThreshold, now: now, timing: timing),
                      "Above threshold and all idle beyond guard")

        let underThreshold = HarnessMemorySaver.SharedACPLaneStatus(
            sessions: sessions, memoryBytes: 1 << 30,
            latestIdleSince: now.addingTimeInterval(-180),
            hasOpeningSession: false, hasActiveAgentRun: false)
        XCTAssertFalse(HarnessMemorySaver.shouldRecycleLane(underThreshold, now: now, timing: timing),
                       "Under the threshold")

        let recentActivity = HarnessMemorySaver.SharedACPLaneStatus(
            sessions: sessions, memoryBytes: 2 << 30,
            latestIdleSince: now.addingTimeInterval(-60),
            hasOpeningSession: false, hasActiveAgentRun: false)
        XCTAssertFalse(HarnessMemorySaver.shouldRecycleLane(recentActivity, now: now, timing: timing),
                       "Within the idle guard")

        let opening = HarnessMemorySaver.SharedACPLaneStatus(
            sessions: sessions, memoryBytes: 2 << 30,
            latestIdleSince: now.addingTimeInterval(-180),
            hasOpeningSession: true, hasActiveAgentRun: false)
        XCTAssertFalse(HarnessMemorySaver.shouldRecycleLane(opening, now: now, timing: timing),
                       "A session is opening")

        let agentRun = HarnessMemorySaver.SharedACPLaneStatus(
            sessions: sessions, memoryBytes: 2 << 30,
            latestIdleSince: now.addingTimeInterval(-180),
            hasOpeningSession: false, hasActiveAgentRun: true)
        XCTAssertFalse(HarnessMemorySaver.shouldRecycleLane(agentRun, now: now, timing: timing),
                       "An agent run is active")

        let noMemoryReading = HarnessMemorySaver.SharedACPLaneStatus(
            sessions: sessions, memoryBytes: nil,
            latestIdleSince: now.addingTimeInterval(-180),
            hasOpeningSession: false, hasActiveAgentRun: false)
        XCTAssertFalse(HarnessMemorySaver.shouldRecycleLane(noMemoryReading, now: now, timing: timing),
                       "No memory reading available")

        let busySession = HarnessMemorySaver.SharedACPLaneStatus(
            sessions: sessions, memoryBytes: 2 << 30,
            latestIdleSince: nil,
            hasOpeningSession: false, hasActiveAgentRun: false)
        XCTAssertFalse(HarnessMemorySaver.shouldRecycleLane(busySession, now: now, timing: timing),
                       "A session has no idle time")

        let emptySessions = HarnessMemorySaver.SharedACPLaneStatus(
            sessions: [], memoryBytes: 2 << 30,
            latestIdleSince: now.addingTimeInterval(-180),
            hasOpeningSession: false, hasActiveAgentRun: false)
        XCTAssertFalse(HarnessMemorySaver.shouldRecycleLane(emptySessions, now: now, timing: timing),
                       "Empty sessions list must not recycle")
    }

    func testSharedACPProcessRecyclesOnScreenSessionsToo() async throws {
        let root = try directory()
        let executable = root.appending(path: "agy")
        try Data("#!/bin/sh\nprintf '1.5.2\\n'\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let defaults = try suite()
        defaults.set(true, forKey: MemorySaverPreference.key)
        let now = Date()
        let tasks = ["onscreen-a", "onscreen-b"].map { id in
            SessionRecord(harness: .antigravityCLI, workspaceURL: root, runtimeExecutableURL: executable, title: id,
                          status: .ready, updatedAt: now.addingTimeInterval(-10), providerSessionID: id,
                          environmentScope: .native)
        }
        let transports = ACPTransportLog()
        let store = SessionStore(sessions: tasks, repository: InMemorySessionRepository(sessions: tasks))
        store.selectedSessionID = tasks[0].id
        let model = antigravityModel(store, root: root, executable: executable, defaults: defaults, transports: transports,
                                     transcripts: UserDefaultsTranscriptRepository(defaults: defaults),
                                     processMemoryReader: { _ in 2 << 30 })
        model.harnessMemorySaverTiming = HarnessMemorySaver.Timing(acpRecycleIdleGuard: 5)
        for task in tasks { await model.resume(task) }
        let transport = try XCTUnwrap(transports.all.first)
        try await waitUntil { await transport.requestMethods.filter({ $0 == "session/load" }).count >= 2 }
        XCTAssertEqual(tasks.map { model.isAttached($0.id) }, [true, true])

        await model.checkHarnessMemory(now: Date().addingTimeInterval(60), pressure: .normal, physicalMemory: 16 << 30)
        XCTAssertEqual(tasks.map { model.isAttached($0.id) }, [false, false],
                       "On-screen sessions are recycled too when the shared process is over the memory threshold")
        let stops = await transport.stopCount
        XCTAssertEqual(stops, 1, "The process ends when all sessions on its lane are recycled")
        await model.shutdown()
    }

    func testSharedACPProcessUsesLatestIdleTimeNotOldest() async throws {
        let root = try directory()
        let executable = root.appending(path: "agy")
        try Data("#!/bin/sh\nprintf '1.5.2\\n'\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let defaults = try suite()
        defaults.set(true, forKey: MemorySaverPreference.key)
        let now = Date()
        let checkTime = now.addingTimeInterval(200)
        let old = SessionRecord(harness: .antigravityCLI, workspaceURL: root, runtimeExecutableURL: executable,
                                title: "old", status: .ready, updatedAt: now.addingTimeInterval(-600),
                                providerSessionID: "old", environmentScope: .native)
        let recent = SessionRecord(harness: .antigravityCLI, workspaceURL: root, runtimeExecutableURL: executable,
                                   title: "recent", status: .ready, updatedAt: checkTime.addingTimeInterval(-3),
                                   providerSessionID: "recent", environmentScope: .native)
        let tasks = [old, recent]
        let transports = ACPTransportLog()
        let store = SessionStore(sessions: tasks, repository: InMemorySessionRepository(sessions: tasks))
        store.selectedSessionID = nil
        let model = antigravityModel(store, root: root, executable: executable, defaults: defaults, transports: transports,
                                     transcripts: UserDefaultsTranscriptRepository(defaults: defaults),
                                     processMemoryReader: { _ in 2 << 30 })
        model.harnessMemorySaverTiming = HarnessMemorySaver.Timing(acpRecycleIdleGuard: 15)
        for task in tasks { await model.resume(task) }
        let transport = try XCTUnwrap(transports.all.first)
        try await waitUntil { await transport.requestMethods.filter({ $0 == "session/load" }).count >= 2 }

        await model.checkHarnessMemory(now: checkTime, pressure: .normal, physicalMemory: 16 << 30)
        XCTAssertEqual(tasks.map { model.isAttached($0.id) }, [true, true],
                       "The latest idle time (the recent session's 3 s) is under the guard (15 s), so no recycling")
        let stops = await transport.stopCount
        XCTAssertEqual(stops, 0)
        await model.shutdown()
    }

    func testSharedACPProcessGuardCasesPreventRecycling() async throws {
        let root = try directory()
        let executable = root.appending(path: "agy")
        try Data("#!/bin/sh\nprintf '1.5.2\\n'\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let now = Date()
        let tasks = ["guard-a", "guard-b"].map { id in
            SessionRecord(harness: .antigravityCLI, workspaceURL: root, runtimeExecutableURL: executable, title: id,
                          status: .ready, updatedAt: now.addingTimeInterval(-600), providerSessionID: id,
                          environmentScope: .native)
        }

        let defaults1 = try suite()
        defaults1.set(false, forKey: MemorySaverPreference.key)
        let transports1 = ACPTransportLog()
        let store1 = SessionStore(sessions: tasks, repository: InMemorySessionRepository(sessions: tasks))
        store1.selectedSessionID = nil
        let model1 = antigravityModel(store1, root: root, executable: executable, defaults: defaults1, transports: transports1,
                                      transcripts: UserDefaultsTranscriptRepository(defaults: defaults1),
                                      processMemoryReader: { _ in 2 << 30 })
        model1.harnessMemorySaverTiming = HarnessMemorySaver.Timing(acpRecycleIdleGuard: 5)
        for task in tasks { await model1.resume(task) }
        let t1 = try XCTUnwrap(transports1.all.first)
        try await waitUntil { await t1.requestMethods.filter({ $0 == "session/load" }).count >= 2 }
        await model1.checkHarnessMemory(now: Date().addingTimeInterval(60), pressure: .normal, physicalMemory: 16 << 30)
        XCTAssertEqual(tasks.map { model1.isAttached($0.id) }, [true, true],
                       "Memory saver off prevents recycling")
        var stops1 = await t1.stopCount
        XCTAssertEqual(stops1, 0)
        await model1.shutdown()

        let defaults2 = try suite()
        defaults2.set(true, forKey: MemorySaverPreference.key)
        let transports2 = ACPTransportLog()
        let store2 = SessionStore(sessions: tasks, repository: InMemorySessionRepository(sessions: tasks))
        store2.selectedSessionID = nil
        let model2 = antigravityModel(store2, root: root, executable: executable, defaults: defaults2, transports: transports2,
                                      transcripts: UserDefaultsTranscriptRepository(defaults: defaults2),
                                      processMemoryReader: { _ in 2 << 30 })
        model2.harnessMemorySaverTiming = HarnessMemorySaver.Timing(acpRecycleIdleGuard: 5)
        for task in tasks { await model2.resume(task) }
        let t2 = try XCTUnwrap(transports2.all.first)
        try await waitUntil { await t2.requestMethods.filter({ $0 == "session/load" }).count >= 2 }
        let busy = try XCTUnwrap(model2.store.sessions.first { $0.id == tasks[0].id })
        await model2.send(HarnessUserInput(text: "Work"), to: busy)
        try await waitUntil { await t2.pendingPromptCount == 1 }
        await model2.checkHarnessMemory(now: Date().addingTimeInterval(60), pressure: .normal, physicalMemory: 16 << 30)
        XCTAssertEqual(tasks.map { model2.isAttached($0.id) }, [true, true],
                       "An active turn keeps its session busy and prevents recycling of the shared process")
        stops1 = await t2.stopCount
        XCTAssertEqual(stops1, 0)
        await t2.completePrompt()
        try await waitUntil { model2.store.sessions.first { $0.id == tasks[0].id }?.status == .ready }
        await model2.shutdown()

        let noLoad = FakeACPTransport(canLoadSession: false, exposesAntigravity: true)
        let wrapped = YHPProviderCompatibilityAdapter(
            adapter: ACPAdapter(kind: .antigravityCLI, executableURL: executable,
                                transportFactory: { noLoad },
                                processMemoryReader: { _ in 2 << 30 }),
            manifest: HarnessProtocolCompatibilityManifest.acp(.antigravityCLI))
        _ = try await wrapped.createSession(
            CreateHarnessSessionRequest(localSessionID: UUID(), workspaceURL: root, initialPrompt: nil))
        let statuses = await (wrapped as! HarnessSharedProcessRecycling).sharedLaneStatuses(
            idleSince: [:], busySessions: [], sessionsWithActiveAgentRuns: [])
        XCTAssertTrue(statuses.isEmpty,
                      "An agent that does not advertise loadSession returns no lane statuses")
    }

    func testSharedACPProcessRecyclingAccountsForAgentRunState() async throws {
        let root = try directory()
        let executable = root.appending(path: "agy")
        try Data("#!/bin/sh\nprintf '1.5.2\\n'\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let defaults = try suite()
        defaults.set(true, forKey: MemorySaverPreference.key)
        let now = Date()
        let host = SessionRecord(harness: .antigravityCLI, workspaceURL: root, runtimeExecutableURL: executable,
                                 title: "host", status: .ready, updatedAt: now.addingTimeInterval(-10),
                                 providerSessionID: "host", environmentScope: .native)
        let tasks = [host]
        let transports = ACPTransportLog()
        let store = SessionStore(sessions: tasks, repository: InMemorySessionRepository(sessions: tasks))
        store.selectedSessionID = nil
        let model = antigravityModel(store, root: root, executable: executable, defaults: defaults, transports: transports,
                                     transcripts: UserDefaultsTranscriptRepository(defaults: defaults),
                                     processMemoryReader: { _ in 2 << 30 })
        model.harnessMemorySaverTiming = HarnessMemorySaver.Timing(acpRecycleIdleGuard: 5)
        await model.resume(host)
        let transport = try XCTUnwrap(transports.all.first)
        try await waitUntil { await transport.requestMethods.contains { $0 == "session/load" } }

        let run = AgentRun(callerID: host.id, hostTaskID: host.id, harness: .antigravityCLI,
                           prompt: "Survey", workspaceURL: root, depth: 1)
        let adapter = try XCTUnwrap(model.adaptersBySessionID[host.id])
        let runHandle = try await adapter.createSession(
            CreateHarnessSessionRequest(localSessionID: run.id, workspaceURL: root, initialPrompt: nil))
        run.adapter = adapter
        run.handle = runHandle
        run.state = .running
        model.sessionTools.add(run)

        await model.checkHarnessMemory(now: Date().addingTimeInterval(60), pressure: .normal, physicalMemory: 16 << 30)
        XCTAssertTrue(model.isAttached(host.id), "An active agent run keeps its host session busy")
        var stops = await transport.stopCount
        XCTAssertEqual(stops, 0, "Active agent run prevents recycling")

        run.state = .completed
        run.idleSince = .now
        await model.checkHarnessMemory(now: Date().addingTimeInterval(60), pressure: .normal, physicalMemory: 16 << 30)
        XCTAssertTrue(model.isAttached(host.id), "A just-idle agent run is within the guard period")
        XCTAssertNotNil(run.handle, "The agent run's handle is kept during the guard period")
        stops = await transport.stopCount
        XCTAssertEqual(stops, 0, "Just-idle agent run within guard prevents recycling")

        run.idleSince = .now.advanced(by: .seconds(-10))
        await model.checkHarnessMemory(now: Date().addingTimeInterval(60), pressure: .normal, physicalMemory: 16 << 30)
        XCTAssertNil(run.handle, "Past-guard idle agent run's handle is cleared")
        XCTAssertFalse(run.isIdle, "Recycled agent run is no longer idle")
        stops = await transport.stopCount
        XCTAssertEqual(stops, 1, "Process stops when all sessions on the lane are recycled")
        await model.shutdown()

        let defaults4 = try suite()
        defaults4.set(true, forKey: MemorySaverPreference.key)
        let transports4 = ACPTransportLog()
        let store4 = SessionStore(sessions: [], repository: InMemorySessionRepository(sessions: []))
        let model4 = antigravityModel(store4, root: root, executable: executable, defaults: defaults4, transports: transports4,
                                      transcripts: UserDefaultsTranscriptRepository(defaults: defaults4),
                                      processMemoryReader: { _ in 2 << 30 })
        model4.harnessMemorySaverTiming = HarnessMemorySaver.Timing(acpRecycleIdleGuard: 5)
        let soloRun = AgentRun(callerID: UUID(), hostTaskID: UUID(), harness: .antigravityCLI,
                               prompt: "Solo", workspaceURL: root, depth: 1)
        let soloAdapter = YHPProviderCompatibilityAdapter(
            adapter: ACPAdapter(kind: .antigravityCLI, executableURL: executable,
                                transportFactory: { transports4.make() },
                                processMemoryReader: { _ in 2 << 30 }),
            manifest: HarnessProtocolCompatibilityManifest.acp(.antigravityCLI))
        let soloHandle = try await soloAdapter.createSession(
            CreateHarnessSessionRequest(localSessionID: soloRun.id, workspaceURL: root, initialPrompt: nil))
        soloRun.adapter = soloAdapter
        soloRun.handle = soloHandle
        soloRun.state = .completed
        soloRun.idleSince = .now.advanced(by: .seconds(-10))
        model4.sessionTools.add(soloRun)
        await model4.checkHarnessMemory(now: Date().addingTimeInterval(60), pressure: .normal, physicalMemory: 16 << 30)
        XCTAssertNil(soloRun.handle, "AgentRun-only lane is discovered via sessionTools.runs path and recycled")
        XCTAssertFalse(soloRun.isIdle, "Recycled solo agent run is no longer idle")
        let soloTransport = try XCTUnwrap(transports4.all.first)
        let soloStops = await soloTransport.stopCount
        XCTAssertEqual(soloStops, 1, "Process stops when the solo agent run lane is recycled")
        await model4.shutdown()
    }

    func testATaskBusyWhenItsCLIChangesLeavesTheOldProcessOnceItSettlesAndLoadsItsConversationOnTheNewOne() async throws {
        let root = try directory()
        let executable = root.appending(path: "agy")
        try Data("#!/bin/sh\nprintf '1.5.2\\n'\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let defaults = try suite()
        defaults.set(false, forKey: MemorySaverPreference.key)
        let now = Date()
        let tasks = ["acp-idle", "acp-busy"].map { id in
            SessionRecord(harness: .antigravityCLI, workspaceURL: root, runtimeExecutableURL: executable, title: id,
                          status: .ready, updatedAt: now, providerSessionID: id, environmentScope: .native)
        }
        let transports = ACPTransportLog()
        let store = SessionStore(sessions: tasks, repository: InMemorySessionRepository(sessions: tasks))
        store.selectedSessionID = tasks[1].id
        let model = antigravityModel(store, root: root, executable: executable, defaults: defaults, transports: transports,
                                     transcripts: UserDefaultsTranscriptRepository(defaults: defaults))
        for task in tasks { await model.resume(task) }
        let old = try XCTUnwrap(transports.all.first)
        let busy = try XCTUnwrap(model.store.sessions.first { $0.id == tasks[1].id })
        await model.send(HarnessUserInput(text: "Work"), to: busy)
        try await waitUntil { await old.pendingPromptCount == 1 && model.store.sessions.first { $0.id == tasks[1].id }?.status == .running }

        await model.harnessRuntimeChanged(.antigravityCLI)
        XCTAssertEqual(tasks.map { model.isAttached($0.id) }, [false, true], "A turn is never cut by a CLI change")
        await model.checkHarnessMemory(now: now.addingTimeInterval(60), pressure: .normal, physicalMemory: 16 << 30)
        XCTAssertTrue(model.isAttached(tasks[1].id), "Still in its turn")
        var stops = await old.stopCount
        XCTAssertEqual(stops, 0)

        await old.completePrompt()
        try await waitUntil { model.store.sessions.first { $0.id == tasks[1].id }?.status == .ready }
        await model.checkHarnessMemory(now: now.addingTimeInterval(120), pressure: .normal, physicalMemory: 16 << 30)
        XCTAssertFalse(model.isAttached(tasks[1].id), "Settled, it leaves the old CLI though the memory saver is off")
        stops = await old.stopCount
        XCTAssertEqual(stops, 1, "The old CLI's process ends with its last task")

        let settled = try XCTUnwrap(model.store.sessions.first { $0.id == tasks[1].id })
        XCTAssertEqual(settled.status, .ready)
        await model.send(HarnessUserInput(text: "Next step"), to: settled)
        let fresh = try XCTUnwrap(transports.all.last)
        XCTAssertFalse(fresh === old)
        try await waitUntil {
            await fresh.requestValues.contains { $0["method"]?.stringValue == "session/prompt" }
        }
        let requests = await fresh.requestValues
        XCTAssertEqual(requests.filter { $0["method"]?.stringValue == "session/load" }
            .compactMap { $0["params"]?["sessionId"]?.stringValue }, ["acp-busy"], "The same conversation loads again")
        XCTAssertEqual(requests.last { $0["method"]?.stringValue == "session/prompt" }?["params"]?["sessionId"]?.stringValue,
                       "acp-busy")
        await fresh.completePrompt()
        try await waitUntil { model.store.sessions.first { $0.id == tasks[1].id }?.status == .ready }
        await model.checkHarnessMemory(now: now.addingTimeInterval(180), pressure: .normal, physicalMemory: 16 << 30)
        XCTAssertTrue(model.isAttached(tasks[1].id), "Idle on the new CLI, it is no longer released")
        let freshStops = await fresh.stopCount
        XCTAssertEqual(freshStops, 0)
        await model.shutdown()
    }

    func testAnACPTurnCutByAQuitContinuesWithTheClaudeAppsWordsOnTheLoadedSession() async throws {
        let root = try directory()
        let executable = root.appending(path: "agy")
        try Data("#!/bin/sh\nprintf '1.5.2\\n'\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let defaults = try suite()
        let session = SessionRecord(harness: .antigravityCLI, workspaceURL: root, runtimeExecutableURL: executable,
            title: "Cut by a quit", status: .running, providerSessionID: "acp-session-1", environmentScope: .native)
        let repository = InMemorySessionRepository(sessions: [session])
        let transcripts = UserDefaultsTranscriptRepository(defaults: defaults)
        transcripts.save([
            TranscriptEntry(content: .user(text: "Build the release")),
            TranscriptEntry(content: .activity(HarnessActivity(id: "call-1", kind: "read", title: "read"), state: .completed)),
            TranscriptEntry(content: .activity(HarnessActivity(id: "call-2", kind: "execute", title: "execute"), state: .running))
        ], for: session.id)
        let transports = ACPTransportLog()
        func model(_ store: SessionStore, restoresIndexOnLaunch: Bool = false) -> AppModel {
            antigravityModel(store, root: root, executable: executable, defaults: defaults, transports: transports,
                             transcripts: transcripts, restoresIndexOnLaunch: restoresIndexOnLaunch)
        }
        try await repository.upsert(session)
        let before = model(SessionStore(sessions: [session], repository: repository))
        XCTAssertEqual(before.tasksContinuingAfterRestart(), [session.id])
        before.recordWorkForRestart(trigger: .update)
        XCTAssertEqual(RestartResumeRecord.load(from: defaults)?.entries.map(\.sessionID), [session.id],
            "An ACP agent's turn is written down as a Claude Code turn is")
        await before.shutdown()

        let after = model(SessionStore(repository: repository), restoresIndexOnLaunch: true)
        await after.restoreIndex()
        let cut = try XCTUnwrap(after.store.sessions.first)
        XCTAssertEqual(cut.status, .ready)
        XCTAssertEqual(cut.completionState, .interrupted, "The index read back says the last run ended under the turn")
        let interrupted = try XCTUnwrap(after.conversationTurns(of: cut).last)
        XCTAssertEqual(interrupted.status, .interrupted)
        XCTAssertEqual(interrupted.work.map(\.phase), [.completed])

        await after.continueWorkInterruptedByRestart()
        let transport = try XCTUnwrap(transports.all.last)
        try await waitUntil { await transport.pendingPromptCount == 1 }
        let requests = await transport.requestValues
        XCTAssertEqual(requests.map { $0["method"]?.stringValue }, ["initialize", "session/load", "session/prompt"],
            "The same conversation is loaded, never a new one, and the continuation is a prompt on it")
        XCTAssertEqual(requests[1]["params"]?["sessionId"]?.stringValue, "acp-session-1")
        XCTAssertEqual(requests[2]["params"]?["sessionId"]?.stringValue, "acp-session-1")
        XCTAssertEqual(requests[2]["params"]?["prompt"]?.arrayValue?.map { $0["text"]?.stringValue },
                       [RestartContinuation.claudeText])
        let continued = try XCTUnwrap(after.store.sessions.first)
        XCTAssertEqual(continued.status, .running)
        XCTAssertEqual(continued.completionState, SessionCompletionState.none, "A turn running again is not cut off")
        XCTAssertEqual(after.restartResumeNoticeSessionIDs, [session.id])
        XCTAssertEqual(after.transcriptBySessionID[session.id]?.compactMap { entry -> String? in
            if case let .user(text, _) = entry.content { return text }
            return nil
        }, ["Build the release"], "The continuation is not shown as something the person sent")
        XCTAssertEqual(try XCTUnwrap(after.conversationTurns(of: continued).last).status, .running)

        await transport.emit(.object(["jsonrpc": .string("2.0"), "method": .string("session/update"), "params": .object([
            "sessionId": .string("acp-session-1"),
            "update": .object(["sessionUpdate": .string("agent_message_chunk"),
                               "content": .object(["type": .string("text"), "text": .string("Built.")])])])]))
        await transport.completePrompt()
        try await waitUntil {
            after.store.sessions.first?.status == .ready && after.store.sessions.first?.completionState == .completed
        }
        let finished = try XCTUnwrap(after.conversationTurns(of: try XCTUnwrap(after.store.sessions.first)).last)
        XCTAssertEqual(finished.status, .completed)
        XCTAssertEqual(finished.answers.map(\.phase), [.completed])
        await after.shutdown()
    }

    func testATaskCutOffWithAWaitingMessageSendsItAfterTheRestart() async throws {
        let root = try directory()
        let executable = root.appending(path: "codex")
        try Data("#!/bin/sh\nprintf 'codex-cli 0.163.0\\n'\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let defaults = try suite()
        let session = SessionRecord(harness: .codex, workspaceURL: root, runtimeExecutableURL: executable,
            title: "Waiting on its child", status: .running, providerSessionID: "original", environmentScope: .yardlet)
        let repository = InMemorySessionRepository(sessions: [session])
        let transport = FakeCodexTransport(responses: codexResponses(latest: "interrupted"))
        let adapter = codexAdapter(transport: transport, routed: true, executable: executable)
        func model(_ store: SessionStore) -> AppModel {
            AppModel(store: store, runtimeSelections: RuntimeSelectionStore(defaults: defaults),
                registry: HarnessRegistry { _, _ in adapter },
                codexQueueRepository: UserDefaultsCodexQueueRepository(defaults: defaults), preferences: defaults,
                codexPendingRequestRepository: UserDefaultsCodexPendingServerRequestRepository(defaults: defaults),
                codexTimelineItemRepository: UserDefaultsCodexTimelineItemRepository(defaults: defaults),
                codexHistorySelectionRepository: UserDefaultsCodexHistorySelectionRepository(defaults: defaults),
                transcriptRepository: UserDefaultsTranscriptRepository(defaults: defaults),
                restoresIndexOnLaunch: false)
        }
        try await repository.upsert(session)
        let before = model(SessionStore(sessions: [session], repository: repository))
        before.followUps.append(QueuedFollowUp(draft: CodexComposerDraft(inputs: [.text("Merged; rebase now.")])),
                                to: session.id)
        before.recordWorkForRestart(trigger: .quit)
        let entry = try XCTUnwrap(RestartResumeRecord.load(from: defaults)?.entries.first)
        XCTAssertEqual(entry.sessionID, session.id)
        XCTAssertEqual(entry.sendsQueuedMessages, true)
        await before.shutdown()

        let store = SessionStore(repository: repository)
        try await store.restore()
        let after = model(store)
        after.followUps.load(for: [session.id])
        await after.continueWorkInterruptedByRestart()
        var starts: [CodexRPCRequest] = []
        try await waitUntil {
            starts = await transport.requests.filter { $0.method == "turn/start" }
            return !starts.isEmpty
        }
        XCTAssertEqual(starts.count, 1)
        XCTAssertNotEqual(starts.first?.params["turnTrigger"], .string("app_update_resume"),
                          "The waiting message is the next turn, not the app's empty continuation")
        XCTAssertTrue("\(starts.first?.params["input"] ?? .null)".contains("Merged; rebase now."))
        await after.shutdown()
    }

    func testAQueueThatDoesNotSendLeavesTheCutOffTurnToContinue() async throws {
        for isPaused in [true, false] {
            let fixture = try ClaudeFixture()
            let cut = fixture.session(title: "Cut off", status: .running, updatedAt: Date())
            let repository = InMemorySessionRepository(sessions: [cut])
            let queue = UserDefaultsCodexQueueRepository(defaults: fixture.defaults)
            queue.save([QueuedFollowUp(draft: CodexComposerDraft("Later"), state: isPaused ? .pending : .failed)], for: cut.id)
            queue.setPaused(isPaused, for: cut.id)
            RestartResumeRecord(trigger: .quit, recordedAt: Date(), entries: [entry(for: cut)]).save(to: fixture.defaults)
            StateFileWriter.shared.flush()
            let after = try await fixture.relaunch(repository: repository)
            after.followUps.load(for: [cut.id])
            await after.continueWorkInterruptedByRestart()
            let sent = await fixture.transports.all.last?.sentValues.map { $0["message"]?["content"]?.stringValue }
            XCTAssertEqual(sent, [RestartContinuation.claudeText])
            XCTAssertEqual(after.followUps.queue(for: cut.id).map(\.draft.text), ["Later"])
            XCTAssertEqual(after.followUps.isPaused(cut.id), isPaused)
            await after.shutdown()
        }
    }

    func testShellOutputLeftByTheLastRunGoesOutOnceAfterTheRestartUnlessTheSettingIsOff() async throws {
        for isOn in [true, false] {
            let fixture = try ClaudeFixture()
            fixture.defaults.set(isOn, forKey: RestartResumePreference.key)
            let task = fixture.session(title: "Shell", status: .ready, updatedAt: Date())
            let queue = UserDefaultsCodexQueueRepository(defaults: fixture.defaults)
            let text = ClaudeBashMessage.text(command: "make", stdout: "built")
            queue.saveShellDeliveries([ClaudeShellDelivery(entryID: UUID(), text: text, finishedAt: Date())], for: task.id)
            StateFileWriter.shared.flush()
            let after = try await fixture.relaunch(repository: InMemorySessionRepository(sessions: [task]))
            after.loadPersistedFollowUps()
            await after.continueWorkInterruptedByRestart()
            let sent = await fixture.transports.all.last?.sentValues.map { $0["message"]?["content"]?.stringValue }
            XCTAssertEqual(sent, isOn ? [text] : nil)
            XCTAssertEqual(queue.loadShellDeliveries(for: task.id).isEmpty, isOn)
            await after.shutdown()
        }
    }

    func testMessagesClaudeHeldAtTheQuitGoInTheOrderTheyWereSent() async throws {
        for status in [SessionStatus.running, .waitingForApproval, .ready] {
            let fixture = try ClaudeFixture()
            let parent = fixture.session(title: "Parent", status: status, updatedAt: Date())
            let repository = InMemorySessionRepository(sessions: [parent])
            func held(_ text: String) -> QueuedFollowUp {
                QueuedFollowUp(draft: CodexComposerDraft(inputs: [.text(text)]), state: .sent,
                               providerMessageID: UUID().uuidString.lowercased(), steered: true)
            }
            UserDefaultsCodexQueueRepository(defaults: fixture.defaults).save(
                [held("Sort the sidebar first"), held("Waiting for the account switch")], for: parent.id)
            let before = fixture.model(store: SessionStore(sessions: [parent], repository: repository))
            before.followUps.load(for: [parent.id])
            before.recordWorkForRestart(trigger: .update)
            XCTAssertEqual(RestartResumeRecord.load(from: fixture.defaults)?.entries.first?.sendsQueuedMessages,
                           status == .ready ? nil : true, "\(status)")
            await before.shutdown()

            let after = try await fixture.relaunch(repository: repository)
            after.followUps.load(for: [parent.id])
            XCTAssertEqual(after.followUps.queue(for: parent.id).map(\.waitsToBeSteered), [true, true])
            await after.continueWorkInterruptedByRestart()
            let transport = try await fixture.transport(for: parent.providerSessionID ?? "")
            try await waitUntil { await transport.sentValues.count == 2 }
            let child = TaskMessage(senderID: UUID().uuidString, senderName: "Passkey", body: "The profile is created")
            let delivery = await after.deliverTaskMessage(child, to: try XCTUnwrap(after.store.sessions.first))
            XCTAssertEqual(delivery, .steered, "\(status)")
            let sent = await transport.sentValues
            XCTAssertEqual(sent.count, 3)
            XCTAssertEqual(sent.first?["message"]?["content"]?.stringValue, "Sort the sidebar first")
            XCTAssertNil(sent.first?["priority"], "The first starts the turn")
            XCTAssertEqual(sent.dropFirst().first?["message"]?["content"]?.stringValue, "Waiting for the account switch")
            XCTAssertEqual(sent.dropFirst().map { $0["priority"]?.stringValue }, ["next", "next"],
                           "The rest join that turn at its next step, in the order they were sent")
            XCTAssertTrue(sent.last?["message"]?["content"]?.stringValue?.contains("The profile is created") == true)
            XCTAssertFalse(after.continuations.continuesWhenOpened(parent.id), "Nothing waits to be opened: \(status)")
            await after.shutdown()
        }
    }

    func testATurnALostConnectionCutOffContinuesOnceTheNetworkIsBack() async throws {
        let fixture = try ClaudeFixture()
        let cut = fixture.session(title: "Offline", status: .ready, updatedAt: Date())
        let refused = fixture.session(title: "Server error", status: .ready, updatedAt: Date())
        let repository = InMemorySessionRepository(sessions: [cut, refused])
        let model = fixture.model(store: SessionStore(sessions: [cut, refused], repository: repository))
        let clock = ManualSleep()
        model.connectionResumeSleep = { try await clock.sleep(for: $0) }
        func task(_ session: SessionRecord) -> SessionRecord? { model.store.sessions.first { $0.id == session.id } }
        func failure(_ text: String, status: JSONValue? = nil) -> JSONValue {
            var object: [String: JSONValue] = ["type": .string("result"), "subtype": .string("success"),
                "is_error": .bool(true), "terminal_reason": .string("api_error"), "result": .string(text)]
            if let status { object["api_error_status"] = status }
            return .object(object)
        }
        await model.send(HarnessUserInput(text: "Build the release"), to: cut)
        await model.send(HarnessUserInput(text: "Read the logs"), to: refused)
        let cutCLI = try await fixture.transport(for: cut.providerSessionID ?? "")
        let refusedCLI = try await fixture.transport(for: refused.providerSessionID ?? "")
        model.networkPathChanged(isSatisfied: false)
        await cutCLI.emit(failure("API Error: Can't reach the API server — check your internet or DNS (ENOTFOUND)"))
        await refusedCLI.emit(failure("API Error: 500 Internal server error", status: .number(500)))
        try await waitUntil {
            model.connectionResumes[cut.id] != nil && task(cut)?.status == .failed && task(refused)?.status == .failed
        }
        XCTAssertEqual(model.connectionResumes[cut.id]?.isWaiting, true)
        XCTAssertNil(model.connectionResumes[refused.id], "The server's own error is no lost connection")
        let waiting = try XCTUnwrap(task(cut))
        XCTAssertEqual(SidebarTaskIndicatorProjection.status(of: waiting, detail: model.taskAttentionDetails[cut.id]),
                       .reconnecting)
        XCTAssertEqual(TaskAttentionProjection.state(of: waiting, detail: model.taskAttentionDetails[cut.id]), .active,
                       "It needs nothing from the person")

        try await waitUntil { clock.waiting == 1 }
        XCTAssertGreaterThan(clock.requested.first ?? .zero, .seconds(59))
        clock.elapseAll()
        try await waitUntil { model.connectionResumes[cut.id]?.isDue == true }
        let sentOffline = await cutCLI.sentValues.count
        XCTAssertEqual(sentOffline, 1, "Only the request itself")

        model.networkPathChanged(isSatisfied: true)
        try await waitUntil { await cutCLI.sentValues.count == 2 }
        let continuation = await cutCLI.sentValues.last
        XCTAssertEqual(continuation?["message"]?["content"]?.stringValue, "Try again")
        XCTAssertEqual(continuation?["origin"]?["kind"]?.stringValue, "auto-continuation")
        XCTAssertEqual(task(cut)?.status, .running)
        XCTAssertEqual(model.connectionResumes[cut.id]?.isWaiting, false)
        XCTAssertEqual(model.connectionResumes[cut.id]?.continuations, 1)
        let refusedSent = await refusedCLI.sentValues.count
        XCTAssertEqual(refusedSent, 1)
        await cutCLI.emit(.object(["type": .string("result"), "subtype": .string("success"), "is_error": .bool(false),
                                   "result": .string("Done.")]))
        try await waitUntil { model.connectionResumes[cut.id] == nil && task(cut)?.status == .ready }

        fixture.defaults.set(false, forKey: RestartResumePreference.key)
        await model.send(HarnessUserInput(text: "Now the notes"), to: try XCTUnwrap(task(cut)))
        await cutCLI.emit(failure("API Error: Connection dropped (ECONNRESET)"))
        try await waitUntil { task(cut)?.status == .failed }
        XCTAssertNil(model.connectionResumes[cut.id])
        await model.shutdown()
    }

    func testACodexTurnALostConnectionCutOffContinuesWithTheAppsResume() async throws {
        let root = try directory()
        let executable = root.appending(path: "codex")
        try Data("#!/bin/sh\nprintf 'codex-cli 0.163.0\\n'\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let defaults = try suite()
        let session = SessionRecord(harness: .codex, workspaceURL: root, runtimeExecutableURL: executable,
            title: "Offline", status: .ready, providerSessionID: "original", environmentScope: .yardlet)
        let repository = InMemorySessionRepository(sessions: [session])
        let error = JSONValue.object(["message": .string("stream disconnected before completion: error sending request"),
            "codexErrorInfo": .object(["responseStreamDisconnected": .object(["httpStatusCode": .null])])])
        let transport = FakeCodexTransport(responses: codexResponses(latest: "failed", error: error))
        let adapter = codexAdapter(transport: transport, routed: true, executable: executable)
        try await repository.upsert(session)
        let model = AppModel(store: SessionStore(sessions: [session], repository: repository),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults), registry: HarnessRegistry { _, _ in adapter },
            codexQueueRepository: UserDefaultsCodexQueueRepository(defaults: defaults), preferences: defaults,
            codexPendingRequestRepository: UserDefaultsCodexPendingServerRequestRepository(defaults: defaults),
            codexTimelineItemRepository: UserDefaultsCodexTimelineItemRepository(defaults: defaults),
            codexHistorySelectionRepository: UserDefaultsCodexHistorySelectionRepository(defaults: defaults),
            transcriptRepository: UserDefaultsTranscriptRepository(defaults: defaults), restoresIndexOnLaunch: false)
        let clock = ManualSleep()
        model.connectionResumeSleep = { try await clock.sleep(for: $0) }
        await model.resume(session)
        model.networkPathChanged(isSatisfied: false)
        await transport.emit(method: "turn/started", params: .object(["threadId": .string("original"),
            "turn": .object(["id": .string("cut"), "status": .string("inProgress"), "items": .array([])])]))
        await transport.emit(method: "turn/completed", params: .object(["threadId": .string("original"),
            "turn": .object(["id": .string("cut"), "status": .string("failed"), "items": .array([]), "error": error])]))
        try await waitUntil { model.connectionResumes[session.id]?.isWaiting == true }
        try await waitUntil { clock.waiting == 1 }
        clock.elapseAll()
        try await waitUntil { model.connectionResumes[session.id]?.isDue == true }
        let offline = await transport.requests.filter { $0.method == "turn/start" }
        XCTAssertTrue(offline.isEmpty)
        model.networkPathChanged(isSatisfied: true)
        var starts: [CodexRPCRequest] = []
        try await waitUntil {
            starts = await transport.requests.filter { $0.method == "turn/start" }
            return !starts.isEmpty
        }
        XCTAssertEqual(starts.count, 1)
        XCTAssertEqual(starts.first?.params["turnTrigger"], .string("resume_interrupted_task"))
        XCTAssertEqual(starts.first?.params["input"], .array([]), "No words of Yardlet's own reach the model")
        await model.shutdown()
    }

    func testTheNoticeAndTheSettingRender() throws {
        let directory = try WindowlessRender.directory("auto-resume-qa")
        let notices = TaskProviderNotices(resumedAfterRestart: true)
        XCTAssertTrue(ProviderNoticeLines.showsAnything(notices))
        XCTAssertFalse(ProviderNoticeLines.showsAnything(TaskProviderNotices()))
        let reconnecting = TaskProviderNotices(reconnecting: true)
        XCTAssertTrue(ProviderNoticeLines.showsAnything(reconnecting))
        for (name, shown) in [("notice", notices), ("reconnecting", reconnecting)] {
            let captures = try WindowlessRender.hostedInBothAppearances(name, in: directory, size: NSSize(width: 820, height: 70)) { appearance in
                VStack(spacing: 8) {
                    ProviderNoticeLines(notices: shown)
                    RoundedRectangle(cornerRadius: ParityTheme.composerCornerRadius)
                        .fill(ParityTheme.input)
                        .frame(minHeight: 36, maxHeight: 36)
                        .conversationColumn()
                }
                .padding(.vertical, 8)
                .frame(width: 820, height: 70)
                .background(ParityTheme.canvas)
                .environment(\.colorScheme, appearance.colorScheme)
            }
            for capture in captures { XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 4)) }
        }

        let cutAt = Date(timeIntervalSince1970: 1_792_000_000)
        let continued = [
            TranscriptEntry(createdAt: cutAt, content: .user(text: "Build the release", images: nil)),
            TranscriptEntry(createdAt: cutAt.addingTimeInterval(30), content: .assistant(
                text: "Building the bundle now.", isStreaming: false)),
            TranscriptEntry(createdAt: cutAt.addingTimeInterval(240), content: .error(
                message: "API Error: Can't reach the API server — check your internet or DNS (ENOTFOUND)", recoverable: true)),
            TranscriptEntry(createdAt: cutAt.addingTimeInterval(900), content: .user(text: "", images: nil), origin: .provider),
            TranscriptEntry(createdAt: cutAt.addingTimeInterval(960), content: .assistant(
                text: "The build finished; the bundle is in dist/.", isStreaming: false)),
        ]
        for appearance in WindowlessRender.Appearance.allCases {
            let drawing = try ConversationDrawing.draw(
                ConversationTimeline(source: .transcript(entries: continued, harness: .claudeCode, status: .ready,
                                                         latestTurnIsComplete: true)),
                size: NSSize(width: 760, height: 560), appearance: appearance)
            try WindowlessRender.writePNG(drawing.capture.bitmap,
                                          to: directory.appending(path: "connection-continued-\(appearance.suffix).png"))
            let texts = drawing.elements.map(\.description).joined(separator: "\n")
            let error = try XCTUnwrap(texts.range(of: "Can't reach the API server"), texts)
            let answer = try XCTUnwrap(texts.range(of: "The build finished"), texts)
            XCTAssertLessThan(error.lowerBound, answer.lowerBound, "The error stays above the continuation:\n\(texts)")
        }

        let size = NSSize(width: 820, height: 620)
        try WindowlessRender.hostedInBothAppearances("settings-general", in: directory, size: size) { appearance in
            SettingsCenterView(notificationCenter: MenuBarQuietNotificationCenter())
                .environment(\.colorScheme, appearance.colorScheme)
        }
        let host = WindowlessRender.Host(SettingsCenterView(notificationCenter: MenuBarQuietNotificationCenter()), size: size)
        defer { host.close() }
        host.settle()
        let switches = host.accessibilityElements().filter { $0.role == NSAccessibility.Role.checkBox.rawValue }
        XCTAssertTrue(switches.contains { $0.label == L10n.string("Continue running work after a restart") },
            switches.description)
        let browser = WindowlessRender.Host(SettingsCenterView(initialSection: SettingsSection.browser.rawValue,
                                                               notificationCenter: MenuBarQuietNotificationCenter()), size: size)
        defer { browser.close() }
        browser.settle()
        XCTAssertTrue(browser.accessibilityElements().contains { $0.role == NSAccessibility.Role.checkBox.rawValue
            && $0.label == L10n.string("Memory saver") }, browser.accessibilityElements().description)
        let radios = browser.accessibilityElements().filter { $0.role == NSAccessibility.Role.radioButton.rawValue }
        for level in BrowserMemorySaver.Level.allCases {
            XCTAssertTrue(radios.contains { $0.label.hasPrefix(level.title) && $0.label.contains(level.detail) }, radios.description)
        }
        for appearance in WindowlessRender.Appearance.allCases {
            let shown = WindowlessRender.Host(
                SettingsCenterView(initialSection: SettingsSection.browser.rawValue,
                                   notificationCenter: MenuBarQuietNotificationCenter())
                    .environment(\.colorScheme, appearance.colorScheme),
                size: size, appearance: appearance)
            defer { shown.close() }
            shown.settle()
            func scrollViews(in view: NSView) -> [NSScrollView] {
                ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
            }
            let scroll = try XCTUnwrap(scrollViews(in: shown.hosting).max {
                ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
            })
            scroll.contentView.scroll(to: NSPoint(
                x: 0, y: (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height))
            scroll.reflectScrolledClipView(scroll.contentView)
            shown.settle()
            try WindowlessRender.writePNG(shown.capture().bitmap,
                                          to: directory.appending(path: "settings-memory-saver-\(appearance.suffix).png"))
        }

        let start = Date(timeIntervalSince1970: 1_792_000_000)
        let entries = [
            TranscriptEntry(createdAt: start, content: .user(text: "Compare the settings screen with the two apps", images: nil)),
            TranscriptEntry(createdAt: start.addingTimeInterval(240), content: .assistant(
                text: "I've finished the review and the mock. There are six problems; I'll fix them one at a time.", isStreaming: false)),
            TranscriptEntry(createdAt: start.addingTimeInterval(244), content: .activity(HarnessActivity(
                id: "toolu_ask", kind: ClaudeAnswerableTool.askUserQuestion, title: "AskUserQuestion",
                outcome: .failed, output: "The user doesn't want to proceed with this tool use."), state: .failed)),
        ]
        let question = PermissionRequest(id: "perm-ask", title: "Claude has questions", detail: nil, command: nil,
            structured: .questions([PermissionQuestion(question: "What should I fix first?", header: "First fix", options: [
                .init(label: "1. Menu usage line (Recommended)", description: "Full address as the title, harness and amount left below"),
                .init(label: "2 and 3. One account, two folders", description: "Folder names on the connection line and usage group")],
                allowsCustomAnswer: true)]), toolCallID: "toolu_ask")
        let card = TranscriptConversationProjection.conversationRequest(
            question, state: .pending, entry: TranscriptEntry(content: .permission(question, state: .pending)))
        for appearance in WindowlessRender.Appearance.allCases {
            let drawing = try ConversationDrawing.draw(
                ConversationTimeline(source: .transcript(entries: entries, harness: .claudeCode, status: .ready,
                                                         latestTurnIsComplete: true),
                                     actions: ConversationActions(answer: { _, _ in }, heldRequests: [card])),
                size: NSSize(width: 760, height: 640), appearance: appearance)
            try WindowlessRender.writePNG(drawing.capture.bitmap,
                                          to: directory.appending(path: "question-again-\(appearance.suffix).png"))
            let texts = drawing.elements.map(\.description).joined(separator: "\n")
            XCTAssertTrue(texts.contains("What should I fix first?"), texts)
            XCTAssertTrue(texts.contains("1. Menu usage line (Recommended)"), texts)
            XCTAssertFalse(texts.contains("doesn't want to proceed"), "The cut-off call reads as its question:\n\(texts)")
        }
        var answered: [(String, PermissionStructuredAnswer)] = []
        let window = WindowlessRender.Host(
            ConversationTimeline(source: .transcript(entries: entries, harness: .claudeCode, status: .ready,
                                                     latestTurnIsComplete: true),
                                 actions: ConversationActions(answer: { answered.append(($0, $1)) }, heldRequests: [card]))
                .frame(width: 760, height: 640, alignment: .top), size: NSSize(width: 760, height: 640))
        defer { window.close() }
        window.settle()
        XCTAssertTrue(window.hosting.pressAccessibilityElement(labelled: L10n.string("Submit answers")),
                      window.accessibilityElements().map(\.description).joined(separator: "\n"))
        window.settle()
        XCTAssertEqual(answered.map(\.0), [card.id])
        XCTAssertEqual(answered.first?.1, .questions([PermissionQuestionAnswer(
            question: "What should I fix first?", selectedLabels: ["1. Menu usage line (Recommended)"])]))

        let reducer = CodexTaskReducer()
        var codex = CodexTaskState.empty
        reducer.applySnapshot(.object(["id": .string("thread"), "status": .object(["type": .string("idle")]),
            "historyMode": .string("paginated"), "turns": .array([.object([
                "id": .string("asking"), "status": .string("interrupted"), "itemsView": .string("full"),
                "items": .array([
                    .object(["id": .string("request"), "type": .string("userMessage"),
                             "content": .array([.object(["type": .string("text"), "text": .string("Clean up the release branches")])])]),
                    .object(["id": .string("said"), "type": .string("agentMessage"),
                             "text": .string("There are two branches to clean up. Choose which one to merge into.")])])])])]), to: &codex)
        reducer.applyServerRequest(id: .string("input-1"), method: "item/tool/requestUserInput", params: .object([
            "threadId": .string("thread"), "turnId": .string("asking"), "itemId": .string("item-ask"),
            "questions": .array([.object(["id": .string("q1"), "header": .string("Branch"), "isOther": .bool(true),
                "question": .string("Which branch should I merge into?"),
                "options": .array([.object(["label": .string("main"), "description": .string("Ship right away")]),
                                   .object(["label": .string("release"), "description": .string("In the next release")])])])])]),
            sequence: 1, to: &codex)
        let codexCard = CodexRequestResponseProjection.request(try XCTUnwrap(codex.serverRequestsByID["s:input-1"]))
        reducer.endRuntime(in: &codex)
        let expired = L10n.string("Approval expired because the provider runtime stopped.")
        for appearance in WindowlessRender.Appearance.allCases {
            let drawing = try ConversationDrawing.draw(
                ConversationTimeline(source: .codex(codex, workspaceURL: URL(filePath: "/tmp"), historySelection: nil),
                                     actions: ConversationActions(heldRequests: [codexCard])),
                size: NSSize(width: 760, height: 640), appearance: appearance)
            try WindowlessRender.writePNG(drawing.capture.bitmap,
                                          to: directory.appending(path: "question-again-codex-\(appearance.suffix).png"))
            let texts = drawing.elements.map(\.description).joined(separator: "\n")
            XCTAssertTrue(texts.contains("Which branch should I merge into?"), texts)
            XCTAssertFalse(texts.contains(expired), "The expired card gives way to the question:\n\(texts)")
        }
        var codexAnswers: [(String, CodexServerRequestResponse)] = []
        let codexWindow = WindowlessRender.Host(
            ConversationTimeline(source: .codex(codex, workspaceURL: URL(filePath: "/tmp"), historySelection: nil),
                                 actions: ConversationActions(respondToCodexRequest: { codexAnswers.append(($0, $1)) },
                                                              heldRequests: [codexCard]))
                .frame(width: 760, height: 640, alignment: .top), size: NSSize(width: 760, height: 640))
        defer { codexWindow.close() }
        codexWindow.settle()
        XCTAssertTrue(codexWindow.hosting.pressAccessibilityElement(labelled: L10n.string("Send answer")),
                      codexWindow.accessibilityElements().map(\.description).joined(separator: "\n"))
        codexWindow.settle()
        XCTAssertEqual(codexAnswers.map(\.0), ["s:input-1"])
        XCTAssertEqual(codexAnswers.first?.1, .toolUserInput(answers: ["q1": ["main"]]))
    }

    private func task(_ harness: HarnessKind, status: SessionStatus, providerSessionID: String? = "provider",
                      updatedAt: Date = Date()) -> SessionRecord {
        SessionRecord(harness: harness, workspaceURL: URL(filePath: "/tmp/restart-resume"),
            runtimeExecutableURL: URL(filePath: "/tmp/agent"), title: "Task", status: status, updatedAt: updatedAt,
            providerSessionID: providerSessionID.map { "\($0)-\(UUID().uuidString)" },
            completionState: status == .ready ? .interrupted : .none)
    }

    private func entry(for session: SessionRecord, waiting: Bool = false) -> RestartResumeRecord.Entry {
        RestartResumeRecord.Entry(sessionID: session.id, harness: session.harness,
            providerSessionID: session.providerSessionID ?? "", connection: session.connection, wasWaitingForApproval: waiting)
    }

    private func savedRecords(_ records: [[String: Any]], conversation: String) throws -> [String] {
        var parent: String?
        return try records.map { record in
            var record = record
            let uuid = UUID().uuidString.lowercased()
            record["uuid"] = uuid
            record["parentUuid"] = parent ?? NSNull()
            record["sessionId"] = conversation
            parent = uuid
            return String(decoding: try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]), as: UTF8.self)
        }
    }

    private func sessionJob(at date: Date) -> [[String: Any]] {
        let request: [String: Any] = ["role": "user", "content": "Check the inbox every 15 minutes."]
        let answer: [String: Any] = ["role": "assistant", "content": [["type": "text", "text": "Scheduled every 15 minutes."]]]
        return [["type": "user", "timestamp": Self.timestamp(date), "message": request],
                jobCall("create", input: ["cron": "7,22,37,52 * * * *", "prompt": "Check the inbox", "recurring": true], at: date),
                jobResult("create", ["id": "inbox", "humanSchedule": "7,22,37,52 * * * *", "recurring": true, "durable": false],
                          at: date),
                ["type": "assistant", "timestamp": Self.timestamp(date), "message": answer]]
    }

    private func jobCall(_ id: String, name: String = "CronCreate", input: [String: Any], at date: Date) -> [String: Any] {
        let call: [String: Any] = ["type": "tool_use", "id": id, "name": name, "input": input]
        let message: [String: Any] = ["role": "assistant", "content": [call]]
        return ["type": "assistant", "timestamp": Self.timestamp(date), "message": message]
    }

    private func jobResult(_ call: String, _ result: [String: Any], error: Bool = false, at date: Date) -> [String: Any] {
        let block: [String: Any] = ["type": "tool_result", "tool_use_id": call, "content": "Scheduled.", "is_error": error]
        let message: [String: Any] = ["role": "user", "content": [block]]
        return ["type": "user", "timestamp": Self.timestamp(date), "toolUseResult": result, "message": message]
    }

    private static func timestamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    private final class MainThreadRecordProbe: UserDefaults, @unchecked Sendable {
        private let lock = NSLock()
        private var touched: [String] = []
        var touchedOnMain: [String] { lock.withLock { touched } }

        private func note(_ key: String, _ watched: String) {
            guard key == watched, Thread.isMainThread else { return }
            lock.withLock { touched.append(key) }
        }

        override func set(_ value: Any?, forKey key: String) {
            note(key, RestartResumeRecord.preferenceKey)
            super.set(value, forKey: key)
        }

        override func removeObject(forKey key: String) {
            note(key, RestartResumeRecord.preferenceKey)
            super.removeObject(forKey: key)
        }

        override func object(forKey key: String) -> Any? {
            note(key, RestartResumePreference.key)
            return super.object(forKey: key)
        }
    }

    private func suite() throws -> UserDefaults {
        let name = testDefaultsSuite("NativeHarnessClientTests.RestartResume")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        return defaults
    }

    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "restart-resume-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func codexAdapter(transport: FakeCodexTransport, routed: Bool,
                              executable: URL = URL(filePath: "/tmp/codex")) -> any HarnessAdapter {
        let direct = CodexAdapter(executableURL: executable, transport: transport)
        return routed ? YHPCodexCompatibilityAdapter(adapter: direct, manifest: HarnessProtocolCompatibilityManifest.codex()) : direct
    }

    private func codexResponses(latest: String, runtime: String = "idle", error: JSONValue? = nil) -> [String: [JSONValue]] {
        var fields: [String: JSONValue] = ["id": .string("cut"), "status": .string(latest), "itemsView": .string("full"), "items": .array([
            .object(["id": .string("cut-user"), "type": .string("userMessage"), "content": .array([
                .object(["type": .string("text"), "text": .string("Build the release")])])])])]
        if let error { fields["error"] = error }
        let turn = JSONValue.object(fields)
        let thread = JSONValue.object(["thread": .object(["id": .string("original"),
            "status": .object(["type": .string(runtime)]), "historyMode": .string("paginated"), "turns": .array([turn])])])
        let page = JSONValue.object(["data": .array([turn]), "nextCursor": .null])
        return ["initialize": [.object(["platformOs": .string("macos")])],
                "thread/start": [thread], "thread/resume": [thread, thread],
                "thread/items/list": Array(repeating: .object(["data": .array([]), "nextCursor": .null]), count: 4),
                "thread/read": Array(repeating: thread, count: 4), "thread/turns/list": Array(repeating: page, count: 4),
                "turn/start": [.object(["turn": .object(["id": .string("continued")])])],
                "turn/interrupt": [.object([:])]]
    }

    private func textDelta(_ text: String) -> JSONValue {
        .object(["type": .string("stream_event"), "event": .object([
            "type": .string("content_block_delta"),
            "delta": .object(["type": .string("text_delta"), "text": .string(text)])])])
    }

    private final class ACPTransportLog: @unchecked Sendable {
        private let lock = NSLock()
        private var transports: [FakeACPTransport] = []
        func make() -> FakeACPTransport {
            let transport = FakeACPTransport(canLoadSession: true, exposesAntigravity: true)
            lock.withLock { transports.append(transport) }
            return transport
        }
        var all: [FakeACPTransport] { lock.withLock { transports } }
    }

    private final class ManualSleep: @unchecked Sendable {
        private let lock = NSLock()
        private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []
        private var durations: [Duration] = []

        var waiting: Int { lock.withLock { waiters.count } }
        var requested: [Duration] { lock.withLock { durations } }

        func sleep(for duration: Duration) async throws {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    let cancelled = lock.withLock {
                        durations.append(duration)
                        guard !Task.isCancelled else { return true }
                        waiters.append((id, continuation))
                        return false
                    }
                    if cancelled { continuation.resume(throwing: CancellationError()) }
                }
            } onCancel: {
                let waiter = lock.withLock { () -> CheckedContinuation<Void, Error>? in
                    guard let index = waiters.firstIndex(where: { $0.id == id }) else { return nil }
                    return waiters.remove(at: index).continuation
                }
                waiter?.resume(throwing: CancellationError())
            }
        }

        func elapseOldest() {
            let waiter = lock.withLock { waiters.isEmpty ? nil : waiters.removeFirst() }
            waiter?.continuation.resume()
        }

        func elapseAll() {
            let all = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
                defer { waiters.removeAll() }
                return waiters.map(\.continuation)
            }
            all.forEach { $0.resume() }
        }
    }


    private final class ClaudeFixture {
        let defaults: UserDefaults
        let root: URL
        let cli: URL
        let connection: ProviderConnection
        let transports = TransportLog()

        final class TransportLog: @unchecked Sendable {
            private let lock = NSLock()
            private var transports: [FakeClaudeTransport] = []
            private var holding = false
            func make() -> FakeClaudeTransport {
                lock.withLock {
                    let transport = FakeClaudeTransport(holdsInitialize: holding)
                    transports.append(transport)
                    return transport
                }
            }
            var all: [FakeClaudeTransport] { lock.withLock { transports } }
            var holdsInitialize: Bool {
                get { lock.withLock { holding } }
                set { lock.withLock { holding = newValue } }
            }
        }

        init() throws {
            defaults = UserDefaults(suiteName: testDefaultsSuite("NativeHarnessClientTests.RestartResume"))!
            root = FileManager.default.temporaryDirectory.appending(path: "restart-resume-\(UUID().uuidString)")
            let home = root.appending(path: "home")
            try FileManager.default.createDirectory(at: home.appending(path: "projects"), withIntermediateDirectories: true)
            try Data().write(to: home.appending(path: ".signed-in"))
            cli = root.appending(path: "claude-fixture")
            try Data("""
            #!/bin/sh
            if [ "$1" = "--version" ]; then echo '2.1.299 (Claude Code)'; exit 0; fi
            echo '{"loggedIn":true}'

            """.utf8).write(to: cli)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
            connection = ProviderConnection(id: "restart-home", name: "restart-home", harness: .claudeCode,
                providerID: nil, homePath: home.path, credentialSelector: nil)
        }

        deinit {
            try? FileManager.default.removeItem(at: root)
        }

        func session(title: String, status: SessionStatus, updatedAt: Date) -> SessionRecord {
            SessionRecord(harness: .claudeCode, workspaceURL: root, runtimeExecutableURL: cli, title: title,
                titleOrigin: .manual, status: status, updatedAt: updatedAt,
                providerSessionID: UUID().uuidString.lowercased(), connection: connection)
        }

        func save(_ records: [String], for session: SessionRecord) throws {
            let folder = root.appending(path: "home/projects/project")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data((records.joined(separator: "\n") + "\n").utf8)
                .write(to: folder.appending(path: "\(session.providerSessionID!).jsonl"))
        }

        @MainActor
        func model(store: SessionStore) -> AppModel {
            let transports = transports
            let model = AppModel(store: store,
                runtimeSelections: RuntimeSelectionStore(defaults: defaults),
                registry: HarnessRegistry { _, url in
                    YHPProviderCompatibilityAdapter(
                        adapter: ClaudeAdapter(executableURL: url, transportFactory: { _ in transports.make() }),
                        manifest: HarnessProtocolCompatibilityManifest.claude()
                    )
                },
                codexQueueRepository: UserDefaultsCodexQueueRepository(defaults: defaults),
                preferences: defaults,
                codexPendingRequestRepository: UserDefaultsCodexPendingServerRequestRepository(defaults: defaults),
                codexTimelineItemRepository: UserDefaultsCodexTimelineItemRepository(defaults: defaults),
                codexHistorySelectionRepository: UserDefaultsCodexHistorySelectionRepository(defaults: defaults),
                transcriptRepository: UserDefaultsTranscriptRepository(defaults: defaults),
                restoresIndexOnLaunch: false)
            try? model.connections.save(connection)
            return model
        }

        @MainActor
        func continuedConversations() async -> [String] {
            var conversations: [String] = []
            for transport in transports.all {
                let asked = await transport.sentValues.contains {
                    $0["message"]?["content"]?.stringValue == RestartContinuation.claudeText
                }
                if asked, let conversation = await transport.configuration?.providerSessionID {
                    conversations.append(conversation)
                }
            }
            return conversations
        }

        @MainActor
        func transport(for conversation: String) async throws -> FakeClaudeTransport {
            var found: FakeClaudeTransport?
            for transport in transports.all {
                if await transport.configuration?.providerSessionID == conversation { found = transport }
            }
            return try XCTUnwrap(found, "No process for \(conversation)")
        }

        @MainActor
        func relaunch(repository: InMemorySessionRepository, selecting selection: UUID? = nil) async throws -> AppModel {
            let store = SessionStore(repository: repository)
            try await store.restore()
            if let selection { store.selectedSessionID = selection }
            return model(store: store)
        }
    }
}
