import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsHostWaitsTests: XCTestCase {
    private func setting(_ id: String, _ value: String, role: String? = nil) -> RemoteSetting {
        RemoteSetting(id: id, name: id, value: value,
                      choices: ["a", "b", "c"].map { RemoteSetting.Choice(value: $0, name: $0) }, role: role)
    }

    func testAPressWaitsForItsAnswerAndThenForTheChange() throws {
        var asks = RemotePressedAsks()
        let first = try XCTUnwrap(asks.begin("row", mark: "1"))
        XCTAssertTrue(asks.waits("row", mark: "2"), "not answered yet, whatever changed meanwhile")
        XCTAssertNil(asks.begin("row", mark: "1"))
        XCTAssertFalse(asks.isLate("row", mark: "1"))
        asks.late("row", first)
        XCTAssertTrue(asks.isLate("row", mark: "1"))
        asks.take("row", first)
        XCTAssertTrue(asks.waits("row", mark: "1"))
        XCTAssertFalse(asks.waits("row", mark: "2"), "the change has come")
        let second = try XCTUnwrap(asks.begin("row", mark: "2"))
        asks.end("row", first)
        XCTAssertTrue(asks.waits("row", mark: "2"), "an older end leaves the newer press")
        asks.end("row", second)
        XCTAssertFalse(asks.waits("row", mark: "2"))
    }

    func testTheLastOfSeveralPicksIsShownUntilItsAnswer() {
        var picks = RemoteSettingPicks()
        let old = [setting("model", "a"), setting("effort", "a")], next = [setting("model", "b"), setting("effort", "a")]
        let first = picks.pick("model", "b"), second = picks.pick("model", "c")
        XCTAssertEqual(picks.shown(over: old).map(\.value), ["c", "a"])
        XCTAssertEqual(picks.end(first, isTaken: true, before: old, after: next), .passed)
        XCTAssertEqual(picks.shown(over: next).map(\.value), ["c", "a"], "neither the first answer nor an event moves the chip")
        XCTAssertEqual(picks.end(second, isTaken: true, before: next, after: [setting("model", "c")]), .holds)
        XCTAssertTrue(picks.isEmpty)
    }

    func testARefusedPickIsTakenBackAndAnUnchangedOneIsTold() {
        var picks = RemoteSettingPicks()
        let held = [setting("model", "a")]
        let refused = picks.pick("model", "b")
        XCTAssertEqual(picks.end(refused, isTaken: false, before: held, after: held), .refused)
        XCTAssertEqual(picks.shown(over: held), held)
        let lost = picks.pick("model", "b")
        XCTAssertEqual(picks.end(lost, isTaken: true, before: held, after: held), .unchanged)
        let other = picks.pick("model", "b")
        XCTAssertEqual(picks.end(other, isTaken: true, before: held, after: [setting("model", "c")]), .holds,
                       "a host may keep the choice under another name")
    }

    func testAPickThatIsNotAmongTheChoicesIsNotShown() {
        XCTAssertEqual(RemoteSettingPicks.lay(["model": "z"], over: [setting("model", "a")]).map(\.value), ["a"])
    }

    func testWhatWasAskedOfAPullRequestIsShownOnItsCard() {
        var changes = SessionRailContent.Changes()
        changes.pullRequestState = .init(url: URL(string: "https://example.com/pull/1")!, folder: URL(filePath: "/"),
                                         repository: "a/b")
        changes.asksAboutAutoFix = true
        var other = changes
        RemoteRailProjection.showAsked(["stopAgent:x", "loadLog:1"], in: &other)
        XCTAssertEqual(other, changes)
        RemoteRailProjection.showAsked(["setAutoFix:true"], in: &changes)
        XCTAssertEqual(changes.pullRequestState?.runningAction, RemoteRailProjection.askedAction)
        XCTAssertEqual(changes.autoFix?.choice, .on)
        XCTAssertFalse(changes.asksAboutAutoFix)
    }

    @MainActor
    private final class Host {
        let model = RemoteHostModel(host: RemoteSavedHost(name: "Studio", hostKey: Data(repeating: 7, count: 32), direct: []),
                                    clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        var asked: [(id: String, request: RemoteRequest)] = []
        var delivers = true

        init() {
            model.deliver = { [weak self] id, request in
                await MainActor.run {
                    self?.asked.append((id, request))
                    return self?.delivers ?? true
                }
            }
            model.handle(.state(.connected(.relay, RemoteHandshakeReply(ok: true))))
        }

        func ids(_ isWanted: (RemoteRequest) -> Bool) -> [String] { asked.filter { isWanted($0.request) }.map(\.id) }

        var settings: [String] { ids { if case .setTaskSetting = $0 { true } else { false } } }
        var options: [String] { ids { if case .newTaskOptions = $0 { true } else { false } } }
        var starts: [String] { ids { if case .createTask = $0 { true } else { false } } }
        var snapshots: [String] { ids { if case .snapshot = $0 { true } else { false } } }
        var rails: [String] { ids { if case .taskRail = $0 { true } else { false } } }
        var railActions: [String] { ids { if case .railAction = $0 { true } else { false } } }
        var accountLists: [String] { ids { if case .taskAccounts = $0 { true } else { false } } }
        var schedules: [String] { ids { if case .scheduledTasks = $0 { true } else { false } } }
        var archives: [String] { ids { if case .archivedTasks = $0 { true } else { false } } }
        var actions: [String] { ids { if case .taskAction = $0 { true } else { false } } }
        var saves: [(id: String, scheduleID: String?)] {
            asked.compactMap { if case let .saveScheduledTask(id, _, _, _) = $0.request { ($0.id, id) } else { nil } }
        }

        func loseLine() { model.handle(.state(.waiting(retryAt: .distantFuture, reason: "Closed"))) }
        func comeBack() { model.handle(.state(.connected(.relay, RemoteHandshakeReply(ok: true)))) }

        func list(_ id: String, _ schedules: [ScheduledTask], as shown: (String) -> String = { $0 }) {
            var response = RemoteResponse(re: id)
            response.scheduleEditing = true
            response.schedules = schedules.map { schedule in
                var copy = schedule
                copy.name = shown(copy.name)
                copy.prompt = shown(copy.prompt)
                var listed = RemoteSchedule(id: schedule.id.uuidString, name: copy.name, when: "", enabled: true, harnessName: "Codex")
                listed.definition = try? JSONEncoder().encode(copy)
                return listed
            }
            model.handle(.response(response))
        }

        var switches: [Bool] {
            asked.compactMap { if case let .setScheduledTaskEnabled(_, enabled) = $0.request { enabled } else { nil } }
        }

        var older: [String] { ids { if case .loadOlder = $0 { true } else { false } } }

        func answerRail(_ id: String, autoFix: Bool) {
            var response = RemoteResponse(re: id), facts = RemoteRailFacts()
            facts.autoFixOn = autoFix
            response.rail = facts
            model.handle(.response(response))
        }

        func answer(_ id: String, _ settings: [RemoteSetting]) {
            var response = RemoteResponse(re: id)
            response.settings = settings
            model.handle(.response(response))
        }

        func refuse(_ id: String) { model.handle(.response(.failure(id, RemoteError(.notAllowed)))) }
    }

    private func turn(_ number: Int) -> RemoteItem {
        var item = RemoteItem(id: "i\(number)", turnId: "t\(number)", kind: .assistant)
        item.role = "answer"
        item.text = "Answer \(number)"
        return item
    }

    func testALateRefusalOfOlderTurnsLeavesTheNewerQuestionAlone() async throws {
        let host = Host(), model = host.model
        model.openConversation("A")
        let conversation = try XCTUnwrap(model.conversations["A"])
        conversation.load([turn(5)], cursor: "t:t5", hasOlder: true)
        model.loadOlder("A")
        try await settle { host.older.count == 1 }
        conversation.load([turn(9)], cursor: "t:t9", hasOlder: true)
        model.loadOlder("A")
        try await settle { host.older.count == 2 }
        model.handle(.response(.failure(host.older[0], RemoteError(.invalidCursor))))
        XCTAssertTrue(conversation.isLoadingOlder, "the newer question still waits for its answer")
        var answer = RemoteResponse(re: host.older[1])
        answer.items = [turn(8)]
        answer.cursor = "t:t8"
        answer.hasOlder = true
        model.handle(.response(answer))
        XCTAssertFalse(conversation.isLoadingOlder)
        XCTAssertEqual(conversation.presentation.turns.map(\.id), ["t8", "t9"])
        XCTAssertEqual(host.older.count, 2)
    }

    private func settle(_ done: () -> Bool) async throws {
        for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done())
    }

    func testAChosenModelIsShownAtOnceAndTakenBackWithTheReason() async throws {
        let host = Host(), model = host.model
        model.openConversation("A")
        model.taskSettings["A"] = [setting("model", "a", role: "model")]
        func shown() -> String? { model.shownTaskSettings("A").first?.value }
        model.chooseTaskSetting("A", .providerOption(id: "model", value: "b"))
        model.chooseTaskSetting("A", .providerOption(id: "model", value: "c"))
        XCTAssertEqual(shown(), "c")
        try await settle { host.settings.count == 2 }
        host.answer(host.settings[0], [setting("model", "b", role: "model")])
        XCTAssertEqual(shown(), "c")
        model.taskSettings["A"] = [setting("model", "b", role: "model")]
        XCTAssertEqual(shown(), "c")
        XCTAssertNil(model.commandError)
        host.refuse(host.settings[1])
        XCTAssertEqual(shown(), "b", "what the host said last")
        XCTAssertNotNil(model.commandError)
        XCTAssertTrue(model.settingPicks.isEmpty)
    }

    func testARefusalGoesWhenTheSamePressIsTaken() async throws {
        let host = Host(), model = host.model
        model.openConversation("A")
        model.taskSettings["A"] = [setting("model", "a", role: "model"), setting("effort", "a", role: "effort")]
        func pick(_ id: String, _ value: String) async throws -> String {
            let count = host.settings.count
            model.chooseTaskSetting("A", .providerOption(id: id, value: value))
            try await settle { host.settings.count == count + 1 }
            return host.settings[count]
        }
        host.refuse(try await pick("model", "b"))
        XCTAssertNotNil(model.commandError)
        host.answer(try await pick("effort", "b"), [setting("model", "a", role: "model"), setting("effort", "b", role: "effort")])
        XCTAssertNotNil(model.commandError, "another press says nothing about the refused one")
        host.answer(try await pick("model", "c"), [setting("model", "c", role: "model"), setting("effort", "b", role: "effort")])
        XCTAssertNil(model.commandError)
        host.refuse(try await pick("model", "b"))
        model.commandError = "Said by another page"
        host.answer(try await pick("model", "b"), [setting("model", "b", role: "model"), setting("effort", "b", role: "effort")])
        XCTAssertEqual(model.commandError, "Said by another page")

        for (account, isRefused) in [("work", true), ("home", false)] {
            let choice = Task { await model.chooseTaskAccount(account, taskID: "A") }
            let count = isRefused ? 1 : 2
            try await settle { host.actions.count == count }
            if isRefused {
                host.refuse(host.actions[count - 1])
            } else {
                model.handle(.response(RemoteResponse(re: host.actions[count - 1])))
            }
            let isTaken = await choice.value
            XCTAssertEqual(isTaken, !isRefused)
            XCTAssertEqual(model.commandError != nil, isRefused)
        }
    }

    func testALostLineTakesTheChoiceBack() async throws {
        let host = Host(), model = host.model
        model.taskSettings["A"] = [setting("model", "a", role: "model")]
        model.chooseTaskSetting("A", .providerOption(id: "model", value: "b"))
        model.handle(.state(.waiting(retryAt: Date().addingTimeInterval(5), reason: "Closed")))
        XCTAssertEqual(model.shownTaskSettings("A").first?.value, "a")
        XCTAssertTrue(model.settingPicks.isEmpty)
    }

    private func form(_ host: Host) -> RemoteNewTaskForm {
        let draft = TaskComposerDraft()
        draft.text = "Run the tests"
        return RemoteNewTaskForm(model: host.model, draft: draft)
    }

    func testAnEnterWhileTheChoicesAreReadStartsTheTaskAfterwards() async throws {
        let host = Host(), form = form(host)
        let read = Task { await form.readOptions() }
        try await settle { host.options.count == 1 }
        form.start()
        XCTAssertTrue(form.isStartHeld)
        XCTAssertTrue(host.starts.isEmpty)
        host.answer(host.options[0], [setting("model", "a", role: "model")])
        await read.value
        XCTAssertFalse(form.isStartHeld)
        try await settle { host.starts.count == 1 }
    }

    func testAPageOpenedAgainKnowsTheStartThatIsUnderWay() async throws {
        for isRefused in [false, true] {
            let host = Host(), first = form(host)
            first.projectID = "A"
            var opened: String?
            first.openTask = { opened = $0 }
            first.start()
            try await settle { host.starts.count == 1 }
            let again = RemoteNewTaskForm(model: host.model, draft: first.draft)
            again.projectID = "B"
            XCTAssertTrue(again.isStarting)
            XCTAssertFalse(again.canStart)
            again.start()
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(host.starts.count, 1)
            if isRefused {
                host.refuse(host.starts[0])
            } else {
                var response = RemoteResponse(re: host.starts[0])
                response.taskId = "new"
                host.model.handle(.response(response))
            }
            try await settle { !again.isStarting }
            XCTAssertEqual(opened, isRefused ? nil : "new")
            XCTAssertEqual(again.draft.text.isEmpty, !isRefused)
            XCTAssertEqual(host.model.commandError != nil, isRefused)
            XCTAssertEqual(again.canStart, isRefused)
        }
    }

    func testAComputerThatHasJustOpenedIsAskedAgainForItsNewTask() async throws {
        let host = Host(), model = host.model
        model.newTaskWaits = [.milliseconds(20), .milliseconds(20)]
        try await settle { host.snapshots.count == 1 }
        model.handle(.response(RemoteResponse(re: host.snapshots[0])))
        XCTAssertNil(model.newTask)
        try await settle { host.snapshots.count == 2 }
        model.handle(.response(RemoteResponse(re: host.snapshots[1])))
        try await settle { host.snapshots.count == 3 }
        var found = RemoteResponse(re: host.snapshots[2])
        found.newTask = RemoteNewTask(harness: "codex", harnessName: "Codex")
        found.projects = [RemoteProject(id: "p", name: "Other", kind: .chats)]
        model.handle(.response(found))
        try await settle { model.newTask?.harness == "codex" }
        XCTAssertTrue(model.projects.isEmpty, "the list goes on following its events")
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(host.snapshots.count, 3)
    }

    func testTheChoicesAreReadAgainOnceTheComputerHasFoundItsAgents() async throws {
        let host = Host(), model = host.model
        model.newTaskWaits = [.milliseconds(20)]
        try await settle { host.snapshots.count == 1 }
        let form = RemoteNewTaskForm(model: model, draft: TaskComposerDraft())
        let before = form.optionsKey
        model.handle(.response(RemoteResponse(re: host.snapshots[0])))
        XCTAssertEqual(form.optionsKey, before)
        try await settle { host.snapshots.count == 2 }
        var found = RemoteResponse(re: host.snapshots[1])
        found.newTask = RemoteNewTask(harness: "codex", harnessName: "Codex")
        model.handle(.response(found))
        try await settle { model.newTask != nil }
        XCTAssertNotEqual(form.optionsKey, before, "the choices were refused while it still looked for its agents")
    }

    func testAnotherAgentFoundSoonAfterTheConnectionIsReadIntoAnUntouchedForm() async throws {
        let host = Host(), model = host.model
        model.newTaskWaits = []
        try await settle { host.snapshots.count == 1 }
        var first = RemoteResponse(re: host.snapshots[0])
        first.newTask = RemoteNewTask(harness: "pi", harnessName: "Pi")
        model.handle(.response(first))
        let form = RemoteNewTaskForm(model: model, draft: TaskComposerDraft())
        let before = form.optionsKey
        var found = RemoteEvent(.tasksChanged)
        found.newTask = RemoteNewTask(harness: "codex", harnessName: "Codex")
        model.handle(.event(found))
        let after = form.optionsKey
        XCTAssertNotEqual(after, before)
        model.handle(.event(found))
        XCTAssertEqual(form.optionsKey, after, "the same agent told again changes nothing")
    }

    func testAnAgentChosenLaterOnTheComputerLeavesAnOpenFormAlone() async throws {
        let host = Host(), model = host.model
        model.newTaskWaits = []
        model.newTaskSettling = 0
        try await settle { host.snapshots.count == 1 }
        var first = RemoteResponse(re: host.snapshots[0])
        first.newTask = RemoteNewTask(harness: "codex", harnessName: "Codex")
        model.handle(.response(first))
        let form = RemoteNewTaskForm(model: model, draft: TaskComposerDraft())
        let before = form.optionsKey
        var chosen = RemoteEvent(.tasksChanged)
        chosen.newTask = RemoteNewTask(harness: "pi", harnessName: "Pi")
        model.handle(.event(chosen))
        XCTAssertEqual(model.newTask?.harness, "pi")
        XCTAssertEqual(form.optionsKey, before)
    }

    func testPicksAreAskedForWithTheAgentTheyWereMadeOnUntilItIsGone() async throws {
        let host = Host(), model = host.model
        model.newTaskWaits = []
        try await settle { host.snapshots.count == 1 }
        model.handle(.response(RemoteResponse(re: host.snapshots[0])))
        let form = RemoteNewTaskForm(model: model, draft: TaskComposerDraft())
        func asked(_ id: String) -> (harness: String?, settings: [String: String])? {
            for one in host.asked where one.id == id {
                if case let .newTaskOptions(_, harness, settings, _, _, _) = one.request { return (harness, settings) }
            }
            return nil
        }
        let first = Task { await form.readOptions() }
        try await settle { host.options.count == 1 }
        XCTAssertNil(asked(host.options[0])?.harness)
        var described = RemoteResponse(re: host.options[0])
        described.harness = "pi"
        described.settings = [setting("model", "a", role: "model")]
        model.handle(.response(described))
        await first.value
        form.pick("model", "b")
        let second = Task { await form.readOptions() }
        try await settle { host.options.count == 2 }
        XCTAssertEqual(asked(host.options[1])?.harness, "pi")
        XCTAssertEqual(asked(host.options[1])?.settings, ["model": "b"])
        model.handle(.response(.failure(host.options[1], RemoteError(.notAllowed, "gone", reason: .harness))))
        try await settle { host.options.count == 3 }
        XCTAssertNil(asked(host.options[2])?.harness)
        XCTAssertEqual(asked(host.options[2])?.settings, [:])
        described = RemoteResponse(re: host.options[2])
        described.harness = "codex"
        model.handle(.response(described))
        await second.value
        XCTAssertEqual(form.harnessID, "codex")
        XCTAssertTrue(form.picks.isEmpty)
    }

    func testANewTaskAndAWayOfWaitingMessagesThatAreToldLaterAreTaken() async throws {
        let host = Host(), model = host.model
        model.newTaskWaits = []
        try await settle { host.snapshots.count == 1 }
        var first = RemoteResponse(re: host.snapshots[0])
        first.followUp = .steer
        model.handle(.response(first))
        let form = RemoteNewTaskForm(model: model, draft: TaskComposerDraft())
        let before = form.optionsKey
        var changed = RemoteEvent(.tasksChanged)
        changed.newTask = RemoteNewTask(harness: "codex", harnessName: "Codex")
        changed.followUp = .queue
        model.handle(.event(changed))
        XCTAssertEqual(model.newTask?.harness, "codex")
        XCTAssertEqual(model.followUp, .queue)
        XCTAssertNotEqual(form.optionsKey, before)
        model.handle(.event(RemoteEvent(.tasksChanged)))
        XCTAssertEqual(model.newTask?.harness, "codex")
        XCTAssertEqual(model.followUp, .queue)
    }

    func testAChangedWayOfWaitingMessagesMakesTheHostTellItsDevices() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-follow-up-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = try XCTUnwrap(WindowsPreferences.open(in: folder, movingFrom: UserDefaults(suiteName: "empty-\(UUID())")!))
        let watched = RemoteSnapshotPreferences(defaults: defaults)
        var changes = 0
        watched.onChange = { changes += 1 }
        defaults.set("else", forKey: "YardletOther")
        defaults.set(FollowUpMode.queue.rawValue, forKey: FollowUpMode.preferenceKey)
        try await settle { changes == 1 }
        defaults.set(FollowUpMode.steer.rawValue, forKey: FollowUpMode.preferenceKey)
        try await settle { changes == 2 }
    }

    func testRefusedQuestionsDoNotTakeTheNewTaskAway() async throws {
        let host = Host(), model = host.model
        model.newTaskWaits = [.milliseconds(20)]
        try await settle { host.snapshots.count == 1 }
        var first = RemoteResponse(re: host.snapshots[0])
        first.newTask = RemoteNewTask(harness: "codex", harnessName: "Codex")
        model.handle(.response(first))
        model.handle(.state(.connected(.relay, RemoteHandshakeReply(ok: true))))
        try await settle { host.snapshots.count == 2 }
        model.handle(.response(RemoteResponse(re: host.snapshots[1])))
        try await settle { host.snapshots.count == 3 }
        model.handle(.response(.failure(host.snapshots[2], RemoteError(.rateLimited))))
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(model.newTask?.harness, "codex")
    }

    func testAnEarlierNewTaskStaysUntilTheComputerHasNoneForGood() async throws {
        let host = Host(), model = host.model
        model.newTaskWaits = [.milliseconds(20)]
        try await settle { host.snapshots.count == 1 }
        var first = RemoteResponse(re: host.snapshots[0])
        first.newTask = RemoteNewTask(harness: "codex", harnessName: "Codex")
        model.handle(.response(first))
        XCTAssertNotNil(model.newTask)
        model.handle(.state(.connected(.relay, RemoteHandshakeReply(ok: true))))
        try await settle { host.snapshots.count == 2 }
        model.handle(.response(RemoteResponse(re: host.snapshots[1])))
        XCTAssertEqual(model.newTask?.harness, "codex", "it may only have opened just now")
        try await settle { host.snapshots.count == 3 }
        XCTAssertEqual(model.newTask?.harness, "codex")
        model.handle(.response(RemoteResponse(re: host.snapshots[2])))
        try await settle { model.newTask == nil }
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(host.snapshots.count, 3)
    }

    func testAStartThatIsNotAnsweredCanBePressedAgainWithoutASecondTask() async throws {
        let host = Host(), model = host.model
        try await settle { host.snapshots.count == 1 }
        var list = RemoteResponse(re: host.snapshots[0])
        list.clientTaskIds = true
        model.handle(.response(list))
        let draft = TaskComposerDraft()
        draft.text = "Run the tests"
        let form = RemoteNewTaskForm(model: model, draft: draft, startLimit: .milliseconds(100))
        var opened: [String] = []
        form.openTask = { opened.append($0) }
        form.start()
        try await settle { host.starts.count == 1 && !form.isStarting }
        XCTAssertNotNil(model.commandError)
        XCTAssertTrue(form.canStart)
        XCTAssertEqual(draft.text, "Run the tests")
        form.start()
        try await settle { host.starts.count == 2 }
        let ids = host.asked.compactMap { if case let .createTask(start) = $0.request { start.clientMessageID } else { nil } }
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(Set(ids).count, 1)
        for id in host.starts {
            var response = RemoteResponse(re: id)
            response.taskId = "new"
            model.handle(.response(response))
        }
        try await settle { !opened.isEmpty }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(opened, ["new"])
        XCTAssertNil(model.commandError)
    }

    func testAStartOnAComputerThatMayStartItTwiceWaitsOn() async throws {
        let host = Host(), draft = TaskComposerDraft()
        draft.text = "Run the tests"
        let form = RemoteNewTaskForm(model: host.model, draft: draft, startLimit: .milliseconds(50))
        form.start()
        try await settle { host.starts.count == 1 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(form.isStarting)
    }

    func testAStartRefusedForAStaleChoiceReadsTheChoicesAgain() async throws {
        let host = Host(), form = form(host)
        let read = Task { await form.readOptions() }
        try await settle { host.options.count == 1 }
        host.answer(host.options[0], [setting("effort", "a", role: "effort")])
        await read.value
        form.start()
        try await settle { host.starts.count == 1 }
        let error = RemoteError(.notAllowed, "effort has no such choice now", reason: .setting, setting: "effort")
        host.model.handle(.response(.failure(host.starts[0], error)))
        try await settle { host.options.count == 2 && !form.isStarting }
        XCTAssertNotNil(host.model.commandError)
        host.answer(host.options[1], [setting("effort", "b", role: "effort")])
        try await settle { !form.isReadingOptions }
        XCTAssertNotNil(host.model.commandError, "the reason stays to be read")
        form.start()
        try await settle { host.starts.count == 2 }
        guard case let .createTask(start) = host.asked.last?.request else { return XCTFail("no second start") }
        XCTAssertEqual(start.settings, ["effort": "b"])
    }

    func testAnAccountThatWentIsLeftOutAndTheOtherChoicesStay() async throws {
        let host = Host(), form = form(host), settings = [setting("effort", "a", role: "effort"), setting("mode", "b", role: "mode")]
        form.chooseAccount("work")
        form.choose(.providerOption(id: "mode", value: "b"))
        form.choose(.providerOption(id: "effort", value: "a"))
        let read = Task { await form.readOptions() }
        try await settle { host.options.count == 1 }
        host.model.handle(.response(.failure(host.options[0], RemoteError(.notAllowed, "The account is unavailable", reason: .account))))
        try await settle { host.options.count == 2 }
        XCTAssertNil(form.accountID)
        XCTAssertEqual(form.picks, ["mode": "b", "effort": "a"])
        let gone = RemoteError(.notAllowed, "effort has no such choice now", reason: .setting, setting: "effort")
        host.model.handle(.response(.failure(host.options[1], gone)))
        try await settle { host.options.count == 3 }
        XCTAssertEqual(form.picks, ["mode": "b"])
        host.answer(host.options[2], settings)
        await read.value
        XCTAssertEqual(host.model.commandError,
                       RemoteHostModel.message(for: RemoteError(.notAllowed, "", reason: .account), host: host.model.name))
        XCTAssertEqual(host.options.count, 3)
        XCTAssertTrue(host.starts.isEmpty)
        form.start()
        try await settle { host.starts.count == 1 }
        guard case let .createTask(start) = host.asked.last?.request else { return XCTFail("no start") }
        XCTAssertNil(start.accountID)
    }

    func testARefusedAccountReadsTheListAgain() async throws {
        let host = Host(), accounts = HostTaskAccounts(model: host.model, taskID: "A")
        func list(_ id: String, _ names: [String]) {
            var response = RemoteResponse(re: id)
            response.taskAccounts = names.map { RemoteAccount(id: $0, name: $0, current: nil, available: true) }
            host.model.handle(.response(response))
        }
        XCTAssertTrue(accounts.isLoading)
        let first = Task { await accounts.read(refresh: false) }
        try await settle { host.accountLists.count == 1 }
        list(host.accountLists[0], ["work", "home"])
        await first.value
        let choice = Task { await accounts.choose("work") }
        try await settle { host.actions.count == 1 }
        XCTAssertTrue(accounts.isChoosing)
        host.refuse(host.actions[0])
        try await settle { host.accountLists.count == 2 }
        XCTAssertNotNil(accounts.problem)
        XCTAssertFalse(accounts.isChoosing)
        list(host.accountLists[1], ["home"])
        let isTaken = await choice.value
        XCTAssertFalse(isTaken)
        XCTAssertEqual(accounts.accounts?.map(\.id), ["home"])
        XCTAssertNotNil(accounts.problem, "the reason stays to be read")
        let refresh = Task { await accounts.read(refresh: true) }
        try await settle { host.accountLists.count == 3 }
        XCTAssertNil(accounts.problem)
        list(host.accountLists[2], ["home"])
        await refresh.value
        XCTAssertNil(accounts.problem)
    }

    func testAccountsThatCouldNotBeReachedAreReadOnceTheLineIsBack() async throws {
        let host = Host(), accounts = HostTaskAccounts(model: host.model, taskID: "A")
        accounts.onChange = { [weak accounts] in accounts?.readLost() }
        let choice = Task { await accounts.choose("work") }
        try await settle { host.actions.count == 1 }
        host.delivers = false
        host.loseLine()
        let isTaken = await choice.value
        XCTAssertFalse(isTaken)
        XCTAssertNotNil(accounts.problem)
        let before = host.accountLists.count
        host.delivers = true
        host.comeBack()
        accounts.readLost()
        try await settle { host.accountLists.count == before + 1 }
        var response = RemoteResponse(re: host.accountLists[before])
        response.taskAccounts = [RemoteAccount(id: "work", name: "work", current: nil, available: true)]
        host.model.handle(.response(response))
        try await settle { accounts.accounts != nil }
        XCTAssertNil(accounts.problem)
        accounts.readLost()
        XCTAssertFalse(accounts.isReading)
    }

    func testALostSaveIsLookedForInTheList() async throws {
        let host = Host(), text = "Sum up the notes", old = schedule("Other"), made = schedule(text)
        let saving = try await lostCreation(on: host, text, beside: old)
        let first = Task { await saving.lookForLost() }
        try await settle { host.schedules.count == 2 }
        host.list(host.schedules[1], [old])
        let missing = await first.value
        XCTAssertEqual(missing, .missing)
        let second = Task { await saving.lookForLost() }
        try await settle { host.schedules.count == 3 }
        host.list(host.schedules[2], [old, made])
        let found = await second.value
        XCTAssertEqual(found, .saved(made.id.uuidString))
        XCTAssertEqual(host.saves.count, 1)
    }

    func testALostChangeThatTheListCannotTellIsNotCalledSaved() async throws {
        for (typed, isListed, expected) in [("Sum up", true, RemoteScheduleSaving.Found.unknown), ("Sum up the notes", true, nil),
                                            ("Sum up the notes", false, .missing)] {
            let host = Host(), old = schedule("Sum up")
            host.model.schedules.load()
            try await settle { host.schedules.count == 1 }
            host.list(host.schedules[0], [old])
            try await settle { host.model.schedules.list != nil }
            var changed = old
            changed.prompt = typed
            let saving = RemoteScheduleSaving(model: host.model, existing: old), sent = changed
            let save = Task { await saving.save(sent, settings: ["model": "b"], confirmed: false) }
            try await settle { host.saves.count == 1 }
            host.loseLine()
            _ = await save.value
            host.comeBack()
            let asked = host.schedules.count
            let look = Task { await saving.lookForLost() }
            try await settle { host.schedules.count > asked }
            for id in host.schedules[asked...] { host.list(id, [isListed ? changed : old]) }
            let found = await look.value
            XCTAssertEqual(found, expected ?? .saved(old.id.uuidString))
        }
    }

    private func schedule(_ prompt: String) -> ScheduledTask {
        ScheduledTask(name: "Notes", prompt: prompt, trigger: .once(Date(timeIntervalSince1970: 4_000_000_000)),
                      destination: ScheduleDestination(harness: .codex))
    }

    private func lostCreation(on host: Host, _ prompt: String, beside other: ScheduledTask) async throws -> RemoteScheduleSaving {
        host.model.schedules.load()
        try await settle { host.schedules.count == 1 }
        host.list(host.schedules[0], [other])
        let saving = RemoteScheduleSaving(model: host.model, existing: nil), sent = schedule(prompt)
        let first = Task { await saving.save(sent, settings: ["model": "a"], confirmed: false) }
        try await settle { host.saves.count == 1 }
        XCTAssertNil(host.saves[0].scheduleID)
        host.loseLine()
        let answer = await first.value
        XCTAssertEqual(answer.error, RemoteHostModel.notConnected)
        host.comeBack()
        return saving
    }

    func testAScheduleWhoseAnswerWasLostIsNotCreatedTwice() async throws {
        let host = Host(), text = "Read C:/Users/dana/notes and sum up", old = schedule(text), made = schedule(text)
        let saving = try await lostCreation(on: host, text, beside: old), again = schedule(text)
        let second = Task { await saving.save(again, settings: ["model": "a"], confirmed: false) }
        try await settle { host.schedules.count == 2 }
        host.list(host.schedules[1], [old, made]) { $0.replacingOccurrences(of: "C:/Users/dana/notes", with: "•••") }
        let answer = await second.value
        XCTAssertTrue(answer.ok)
        XCTAssertEqual(answer.scheduleId, made.id.uuidString)
        XCTAssertEqual(host.saves.count, 1)
    }

    func testAScheduleThatNeverArrivedIsCreated() async throws {
        let host = Host(), old = schedule("Sum up"), saving = try await lostCreation(on: host, "Sum up", beside: old)
        let again = schedule("Sum up")
        let second = Task { await saving.save(again, settings: ["model": "a"], confirmed: false) }
        try await settle { host.schedules.count == 2 }
        host.list(host.schedules[1], [old])
        try await settle { host.saves.count == 2 }
        XCTAssertNil(host.saves[1].scheduleID)
        var response = RemoteResponse(re: host.saves[1].id)
        response.scheduleId = "new"
        host.model.handle(.response(response))
        let answer = await second.value
        XCTAssertEqual(answer.scheduleId, "new")
    }

    func testAChangeAfterALostCreationChangesTheOneCreated() async throws {
        let host = Host(), old = schedule("Sum up"), made = schedule("Sum up")
        let saving = try await lostCreation(on: host, "Sum up", beside: old), changed = schedule("Sum up in two lines")
        let second = Task { await saving.save(changed, settings: ["model": "a"], confirmed: false) }
        try await settle { host.schedules.count == 2 }
        host.list(host.schedules[1], [old, made])
        try await settle { host.saves.count == 2 }
        XCTAssertEqual(host.saves[1].scheduleID, made.id.uuidString)
        host.loseLine()
        let answer = await second.value
        XCTAssertFalse(answer.ok)
        host.comeBack()
        let third = Task { await saving.save(changed, settings: ["model": "b"], confirmed: false) }
        try await settle { host.saves.count == 3 }
        XCTAssertEqual(host.saves[2].scheduleID, made.id.uuidString)
        host.model.handle(.response(RemoteResponse(re: host.saves[2].id)))
        let last = await third.value
        XCTAssertTrue(last.ok)
    }

    func testNothingIsCreatedWhileTheListCannotBeRead() async throws {
        let host = Host(), saving = try await lostCreation(on: host, "Sum up", beside: schedule("Else")), again = schedule("Sum up")
        host.loseLine()
        host.delivers = false
        let answer = await saving.save(again, settings: ["model": "a"], confirmed: false)
        XCTAssertEqual(answer.error, RemoteHostModel.notConnected)
        XCTAssertEqual(host.saves.count, 1)
    }

    func testADeletedScheduleIsSaidOnlyWhenTheHostNoLongerListsIt() async throws {
        let host = Host(), model = host.model, gone = RemoteError(.notFound)
        let schedule = ScheduleDraft(now: Date(), harness: .codex).schedule(projects: [], existing: nil, now: Date())
        let other = RemoteHostModel.message(for: gone, host: model.name), deleted = L10n.string("This scheduled task was deleted.")
        XCTAssertEqual(model.schedules.refusal(gone, of: schedule), other, "no list has come yet")
        for (count, isListed) in [(1, true), (2, false)] {
            model.schedules.load()
            try await settle { host.schedules.count == count }
            var list = RemoteResponse(re: host.schedules[count - 1])
            let listed = RemoteSchedule(id: schedule.id.uuidString, name: "Notes", when: "", enabled: true, harnessName: "Codex")
            list.schedules = isListed ? [listed] : []
            model.handle(.response(list))
            XCTAssertEqual(model.schedules.refusal(gone, of: schedule), isListed ? other : deleted)
            XCTAssertEqual(model.schedules.refusal(gone, of: nil), other)
        }
        XCTAssertEqual(model.schedules.refusal(RemoteError(.busy), of: schedule),
                       RemoteHostModel.message(for: RemoteError(.busy), host: model.name))
    }

    func testATitleThatWasNotTakenIsKeptForItsTask() async throws {
        let host = Host(), model = host.model
        try await settle { host.snapshots.count == 1 }
        var snapshot = RemoteResponse(re: host.snapshots[0])
        snapshot.taskActions = true
        model.handle(.response(snapshot))
        let session = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "C:/work", directoryHint: .isDirectory),
                                    runtimeExecutableURL: URL(filePath: "C:/bin/agent.exe"), title: "Notes")
        let actions = TaskActions(source: .remote(model), log: .shared, host: { nil }, windowHandle: { 0 })
        actions.rename(session, to: "Plan", in: model)
        try await settle { host.actions.count == 1 }
        host.loseLine()
        XCTAssertEqual(model.untakenTitles, [session.id: "Plan"])
        model.offerRename(session)
        XCTAssertEqual(model.renameTitle, "Plan")
        host.comeBack()
        try await settle { host.snapshots.count == 2 }
        snapshot.re = host.snapshots[1]
        model.handle(.response(snapshot))
        actions.rename(session, to: "The plan", in: model)
        try await settle { host.actions.count == 2 }
        model.handle(.response(RemoteResponse(re: host.actions[1])))
        XCTAssertTrue(model.untakenTitles.isEmpty)
        model.rename(session, to: "Our plan")
        try await settle { host.actions.count == 3 }
        XCTAssertEqual(model.untakenTitles, [session.id: "Our plan"])
        model.handle(.response(RemoteResponse(re: host.actions[2])))
        XCTAssertTrue(model.untakenTitles.isEmpty)
        model.offerRename(session)
        XCTAssertEqual(model.renameTitle, "Notes")
    }

    func testAKeptTitleGoesOnceTheListHasIt() async throws {
        let host = Host(), model = host.model, id = UUID()
        try await settle { host.snapshots.count == 1 }
        var snapshot = RemoteResponse(re: host.snapshots[0])
        model.handle(.response(snapshot))
        model.untakenTitles = [id: "Plan"]
        for (count, title) in [(2, "Notes"), (3, "Plan")] {
            host.loseLine()
            host.comeBack()
            try await settle { host.snapshots.count == count }
            snapshot.re = host.snapshots[count - 1]
            snapshot.tasks = [RemoteTask(id: id.uuidString, title: title, harness: "codex", harnessName: "Codex", projectId: nil,
                                         attention: .idle, unread: false, lastActivityAt: 1)]
            model.handle(.response(snapshot))
            XCTAssertEqual(model.untakenTitles[id], title == "Plan" ? nil : "Plan")
        }
    }

    func testAPressDuringAShortLossGoesOnceAfterTheReturn() async throws {
        let host = Host(), model = host.model
        try await settle { host.snapshots.count == 1 }
        model.handle(.response(RemoteResponse(re: host.snapshots[0])))
        host.loseLine()
        host.delivers = false
        XCTAssertTrue(model.comesBackSoon)
        for enabled in [true, false] { model.schedules.setEnabled("s", enabled) }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(host.switches, [])
        host.delivers = true
        host.comeBack()
        XCTAssertFalse(model.comesBackSoon)
        try await settle { host.switches.count == 2 }
        XCTAssertEqual(host.switches, [true, false], "in the order of the presses")
        XCTAssertNil(model.commandError)
    }

    func testAPressRightAfterTheReturnGoesBehindThoseThatWaited() async throws {
        let host = Host(), model = host.model, deliver = model.deliver
        try await settle { host.snapshots.count == 1 }
        model.handle(.response(RemoteResponse(re: host.snapshots[0])))
        model.deliver = { id, request in
            if case .setScheduledTaskEnabled(_, true) = request { try? await Task.sleep(for: .milliseconds(60)) }
            return await deliver(id, request)
        }
        host.loseLine()
        host.delivers = false
        for enabled in [true, false, true] { model.schedules.setEnabled("s", enabled) }
        host.delivers = true
        host.comeBack()
        model.schedules.setEnabled("s", false)
        try await settle { host.switches.count == 4 }
        XCTAssertEqual(host.switches, [true, false, true, false])
        model.schedules.setEnabled("s", true)
        try await settle { host.switches.count == 5 && model.heldRequestCount == 0 }
        XCTAssertEqual(host.switches.last, true)
        XCTAssertEqual(model.heldRequestCount, 0)
    }

    func testAPressDuringALongLossIsRefused() async throws {
        let host = Host(), model = host.model
        try await settle { host.snapshots.count == 1 }
        model.handle(.response(RemoteResponse(re: host.snapshots[0])))
        model.awayGrace = .milliseconds(20)
        host.loseLine()
        host.delivers = false
        model.schedules.setEnabled("s", true)
        XCTAssertNil(model.commandError)
        try await settle { model.commandError != nil }
        XCTAssertEqual(model.commandError, RemoteHostModel.message(for: RemoteHostModel.notConnected, host: model.name))
        XCTAssertFalse(model.comesBackSoon)
    }

    func testTheArchiveIsReadAgainOnlyWhenATaskWentOrCameBackFromIt() {
        let session = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "C:/work", directoryHint: .isDirectory),
                                    runtimeExecutableURL: URL(filePath: "C:/bin/agent.exe"), title: "Notes")
        let held = [ArchivedSessionRecord(session: session, archivedAt: Date(), isProviderArchived: false)]
        func mayChange(_ listed: Set<String>, from before: Set<String>) -> Bool {
            RemoteHostModel.mayChangeArchive(listed, from: before, archived: held)
        }
        XCTAssertFalse(mayChange(["a"], from: ["a"]))
        XCTAssertFalse(mayChange(["a", "b"], from: ["a"]), "a new task")
        XCTAssertTrue(mayChange(["b"], from: ["a", "b"]), "a task that went may be in the archive now")
        XCTAssertTrue(mayChange(["a", session.id.uuidString], from: ["a"]), "one that was restored")
        XCTAssertFalse(mayChange(["a", session.id.uuidString], from: ["a", session.id.uuidString]))
    }

    func testARefusedRestoreReadsTheArchiveAgain() async throws {
        let host = Host(), model = host.model
        try await settle { host.snapshots.count == 1 }
        var snapshot = RemoteResponse(re: host.snapshots[0])
        snapshot.taskActions = true
        model.handle(.response(snapshot))
        let session = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "C:/work", directoryHint: .isDirectory),
                                    runtimeExecutableURL: URL(filePath: "C:/bin/agent.exe"), title: "Notes")
        let record = ArchivedSessionRecord(session: session, archivedAt: Date(), isProviderArchived: false)
        model.archivedTasks = [record]
        let restore = Task { await model.restoreTask(record) }
        try await settle { host.actions.count == 1 }
        host.refuse(host.actions[0])
        try await settle { host.archives.count == 1 }
        var list = RemoteResponse(re: host.archives[0])
        list.archivedTasks = []
        model.handle(.response(list))
        await restore.value
        XCTAssertEqual(model.archivedTasks?.count, 0)
        XCTAssertNotNil(model.commandError, "the reason stays to be read")
        XCTAssertTrue(model.restoringArchived.isEmpty)
    }

    func testAProjectThatWentIsLeft() async throws {
        let host = Host(), form = form(host)
        func project(_ id: String) -> RemoteProject { RemoteProject(id: id, name: id, kind: .project, canCreateTask: true) }
        form.projectID = "B"
        form.dropUnavailableProject()
        XCTAssertEqual(form.projectID, "B", "no list has come yet")
        try await settle { host.snapshots.count == 1 }
        var list = RemoteResponse(re: host.snapshots[0])
        list.projects = [project("A"), project("B")]
        host.model.handle(.response(list))
        form.dropUnavailableProject()
        XCTAssertEqual(form.projectID, "B")
        for (left, expected) in [([project("A")], "A"), ([], nil)] {
            var changed = RemoteEvent(.tasksChanged)
            changed.projects = left
            host.model.handle(.event(changed))
            form.dropUnavailableProject()
            XCTAssertEqual(form.projectID, expected)
            XCTAssertEqual(form.draft.text, "Run the tests")
            XCTAssertEqual(form.draft.notice, NewTaskDraft.projectIsGone(now: expected))
        }
        XCTAssertTrue(form.isChat)
        form.projectID = RemoteTaskProjection.chatsProjectID
        form.dropUnavailableProject()
        XCTAssertEqual(form.projectID, RemoteTaskProjection.chatsProjectID)
        XCTAssertNil(form.draft.notice)
    }

    func testAnEnterIsForgottenWhenSomethingChangesTheReadFailsOrThePageIsLeft() async throws {
        for step in 0..<3 {
            let host = Host(), form = form(host)
            let read = Task { await form.readOptions() }
            try await settle { host.options.count == 1 }
            form.start()
            if step == 0 { form.draft.text = "Run them all" }
            if step == 1 { form.dropHeldStart() }
            if step == 2 { host.refuse(host.options[0]) } else { host.answer(host.options[0], []) }
            await read.value
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertFalse(form.isStarting)
            XCTAssertTrue(host.starts.isEmpty)
            XCTAssertFalse(form.draft.text.isEmpty)
            XCTAssertEqual(host.model.commandError != nil, step == 2)
        }
    }

    func testAStartHeldForItsChoicesGoesWithItsWordsWhileTheNextOnesAreWritten() async throws {
        let host = Host(), form = form(host)
        let read = Task { await form.readOptions() }
        try await settle { host.options.count == 1 }
        form.start()
        form.draft.text = "Run the tests and th"
        form.dropHeldStart(ifChanged: true)
        XCTAssertTrue(form.isStartHeld)
        host.answer(host.options[0], [])
        await read.value
        try await settle { host.starts.count == 1 }
        guard case let .createTask(start) = host.asked.last?.request else { return XCTFail("no start") }
        XCTAssertEqual(start.text, "Run the tests")
        XCTAssertEqual(form.draft.text, "Run the tests and th")
    }

    func testAStartPressedInAShortLossGoesOutOnceTheLineIsBack() async throws {
        for isReadBefore in [true, false] {
            let host = Host(), form = form(host), model = host.model
            try await settle { host.snapshots.count == 1 }
            model.handle(.response(RemoteResponse(re: host.snapshots[0])))
            XCTAssertTrue(model.looksConnected)
            let read = Task { await form.readOptions() }
            try await settle { host.options.count == 1 }
            host.answer(host.options[0], [])
            await read.value
            model.handle(.state(.waiting(retryAt: Date(), reason: "Closed")))
            if isReadBefore { await form.readOptions() }
            form.start()
            XCTAssertTrue(form.isStartHeld)
            if !isReadBefore { await form.readOptions() }
            form.dropHeldStart(ifChanged: true)
            XCTAssertTrue(form.isStartHeld)
            model.handle(.state(.connected(.relay, RemoteHandshakeReply(ok: true))))
            form.dropHeldStart(ifChanged: true)
            XCTAssertTrue(form.isStartHeld)
            let again = Task { await form.readOptions() }
            try await settle { host.options.count == 2 }
            host.answer(host.options[1], [])
            await again.value
            try await settle { host.starts.count == 1 }
        }
    }

    func testAStartPressedInALossThatLastsIsForgotten() async throws {
        let host = Host(), form = form(host), model = host.model
        try await settle { host.snapshots.count == 1 }
        model.handle(.response(RemoteResponse(re: host.snapshots[0])))
        model.handle(.state(.waiting(retryAt: Date(), reason: "Closed")))
        form.start()
        XCTAssertTrue(form.isStartHeld)
        try await settle { model.isBehind }
        XCTAssertFalse(form.isStartHeld)
        form.dropHeldStart(ifChanged: true)
        model.handle(.state(.connected(.relay, RemoteHandshakeReply(ok: true))))
        XCTAssertFalse(form.isStartHeld)
        XCTAssertEqual(form.draft.text, "Run the tests")
        XCTAssertTrue(host.starts.isEmpty)
    }

    func testAPickIsShownBeforeItsChoicesAreReadAndHoldsTheStart() async throws {
        let host = Host(), form = form(host)
        let read = Task { await form.readOptions() }
        try await settle { host.options.count == 1 }
        host.answer(host.options[0], [setting("model", "a", role: "model")])
        await read.value
        form.choose(.providerOption(id: "model", value: "b"))
        XCTAssertEqual(form.sessionOptions.model?.menu.model?.currentValue, "b")
        form.start()
        XCTAssertTrue(form.isStartHeld, "also before the read begins")
        XCTAssertFalse(form.isStarting)
    }

    func testPressesEndWhenRefusedAndAtTheLimit() async throws {
        let presses = RemotePresses(grace: .milliseconds(5), linger: .milliseconds(20), limit: .milliseconds(40))
        let refused = try XCTUnwrap(presses.begin("refused"))
        presses.answer("refused", refused, isTaken: false)
        XCTAssertFalse(presses.waits("refused"))
        let taken = try XCTUnwrap(presses.begin("taken"))
        presses.answer("taken", taken, isTaken: true)
        XCTAssertTrue(presses.waits("taken"))
        XCTAssertNotNil(presses.begin("silent"))
        try await settle { !presses.waits("taken") && !presses.waits("silent") }
        let seen = try XCTUnwrap(presses.begin("seen"))
        presses.drop("other")
        XCTAssertTrue(presses.waits("seen"))
        presses.drop("seen")
        XCTAssertFalse(presses.waits("seen"), "what it waited for has begun")
        presses.answer("seen", seen, isTaken: true)
        XCTAssertFalse(presses.waits("seen"))
    }

    func testAnAutoFixChangeWaitsUntilTheCardHasReadIt() async throws {
        let host = Host(), model = host.model
        try await settle { host.snapshots.count == 1 }
        var snapshot = RemoteResponse(re: host.snapshots[0])
        snapshot.taskRail = true
        model.handle(.response(snapshot))
        model.select(.task("A"))
        try await settle { host.rails.count == 1 }
        host.answerRail(host.rails[0], autoFix: false)
        try await settle { model.taskRailFacts["A"]?.autoFixOn == false }
        model.performRailAction("A", action: "setAutoFix", targetID: "true")
        try await settle { host.railActions.count == 1 }
        var changed = RemoteEvent(.taskRailChanged)
        changed.taskId = "A"
        model.handle(.event(changed))
        try await settle { host.rails.count == 2 }
        model.handle(.response(RemoteResponse(re: host.railActions[0])))
        try await Task.sleep(for: .milliseconds(30))
        host.answerRail(host.rails[1], autoFix: false)
        try await settle { host.rails.count == 3 }
        XCTAssertTrue(model.isRunningRailAction("setAutoFix", targetID: "true", in: "A"),
                      "the switch would show the old value and could be pressed")
        host.answerRail(host.rails[2], autoFix: true)
        try await settle { !model.isRunningRailAction("setAutoFix", targetID: "true", in: "A") }
        XCTAssertEqual(model.taskRailFacts["A"]?.autoFixOn, true)
    }

    func testACardThatGoesOnChangingHoldsAPressForOneReadingOnly() async throws {
        let host = Host(), model = host.model
        try await settle { host.snapshots.count == 1 }
        var snapshot = RemoteResponse(re: host.snapshots[0])
        snapshot.taskRail = true
        model.handle(.response(snapshot))
        model.select(.task("A"))
        try await settle { host.rails.count == 1 }
        host.answerRail(host.rails[0], autoFix: false)
        try await settle { model.taskRailFacts["A"]?.autoFixOn == false }
        var changed = RemoteEvent(.taskRailChanged)
        changed.taskId = "A"
        model.handle(.event(changed))
        try await settle { host.rails.count == 2 }
        model.performRailAction("A", action: "setAutoFix", targetID: "true")
        try await settle { host.railActions.count == 1 }
        model.handle(.response(RemoteResponse(re: host.railActions[0])))
        try await Task.sleep(for: .milliseconds(30))
        host.answerRail(host.rails[1], autoFix: false)
        try await settle { host.rails.count == 3 }
        model.handle(.event(changed))
        try await Task.sleep(for: .milliseconds(30))
        host.answerRail(host.rails[2], autoFix: true)
        try await settle { host.rails.count == 4 }
        try await settle { !model.isRunningRailAction("setAutoFix", targetID: "true", in: "A") }
        XCTAssertEqual(model.taskRailFacts["A"]?.autoFixOn, true, "the fourth reading has no answer yet")
        host.answerRail(host.rails[3], autoFix: true)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(host.rails.count, 4)
    }
}
