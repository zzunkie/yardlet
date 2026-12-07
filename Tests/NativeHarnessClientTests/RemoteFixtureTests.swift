import AppKit
import Foundation
import XCTest
@testable import YardletRemote
@testable import YardletRemoteFixtureSupport

final class RemoteFixtureTests: XCTestCase {
    func testWaitingTasksRunAndStoppingExpiresTheirRequest() async throws {
        let fixture = RemoteFixtureBridge(speed: 50)
        let snapshot = await fixture.snapshot()
        for id in [RemoteFixtureBridge.ID.approval, RemoteFixtureBridge.ID.question] {
            let task = try XCTUnwrap(snapshot.tasks.first { $0.id == id })
            XCTAssertEqual(task.attention, .waiting)
            XCTAssertTrue(task.running, "A turn waiting on a request is running, as on the Mac")
        }
        XCTAssertEqual(snapshot.requestSummaries[RemoteFixtureBridge.ID.approval], "Bash: Run the migration tests")
        XCTAssertEqual(snapshot.requestSummaries[RemoteFixtureBridge.ID.question], "Which name should the release use?")

        let stop = await fixture.perform(.stopTurn(taskID: RemoteFixtureBridge.ID.question))
        XCTAssertNil(stop)
        let stopped = await fixture.snapshot().tasks.first { $0.id == RemoteFixtureBridge.ID.question }
        XCTAssertEqual(stopped?.running, false)
        XCTAssertEqual(stopped?.attention, .unread)
        let items = await fixture.conversation(of: RemoteFixtureBridge.ID.question)?.turns.last?.items ?? []
        XCTAssertEqual(items.first { $0.kind == .approval }?.status, "expired")
        XCTAssertEqual(items.first { $0.kind == .turn }?.status, "interrupted")
        let again = await fixture.perform(.stopTurn(taskID: RemoteFixtureBridge.ID.question))
        XCTAssertEqual(again?.code, .notRunning)
    }

    func testAMessageToARunningTaskWaitsQueuedUntilTheTurnEnds() async throws {
        let fixture = RemoteFixtureBridge(speed: 1)
        let approval = RemoteFixtureBridge.ID.approval
        let sent = await fixture.perform(.sendMessage(taskID: approval, text: "Also update the changelog", followUp: .queue))
        XCTAssertNil(sent)
        let afterSending = await fixture.conversation(of: approval)
        let queued = try XCTUnwrap(afterSending?.turns.last?.items.last { $0.queued == true })
        XCTAssertEqual(queued.kind, .user)
        XCTAssertEqual(queued.text, "Also update the changelog")
        XCTAssertEqual(afterSending?.turns.last?.items.last { $0.kind == .approval }?.status, "denied")
        let answered = await fixture.snapshot().tasks.first { $0.id == approval }
        XCTAssertNotEqual(answered?.attention, .waiting)
        XCTAssertEqual(answered?.running, true)

        let deadline = Date().addingTimeInterval(testWaitLimitSeconds)
        var taken: RemoteItem?
        while taken == nil, Date() < deadline {
            let items = await fixture.conversation(of: approval)?.turns.flatMap(\.items) ?? []
            if !items.contains(where: { $0.queued == true }) {
                taken = items.last { $0.kind == .user && $0.text == "Also update the changelog" }
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let message = try XCTUnwrap(taken, "The queued message was not taken when the turn ended")
        XCTAssertNil(message.queued)
        XCTAssertNotEqual(message.id, queued.id)
    }

    func testTheFixtureAnswersWhatPhonesGainedOn20261027() async throws {
        let fixture = RemoteFixtureBridge(speed: 50)
        let snapshot = await fixture.snapshot()
        XCTAssertEqual(snapshot.followUp, .steer)
        let handoffTask = try XCTUnwrap(snapshot.tasks.first { $0.id == RemoteFixtureBridge.ID.handoff })
        XCTAssertEqual(handoffTask.attention, .waiting)
        XCTAssertEqual(handoffTask.pendingKind, "browserHandoff")
        XCTAssertEqual(snapshot.tasks.first { $0.id == RemoteFixtureBridge.ID.limit }?.indicator, .usageLimit)

        let limit = RemoteFixtureBridge.ID.limit
        let accounts = try await fixture.limitAccounts(taskID: limit).get()
        XCTAssertEqual(accounts.first { $0.current == true }?.id, "fixture-home")
        let refused = await fixture.perform(.continueWithAccount(taskID: limit, accountID: "fixture-old"))
        XCTAssertEqual(refused?.code, .notAllowed, "A signed-out account is not offered")
        let armed = await fixture.perform(.setAutoContinue(taskID: limit, enabled: true))
        XCTAssertNil(armed)
        let armedCard = await fixture.conversation(of: limit)?.turns.last?.items.first { $0.kind == .error }
        XCTAssertEqual(armedCard?.autoContinue, true)
        let moved = await fixture.perform(.continueWithAccount(taskID: limit, accountID: "fixture-work"))
        XCTAssertNil(moved)
        let card = await fixture.conversation(of: limit)?.turns.flatMap(\.items).first { $0.errorKind == "usageLimit" }
        XCTAssertNil(card?.options)
        let continued = await fixture.snapshot().tasks.first { $0.id == limit }
        XCTAssertEqual(continued?.running, true)

        let declined = await fixture.perform(.answerHandoff(taskID: RemoteFixtureBridge.ID.handoff,
                                                            requestID: "handoff_fixture_1", answer: .decline))
        XCTAssertNil(declined)
        let answered = await fixture.snapshot().tasks.first { $0.id == RemoteFixtureBridge.ID.handoff }
        XCTAssertNotEqual(answered?.attention, .waiting)

        let approval = RemoteFixtureBridge.ID.approval
        let slow = RemoteFixtureBridge(speed: 1)
        let request = await slow.conversation(of: approval)?.turns.last?.items.last { $0.kind == .approval }
        XCTAssertEqual(request?.options, ["allowOnce", "allowForSession", "deny"])
        XCTAssertNotNil(request?.macNote)
        _ = await slow.perform(.sendMessage(taskID: approval, text: "Also bump the version", followUp: .queue))
        let afterSending = await slow.conversation(of: approval)
        let queued = try XCTUnwrap(afterSending?.turns.last?.items.last { $0.queued == true })
        XCTAssertEqual(queued.options, ["sendNow", "stopAndSend", "remove"])
        let removed = await slow.perform(.actOnQueued(taskID: approval, itemID: queued.id, action: .remove))
        XCTAssertNil(removed)
        let afterRemoving = await slow.conversation(of: approval)
        XCTAssertEqual(afterRemoving?.turns.flatMap(\.items).contains { $0.queued == true }, false)

        let question = RemoteFixtureBridge.ID.question
        _ = await fixture.perform(.sendMessage(taskID: question, text: "Which names did we use before?", followUp: .steer))
        let asked = await fixture.conversation(of: question)?.turns.last?.items ?? []
        XCTAssertEqual(asked.last { $0.kind == .approval }?.status, "denied")
        XCTAssertEqual(asked.last { $0.kind == .user }?.text, "Which names did we use before?")
        XCTAssertFalse(asked.contains { $0.queued == true })

        let options = try await fixture.newTaskOptions(projectID: RemoteFixtureBridge.ID.yardlet, harness: "codex").get()
        XCTAssertEqual(options.harness.harness, "codex")
        XCTAssertEqual(options.worktree, false)
        let model = try XCTUnwrap(options.settings.first { $0.id == "model" }?.choices.last?.value)
        let wrong = await fixture.createTask(RemoteTaskStart(projectID: RemoteFixtureBridge.ID.yardlet, text: "Hi",
                                                             harness: "codex", settings: ["model": "nope"]))
        XCTAssertEqual(try? wrong.get(), nil)
        let created = try await fixture.createTask(RemoteTaskStart(projectID: RemoteFixtureBridge.ID.yardlet, text: "Add a toggle",
                                                                   harness: "codex", settings: ["model": model])).get()
        let started = await fixture.snapshot().tasks.first { $0.id == created }
        XCTAssertEqual(started?.harness, "codex")

        XCTAssertEqual(request?.choices?.first { $0.standing == true }?.id, "1")
        let form = RemoteFixtureBridge.ID.form
        let formItem = await fixture.conversation(of: form)?.turns.last?.items.last { $0.kind == .approval }
        XCTAssertEqual(formItem?.formFields?.map(\.id), ["repo", "private", "team"])
        let missing = await fixture.perform(.chooseAnswer(taskID: form, requestID: "form_fixture_1", choice: "1"))
        XCTAssertEqual(missing?.message, "Repository: Required")
        let submitted = await fixture.perform(.chooseAnswer(taskID: form, requestID: "form_fixture_1", choice: "1",
                                                            values: ["repo": .text("acme/billing")]))
        XCTAssertNil(submitted)
        let secretItem = await fixture.conversation(of: RemoteFixtureBridge.ID.secret)?.turns.last?.items.last { $0.kind == .approval }
        XCTAssertEqual(secretItem?.options, [RemoteProtocol.answerSecretOption], "Only a phone that masks it answers")
        XCTAssertEqual(secretItem?.questionSteps?.first?.secret, true)
        let filed = await fixture.perform(.sendMessage(taskID: RemoteFixtureBridge.ID.idle, text: "Read this",
                                                       files: [RemoteFile(url: URL(filePath: "/tmp/x/report.pdf"), name: "report.pdf")]))
        XCTAssertNil(filed)
    }

    func testTheFixtureAnswersInFullDetail() async throws {
        let fixture = RemoteFixtureBridge(speed: 50)
        let snapshot = await fixture.snapshot()
        XCTAssertTrue(snapshot.fullConversation)
        XCTAssertTrue(snapshot.subtasks)
        func items(_ taskID: String, _ detail: RemoteConversationDetail) async -> [RemoteItem] {
            await fixture.conversation(of: taskID, detail: detail)?.turns.flatMap(\.items) ?? []
        }
        let sent = await items(RemoteFixtureBridge.ID.child, .full).first { $0.imageCount == 2 }
        XCTAssertEqual(sent?.images?.count, 1)
        let limit = await items(RemoteFixtureBridge.ID.limit, .full).first { $0.errorKind == "usageLimit" }
        XCTAssertEqual(limit?.limit?.windows?.count, 2)
        let basic = await items(RemoteFixtureBridge.ID.child, .basic) + items(RemoteFixtureBridge.ID.limit, .basic)
        XCTAssertFalse(basic.contains { $0.images != nil || $0.body != nil || $0.limit != nil })
        let codex = await items(RemoteFixtureBridge.ID.idle, .basic).first { $0.activity == "subagent" }
        XCTAssertEqual(codex?.subagent, RemoteSubagent(taskIds: [RemoteFixtureBridge.ID.child]))

        let approval = RemoteFixtureBridge.ID.approval
        let running = await items(approval, .full)
        let reviewer = try XCTUnwrap(running.first { $0.subagent?.canStop == true })
        let activityID = try XCTUnwrap(reviewer.subagent?.activityId)
        let read = try await fixture.subtask(taskID: approval, activityID: activityID, stop: false).get()
        XCTAssertFalse(read.items.isEmpty)
        _ = try await fixture.subtask(taskID: approval, activityID: activityID, stop: true).get()
        let stopped = await items(approval, .full)
        XCTAssertEqual(stopped.first { $0.id == reviewer.id }?.status, "stopped")
        guard case let .failure(again) = await fixture.subtask(taskID: approval, activityID: activityID, stop: true) else {
            return XCTFail("A stopped subagent stopped again")
        }
        XCTAssertEqual(again.code, .notRunning)
    }

    func testScheduledTasksRoundTripThroughTheServer() async throws {
        typealias ID = RemoteFixtureBridge.ID
        let clock = RemoteTestClock()
        let harness = try await ServerHarness(clock: clock, serving: RemoteFixtureBridge())
        let phone = try await harness.authenticatedPhone()
        let other = try await harness.authenticatedPhone()
        var sent = 0
        func ask(_ type: String, _ fields: String = "") async throws -> RemoteResponse {
            sent += 1
            clock.advance(by: 3)
            await harness.send(#"{"id":"r\#(sent)","type":"\#(type)"\#(fields)}"#, on: phone)
            return try await phone.response("r\(sent)")
        }

        let snapshot = try await ask("snapshot")
        XCTAssertEqual(snapshot.scheduledTasks, true)
        let listing = try await ask("scheduledTasks")
        let listed = try XCTUnwrap(listing.schedules)
        XCTAssertEqual(listed.map(\.id), [ID.morningSchedule, ID.footerSchedule, ID.screenshotsSchedule, ID.reminderSchedule])
        let morning = listed[0]
        XCTAssertTrue(morning.when.hasPrefix("Every day at 9:00"), morning.when)
        XCTAssertTrue(morning.enabled)
        XCTAssertFalse(morning.running)
        XCTAssertEqual(morning.status?.hasPrefix("Next run "), true)
        XCTAssertNotNil(morning.nextRunAt)
        XCTAssertEqual(morning.projectName, "Website")
        XCTAssertEqual(morning.harnessName, "Codex")
        XCTAssertNil(morning.canResume)
        XCTAssertEqual(morning.lastRun?.outcome, .started)
        XCTAssertEqual(morning.lastRun?.taskId, ID.history)
        XCTAssertEqual(morning.lastRun?.line.hasPrefix("Last run "), true)
        let footer = listed[1]
        XCTAssertEqual(footer.status, "Paused")
        XCTAssertEqual(footer.canResume, true)
        XCTAssertNil(footer.nextRunAt)
        XCTAssertEqual(footer.projectName, "Website", "The project of the task it continues")
        XCTAssertEqual(footer.harnessName, "Claude Code")
        let screenshots = listed[2]
        XCTAssertFalse(screenshots.enabled)
        XCTAssertEqual(screenshots.status, "Turned off after 3 failed starts")
        XCTAssertEqual(screenshots.canResume, true)
        XCTAssertEqual(screenshots.lastRun?.outcome, .failed)
        XCTAssertNil(screenshots.lastRun?.taskId)
        let reminder = listed[3]
        XCTAssertEqual(reminder.status, "Ran once")
        XCTAssertNil(reminder.canResume, "A one-off that ran is edited on the Mac, not resumed")
        XCTAssertNil(reminder.projectName, "A chat")
        XCTAssertEqual(reminder.lastRun?.taskId, ID.chat)

        let unknown = try await ask("runScheduledTask", #","scheduleId":"nope""#)
        XCTAssertEqual(unknown.error?.code, .notFound)
        let ended = try await ask("setScheduledTaskEnabled", #","scheduleId":"\#(ID.reminderSchedule)","enabled":true"#)
        XCTAssertEqual(ended.error?.code, .notAllowed)

        let resumed = try await ask("setScheduledTaskEnabled", #","scheduleId":"\#(ID.footerSchedule)","enabled":true"#)
        XCTAssertTrue(resumed.ok)
        var seq = try await phone.event(.schedulesChanged).seq ?? 0
        let afterResuming = try await ask("scheduledTasks")
        let running = try XCTUnwrap(afterResuming.schedules?[1])
        XCTAssertTrue(running.enabled)
        XCTAssertNil(running.canResume)
        XCTAssertEqual(running.status?.hasPrefix("Next run "), true)

        let busy = try await ask("sendMessage", #","taskId":"\#(ID.history)","text":"Summarize the newest one too""#)
        XCTAssertTrue(busy.ok)
        let skip = try await ask("runScheduledTask", #","scheduleId":"\#(ID.morningSchedule)""#)
        XCTAssertTrue(skip.ok)
        let afterSkipping = try await ask("scheduledTasks")
        let skipped = try XCTUnwrap(afterSkipping.schedules?.first)
        XCTAssertEqual(skipped.lastRun?.outcome, .skipped)
        XCTAssertNil(skipped.lastRun?.taskId)
        XCTAssertEqual(skipped.lastRun?.line.hasSuffix(" · Skipped: the previous run is still going"), true)
        XCTAssertTrue(skipped.running, "The task of its latest started run works")

        let start = try await ask("runScheduledTask", #","scheduleId":"\#(ID.reminderSchedule)""#)
        XCTAssertTrue(start.ok)
        let again = try await ask("runScheduledTask", #","scheduleId":"\#(ID.reminderSchedule)""#)
        XCTAssertEqual(again.error?.code, .busy)
        var ran = reminder
        while ran.lastRun?.outcome != .started || ran.lastRun?.taskId == ID.chat {
            seq = try await phone.event(.schedulesChanged, after: seq).seq ?? seq
            let listing = try await ask("scheduledTasks")
            ran = try XCTUnwrap(listing.schedules?.last)
        }
        let task = try XCTUnwrap(ran.lastRun?.taskId)
        let started = try await ask("snapshot").tasks?.first { $0.id == task }
        XCTAssertEqual(started?.projectId, "chats")
        XCTAssertEqual(ran.status, "Ran once", "Run now does not make a one-off run on its own again")

        let audit = harness.audit.entries().filter { $0.type == "runScheduledTask" || $0.type == "setScheduledTaskEnabled" }
        XCTAssertEqual(audit.map(\.schedule), ["nope", ID.reminderSchedule, ID.footerSchedule, ID.morningSchedule,
                                               ID.reminderSchedule, ID.reminderSchedule])
        XCTAssertEqual(audit.map(\.result), ["notFound", "notAllowed", "ok", "ok", "ok", "busy"])
        XCTAssertTrue(audit.allSatisfy { $0.task == nil })
        do {
            let heard = try await other.event(.schedulesChanged, timeout: 0.3)
            XCTFail("Unexpected \(heard)")
        } catch is TestChannel.TimedOut {}
    }

    func testACodeTypedOnThePhoneGoesToTheHandoffAndOnlyItsSiteIsAudited() async throws {
        typealias ID = RemoteFixtureBridge.ID
        let fixture = RemoteFixtureBridge()
        defer { try? FileManager.default.removeItem(at: fixture.filesFolder) }
        let clock = RemoteTestClock()
        let harness = try await ServerHarness(clock: clock, serving: fixture)
        let phone = try await harness.authenticatedPhone()
        var sent = 0
        func ask(_ type: String, _ fields: String = "") async throws -> RemoteResponse {
            sent += 1
            clock.advance(by: 1)
            await harness.send(#"{"id":"r\#(sent)","type":"\#(type)"\#(fields)}"#, on: phone)
            return try await phone.response("r\(sent)")
        }
        func fill(tab: String, code: String) async throws -> RemoteResponse {
            try await ask("fillCode", #","taskId":"\#(ID.handoff)","requestId":"handoff_fixture_1","tabId":"\#(tab)","code":"\#(code)""#)
        }

        let snapshot = try await ask("snapshot")
        let waiting = try XCTUnwrap(snapshot.tasks?.first { $0.id == ID.handoff })
        XCTAssertEqual(waiting.codeField, RemoteHandoffCodeField(site: "github.com"))
        let shortCode = try await fill(tab: RemoteFixtureTabs.signInTab, code: "4-8")
        XCTAssertEqual(shortCode.error?.code, .badRequest)
        let otherTab = try await fill(tab: RemoteFixtureTabs.docsTab, code: "QX7K-9Z2")
        XCTAssertEqual(otherTab.error?.code, .requestNotFound)
        let filled = try await fill(tab: RemoteFixtureTabs.signInTab, code: "QX7K-9Z2")
        XCTAssertTrue(filled.ok)
        let again = try await fill(tab: RemoteFixtureTabs.signInTab, code: "QX7K9Z2")
        XCTAssertEqual(again.error?.code, .requestNotFound, "a handoff takes one code")

        let audit = harness.audit.entries().filter { $0.type == "fillCode" }
        XCTAssertEqual(audit.map(\.result), ["requestNotFound", "ok", "requestNotFound"], "a request refused as malformed is not audited")
        XCTAssertEqual(audit.map(\.origin), [nil, "https://github.com", nil])
        XCTAssertTrue(audit.allSatisfy { $0.task == ID.handoff && $0.device != nil && $0.input == nil })
        let written = try String(contentsOf: harness.auditURL, encoding: .utf8)
        XCTAssertFalse(written.contains("QX7K"), "the code is never written to the audit log")
        XCTAssertFalse(phone.sentTexts.contains { $0.contains("QX7K") }, "nothing the Mac sends back carries the code")
    }

    func testATasksFilesOpenThroughTheServer() async throws {
        typealias ID = RemoteFixtureBridge.ID
        let fixture = RemoteFixtureBridge()
        defer { try? FileManager.default.removeItem(at: fixture.filesFolder) }
        let clock = RemoteTestClock()
        let harness = try await ServerHarness(clock: clock, serving: fixture)
        let phone = try await harness.authenticatedPhone()
        var sent = 0
        func ask(_ type: String, _ fields: String = "") async throws -> RemoteResponse {
            sent += 1
            clock.advance(by: 1)
            await harness.send(#"{"id":"r\#(sent)","type":"\#(type)"\#(fields)}"#, on: phone)
            return try await phone.response("r\(sent)")
        }
        func read(_ path: String, offset: Int = 0, task: String = ID.history) async throws -> RemoteResponse {
            try await ask("readFile", #","taskId":"\#(task)","path":"\#(path)","offset":\#(offset)"#)
        }

        let snapshot = try await ask("snapshot")
        XCTAssertEqual(snapshot.taskFiles, true)
        let listing = try await ask("taskOutputs", #","taskId":"\#(ID.history)""#)
        let outputs = try XCTUnwrap(listing.outputs)
        XCTAssertEqual(outputs.map(\.name), ["crash-summary.pdf", "crash-chart.png"])
        XCTAssertTrue(outputs.allSatisfy { $0.size != nil && $0.writtenAt != nil })
        let pdf = try await read(outputs[0].path)
        XCTAssertEqual(pdf.mediaType, "application/pdf")
        XCTAssertEqual(pdf.data?.count, outputs[0].size)
        XCTAssertEqual(pdf.data?.prefix(5), Data("%PDF-".utf8))
        let png = try await read(outputs[1].path)
        XCTAssertEqual(png.mediaType, "image/png")
        XCTAssertEqual(png.data?.prefix(8), Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        let notes = try await read("reports/crash-notes.txt")
        XCTAssertEqual(notes.mediaType, "text/plain")
        XCTAssertEqual(notes.data.map { String(decoding: $0, as: UTF8.self) }?.hasPrefix("Crash notes"), true)

        let beside = try await read("../Desktop/private-notes.txt")
        XCTAssertEqual(beside.error?.code, .notFound)
        let timeline = try await read(RemoteFixtureBridge.crashTimeline)
        XCTAssertEqual(timeline.mediaType, "text/markdown")
        XCTAssertEqual(timeline.data.map { String(decoding: $0, as: UTF8.self) }?.hasPrefix("# Crash timeline"), true)
        let otherTasks = try await read(RemoteFixtureBridge.crashTimeline, task: ID.idle)
        XCTAssertEqual(otherTasks.error?.code, .notFound, "Named in another task's conversation")
        let elsewhere = try await read(outputs[0].path, task: ID.idle)
        XCTAssertEqual(elsewhere.error?.code, .notFound, "Another task's output")
        let none = try await ask("taskOutputs", #","taskId":"\#(ID.idle)""#)
        XCTAssertEqual(none.outputs, [])
        let unknown = try await ask("taskOutputs", #","taskId":"nope""#)
        XCTAssertEqual(unknown.error?.code, .notFound)
    }

    func testTheHandoffTasksSignInTabTakesInputThroughTheServer() async throws {
        typealias ID = RemoteFixtureBridge.ID
        let harness = try await ServerHarness(serving: RemoteFixtureBridge(speed: 50))
        let phone = try await harness.authenticatedPhone()
        var sent = 0
        func ask(_ type: String, _ fields: String = "") async throws -> RemoteResponse {
            sent += 1
            await harness.send(#"{"id":"r\#(sent)","type":"\#(type)"\#(fields)}"#, on: phone)
            return try await phone.response("r\(sent)")
        }
        let acker = Task {
            var acknowledged: Set<Int> = []
            while !Task.isCancelled {
                for event in phone.events(.tabFrame) {
                    guard let number = event.frame, acknowledged.insert(number).inserted else { continue }
                    await harness.send(#"{"id":"ack\#(number)","type":"tabFrameAck","taskId":"\#(ID.handoff)","tabId":"\#(event.tabId ?? "")","frame":\#(number)}"#,
                                       on: phone)
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        defer { acker.cancel() }
        var seq = 0
        func frame() async throws -> RemoteEvent {
            let event = try await phone.event(.tabFrame, after: seq)
            seq = event.seq ?? seq
            return event
        }
        func input(_ input: String) async throws -> RemoteResponse {
            try await ask("tabInput", #","taskId":"\#(ID.handoff)","tabId":"\#(RemoteFixtureTabs.signInTab)","input":\#(input)"#)
        }

        let snapshot = try await ask("snapshot")
        XCTAssertEqual(snapshot.browserTabs, true)
        XCTAssertEqual(snapshot.tabFramesInFlight, true, "the server paces any bridge's frames, two in flight when asked")
        let conversation = try await ask("subscribeTask", #","taskId":"\#(ID.handoff)""#)
        XCTAssertEqual(conversation.items?.last?.tabId, RemoteFixtureTabs.signInTab, "the handoff names its tab")
        let watching = try await ask("watchTab", #","taskId":"\#(ID.handoff)","maxWidth":640"#)
        XCTAssertEqual(watching.tabId, RemoteFixtureTabs.signInTab)
        XCTAssertEqual(watching.tabs?.map(\.tabId), [RemoteFixtureTabs.docsTab, RemoteFixtureTabs.signInTab])
        XCTAssertEqual(watching.tabs?.last?.requestId, "handoff_fixture_1")
        XCTAssertEqual(watching.tabs?.last?.waiting, "handoff")

        let page = try await frame()
        XCTAssertEqual(page.mediaType, "image/png")
        XCTAssertEqual([page.width, page.height], [640, 400])
        XCTAssertEqual([page.viewportWidth, page.viewportHeight], [640, 400])
        let image = try XCTUnwrap(page.image)
        XCTAssertLessThan(image.count, 20_000, "a page of flat colors is a few kilobytes")
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: image))
        XCTAssertEqual([bitmap.pixelsWide, bitmap.pixelsHigh], [640, 400])
        let header = try XCTUnwrap(bitmap.colorAt(x: 600, y: 20)?.usingColorSpace(.sRGB))
        XCTAssertEqual(Int((header.redComponent * 255).rounded()), 0x24, "the header bar")
        let button = try XCTUnwrap(bitmap.colorAt(x: 180, y: 245)?.usingColorSpace(.sRGB))
        XCTAssertEqual(Int((button.greenComponent * 255).rounded()), 0x88, "the Sign in button")

        let clicked = try await input(#"{"kind":"click","x":200,"y":145}"#)
        XCTAssertTrue(clicked.ok)
        let focused = try await frame()
        XCTAssertNotEqual(focused.image, page.image)
        _ = try await input(#"{"kind":"text","text":"octocat"}"#)
        _ = try await input(#"{"kind":"key","key":"Tab"}"#)
        try await waitFor { phone.events(.browserTabsChanged).last?.tabs?.last?.inputMode == "password" }
        let marked = try XCTUnwrap(phone.events(.browserTabsChanged).last?.tabs?.last)
        XCTAssertEqual(marked.passwordField, true, "a client masks what it types into the password field")
        XCTAssertEqual(marked.editableField, true, "a client raises its keyboard")
        XCTAssertEqual(marked.editableFocusCount, 2, "the username field's focus, then the password field's")
        _ = try await input(#"{"kind":"text","text":"hunter2"}"#)
        _ = try await input(#"{"kind":"click","x":300,"y":255}"#)
        try await waitFor { phone.events(.browserTabsChanged).last?.tabs?.last?.title == "New release · acme/web" }

        let done = try await ask("answerHandoff", #","taskId":"\#(ID.handoff)","requestId":"handoff_fixture_1","answer":"done""#)
        XCTAssertTrue(done.ok)
        try await waitFor { phone.events(.browserTabsChanged).last?.tabs?.last?.requestId == nil }
        let docs = try await ask("tabInput", #","taskId":"\#(ID.handoff)","tabId":"\#(RemoteFixtureTabs.docsTab)","input":{"kind":"click","x":1,"y":1}"#)
        XCTAssertEqual(docs.error?.code, .notAllowed, "input goes to the watched tab")

        _ = try await ask("watchTab", #","taskId":"\#(ID.handoff)","viewport":{"width":390,"height":844,"mobile":true}"#)
        try await waitFor { phone.events(.tabFrame).last?.viewportWidth == 390 }
        XCTAssertEqual(phone.events(.tabFrame).last?.width, 390)
        let phoneSized = phone.events(.tabFrame).count
        _ = try await input(#"{"kind":"navigate","action":"reload"}"#)
        try await waitFor { phone.events(.tabFrame).count > phoneSized }

        XCTAssertEqual(snapshot.tabPermissions, true)
        let asking = try XCTUnwrap(watching.tabs?.first?.permission)
        XCTAssertEqual(asking.permissions, ["camera", "microphone"])
        XCTAssertGreaterThan(asking.prompt, 1 << 53)
        XCTAssertEqual(watching.tabs?.first?.waiting, "permission")
        func answer(_ given: String) async throws -> RemoteResponse {
            try await ask("answerTabPermission",
                          #","taskId":"\#(ID.handoff)","tabId":"\#(RemoteFixtureTabs.docsTab)","prompt":\#(asking.prompt),"answer":"\#(given)""#)
        }
        let unwatched = try await answer("allow")
        XCTAssertEqual(unwatched.error?.code, .notAllowed, "the tab is not the one watched")
        _ = try await ask("watchTab", #","taskId":"\#(ID.handoff)","tabId":"\#(RemoteFixtureTabs.docsTab)""#)
        let allowed = try await answer("allow")
        XCTAssertTrue(allowed.ok)
        try await waitFor { phone.events(.browserTabsChanged).last?.tabs?.first?.permission == nil }
        let again = try await answer("block")
        XCTAssertEqual(again.error?.code, .notFound, "that prompt is no longer up")
    }

    private func waitFor(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(testWaitLimitSeconds)
        while !condition() {
            guard Date() < deadline else { return XCTFail("Condition not met in time", file: file, line: line) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
