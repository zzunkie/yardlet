import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsHostRestTests: XCTestCase {
    @MainActor
    private final class Host {
        let model: RemoteHostModel
        var turns = 3
        var asked: [String] = []
        var sent: [String] = []
        var followed: [String] = []
        var texts: [Int: String] = [:]
        var have: [[String: String]?] = []
        var arrived: [[String]] = []
        var isAway = false
        var refuses = false
        var answersLighter = false
        var misnames = false
        var listed = ["a", "b", "c"]
        var answersPages = true
        var offers = false
        var attention = RemoteAttention.idle
        var summary: String?
        var keepsTerminals = false
        var opensTerminals = true
        var holdsFiles = false

        init(sentFull: Bool? = nil, cache: RemoteHostCache? = nil, offered: Bool? = nil) {
            var saved = RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: [])
            saved.fullConversation = sentFull
            (saved.taskFiles, saved.reviewReading, saved.tabControls) = (offered, offered, offered)
            model = RemoteHostModel(host: saved, clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil,
                                    cache: cache)
            model.deliver = { [weak self] id, request in await self?.take(id, request) ?? false }
            model.onConversationFollowed = { [weak self] taskID, isFollowed in
                self?.followed.append("\(isFollowed ? "taken" : "let go") \(taskID)")
            }
        }

        func connect() { model.handle(.state(.connected(.relay, RemoteHandshakeReply(ok: true)))) }

        func item(_ number: Int, _ text: String = "") -> RemoteItem {
            var item = RemoteItem(id: "i\(number)", turnId: "t\(number)", kind: .assistant)
            item.role = "answer"
            item.text = text
            return item
        }

        func pass(_ seconds: TimeInterval) { model.reviewConversations(now: SteadyTime.now + seconds) }

        private func take(_ id: String, _ request: RemoteRequest) -> Bool {
            guard !isAway else { return false }
            if refuses {
                model.handle(.response(.failure(id, RemoteError(.notAllowed))))
                return true
            }
            var response = RemoteResponse(re: id)
            switch request {
            case .snapshot:
                asked.append("list")
                response.taskControls = true
                response.fullConversation = true
                response.nextSteps = true
                (response.taskFiles, response.reviewReading) = (offers, offers)
                (response.browserTabs, response.tabControls) = (offers, offers)
                (response.terminals, response.terminalReattach) = (keepsTerminals, keepsTerminals)
                response.tasks = listed.map {
                    var task = RemoteTask(id: $0, title: $0, harness: "codex", harnessName: "Codex", projectId: nil,
                                          attention: attention, unread: false, lastActivityAt: 1)
                    task.pendingSummary = summary
                    return task
                }
            case let .taskSettings(taskID, _, _):
                asked.append("settings \(taskID)")
            case let .subscribeTask(taskID, detail, marks):
                asked.append("\(detail) \(taskID)")
                sent.append("subscribe \(taskID)")
                have.append(marks)
                guard answersPages else { return true }
                let page = (max(1, turns - 2)...turns).map { item($0, texts[$0] ?? "") }
                let lighter = answersLighter ? RemoteItemMark.lighter(page, have: marks) : nil
                response.items = lighter?.items ?? page
                response.order = lighter?.order
                if misnames, response.order != nil { response.order?[0] = "unknown" }
                arrived.append(response.items?.map(\.id) ?? [])
                response.cursor = "t:t\(max(1, turns - 2))"
                response.hasOlder = true
            case let .unsubscribeTask(taskID):
                sent.append("unsubscribe \(taskID)")
            case let .readFile(_, path, _):
                sent.append("file \(path)")
                guard !holdsFiles else { return true }
            case let .openTerminal(_, _, _, _, terminalID, _):
                sent.append("terminal \(terminalID ?? "new")")
                guard opensTerminals else { return true }
                response.ok = true
                response.terminalId = terminalID ?? "one"
            default:
                break
            }
            model.handle(.response(response))
            return true
        }
    }

    private func settle(_ done: () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done())
    }

    private func shown(_ taskID: String, in pane: UUID, turns: Int = 3, sentFull: Bool? = nil) async throws -> Host {
        let host = Host(sentFull: sentFull)
        host.turns = turns
        host.connect()
        host.model.setSight(true, for: pane, followsSelection: false)
        host.model.showTask(taskID, in: pane)
        try await settle { host.model.hasSnapshot && host.model.currentConversations.contains(taskID) }
        return host
    }

    func testALineInDoubtSaysThatWhatStandsHereIsOldUntilSomethingIsHeard() async throws {
        let host = Host(), model = host.model
        host.connect()
        try await settle { model.isListCurrent }
        XCTAssertFalse(model.isBehind)
        model.networkMoved()
        XCTAssertTrue(model.isConnected)
        try await settle { model.isBehind }
        model.handle(.response(RemoteResponse(re: "ping-1")))
        XCTAssertFalse(model.isBehind)

        model.handle(.state(.waiting(retryAt: Date(), reason: "Closed")))
        XCTAssertEqual(model.connection, .connecting, "a try that starts now is no host that cannot be reached")
        try await settle { model.isBehind }
        model.handle(.state(.waiting(retryAt: Date().addingTimeInterval(60), reason: "Closed")))
        model.handle(.state(.connecting))
        XCTAssertTrue(model.isBehind)
        host.connect()
        try await settle { model.isListCurrent }
        XCTAssertFalse(model.isBehind)
    }

    func testAShortLossLeavesTheListAsItWas() async throws {
        let host = Host(), model = host.model
        XCTAssertEqual(model.listedConnection, .offline)
        host.connect()
        try await settle { model.isListCurrent }
        XCTAssertEqual(model.listedConnection, .connected)
        model.handle(.state(.waiting(retryAt: Date(), reason: "Closed")))
        XCTAssertFalse(model.isConnected)
        XCTAssertEqual(model.listedConnection, .connected, "gone for a moment")
        XCTAssertEqual(model.shownConnection, .connected(.relay))
        XCTAssertTrue(model.looksConnected)
        host.connect()
        XCTAssertEqual(model.listedConnection, .connected)
        try await settle { model.isListCurrent }
        model.handle(.state(.connecting))
        XCTAssertEqual(model.listedConnection, .connected, "a new line is no loss")
        try await settle { model.isListCurrent && !model.isBehind }
        model.awayGrace = .milliseconds(400)
        model.handle(.state(.waiting(retryAt: Date().addingTimeInterval(5), reason: "Closed")))
        try await settle { model.isBehind }
        XCTAssertEqual(model.listedConnection, .connected, "the first try is still to come")
        XCTAssertEqual(RemoteConnectionText.line(model.shownConnection), L10n.string("Reconnecting…"))
        XCTAssertFalse(model.looksConnected)
        model.handle(.state(.connecting))
        try await settle { model.isLongAway }
        XCTAssertEqual(model.listedConnection, .offline)
        model.reconnectNow()
        XCTAssertEqual(model.listedConnection, .reconnecting)
        for _ in 0..<2 {
            model.handle(.state(.waiting(retryAt: Date().addingTimeInterval(60), reason: "No answer")))
            XCTAssertEqual(RemoteConnectionText.line(model.shownConnection), L10n.string("Reconnecting…"))
            model.handle(.state(.connecting))
            XCTAssertEqual(RemoteConnectionText.line(model.shownConnection), L10n.string("Reconnecting…"))
        }
        model.handle(.state(.revoked))
        XCTAssertEqual(model.listedConnection, .offline)
        XCTAssertEqual(model.shownConnection, .removed)
    }

    func testTheBrowserFollowsTheChosenTaskWhileNoWindowShowsAnother() {
        let own = UUID(), pane = UUID(), other = UUID(), model = Host().model
        model.setSight(false, for: own)
        model.select(.task("b"))
        XCTAssertEqual(model.browser.followedTaskID, "b")
        model.setSight(true, for: own)
        model.setSight(false, for: own)
        XCTAssertEqual(model.browser.followedTaskID, "b", "a window that is covered keeps its task's pages")
        model.showTask("c", in: pane)
        XCTAssertEqual(model.browser.followedTaskID, "c")
        model.showTask("a", in: other)
        XCTAssertEqual(model.browser.followedTaskID, "c", "a second pane leaves the followed task alone")
        model.hideTasks(in: other)
        model.hideTasks(in: pane)
        XCTAssertEqual(model.browser.followedTaskID, "b")
        model.select(.none)
        XCTAssertNil(model.browser.followedTaskID)
    }

    func testTheBrowserFollowsTheMainWindowAgainOnceTheOwnOneIsAway() async throws {
        let pane = UUID(), own = UUID()
        let host = try await shown("a", in: pane), model = host.model
        XCTAssertEqual(model.browser.followedTaskID, "a")
        model.select(.task("b"))
        model.setSight(true, for: own)
        XCTAssertEqual(model.browser.followedTaskID, "b", "the computer's own window comes first")
        model.showTask("c", in: pane)
        XCTAssertEqual(model.browser.followedTaskID, "b")
        model.setSight(false, for: own)
        XCTAssertEqual(model.browser.followedTaskID, "c")
        model.showTask("a", in: pane)
        XCTAssertEqual(model.browser.followedTaskID, "a")
        model.setSight(true, for: own)
        XCTAssertEqual(model.browser.followedTaskID, "b")
    }

    func testTheBrowserFollowsTheMainWindowOnceTheOwnOneHasNoTask() async throws {
        let pane = UUID(), second = UUID(), own = UUID()
        let host = try await shown("a", in: pane), model = host.model
        model.setSight(true, for: own)
        model.select(.task("b"))
        XCTAssertEqual(model.browser.followedTaskID, "b")
        model.select(.newTask)
        XCTAssertEqual(model.browser.followedTaskID, "a")
        model.select(.task("b"))
        XCTAssertEqual(model.browser.followedTaskID, "b")
        var event = RemoteEvent(.tasksChanged)
        event.removedTaskIds = ["b"]
        model.handle(.event(event))
        XCTAssertEqual(model.browser.followedTaskID, "a", "the task of the own window has gone")
        model.select(.task("b"))
        model.showTask("c", in: second)
        model.setPresence(true, front: true, for: second, followsSelection: false)
        model.setSight(false, for: own)
        XCTAssertEqual(model.browser.followedTaskID, "c", "the pane that has the keyboard")
    }

    func testARefusalStaysWithTheTaskItIsAboutWhileThatIsShown() async throws {
        let host = Host(), model = host.model, busy = RemoteError(.busy)
        host.connect()
        try await settle { model.isListCurrent }
        model.showTask("a", in: UUID())
        model.showTask("b", in: UUID())
        model.refuse(busy, of: "a")
        XCTAssertEqual(model.refusal(for: "a"), RemoteHostModel.message(for: busy, host: model.name))
        XCTAssertNil(model.refusal(for: "b"))
        XCTAssertNil(model.refusal(for: nil))
        model.dropRefusal(leaving: "b")
        XCTAssertNotNil(model.refusal(for: "a"), "another pane chose something else")
        model.refuse(busy, of: "b")
        XCTAssertNil(model.refusal(for: "a"))
        XCTAssertNotNil(model.refusal(for: "b"))
        model.dropRefusal(leaving: "b")
        XCTAssertNil(model.commandError)
        model.refuse(busy, of: "c")
        XCTAssertNotNil(model.refusal(for: "a"), "nobody shows that task")
        model.commandError = "Not about a task"
        XCTAssertEqual(model.refusal(for: "a"), model.refusal(for: "b"))
        model.dropRefusal(leaving: "a")
        XCTAssertNil(model.commandError)
    }

    func testTheOwnWindowSaysThatItsTaskHasGoneUnlessItWasPutAwayHere() async throws {
        let host = Host(), model = host.model
        let gone = L10n.format("This task is no longer on %@.", model.name)
        let none = L10n.format("Choose a task on %@, or start a new one.", model.name)
        XCTAssertEqual(model.nothingChosenLine, model.behindLine)
        host.connect()
        try await settle { model.isListCurrent }
        XCTAssertEqual(model.nothingChosenLine, none)
        func remove(_ taskID: String) {
            var event = RemoteEvent(.tasksChanged)
            event.removedTaskIds = [taskID]
            model.handle(.event(event))
        }
        model.select(.task("a"))
        remove("a")
        XCTAssertEqual(model.selection, .none)
        XCTAssertEqual(model.nothingChosenLine, gone)
        model.select(.task("b"))
        model.request(.archiveTask(taskID: "b"))
        remove("b")
        XCTAssertEqual(model.nothingChosenLine, none)
        host.listed = ["d"]
        model.select(.task("c"))
        model.handle(.state(.waiting(retryAt: Date(), reason: "Closed")))
        host.connect()
        try await settle { model.selection == .none }
        XCTAssertEqual(model.nothingChosenLine, gone)
    }

    func testATaskThatCameBackAfterItWasPutAwayHereIsMissedAgain() async throws {
        let host = Host(), model = host.model
        host.connect()
        try await settle { model.isListCurrent }
        var event = RemoteEvent(.tasksChanged)
        event.removedTaskIds = ["c"]
        model.select(.task("a"))
        model.request(.archiveTask(taskID: "c"))
        model.handle(.event(event))
        XCTAssertNil(model.task("c"))
        model.handle(.state(.waiting(retryAt: Date(), reason: "Closed")))
        host.connect()
        try await settle { model.isListCurrent }
        XCTAssertNotNil(model.task("c"), "it was restored on the other computer")
        model.select(.task("c"))
        model.handle(.event(event))
        XCTAssertEqual(model.selection, .none)
        XCTAssertTrue(model.hasLostTask)
    }

    func testAWaitThatBeganWhileTheLineWasDownIsAnnouncedOnce() async throws {
        let host = Host(), model = host.model
        var told: [String] = []
        model.onAttention = { event in told.append("\(event.taskId ?? "") \(event.state?.rawValue ?? "")") }
        func reconnect() async throws {
            model.handle(.state(.waiting(retryAt: Date(), reason: "Closed")))
            host.connect()
            try await settle { model.isListCurrent }
        }
        host.listed = ["a"]
        host.attention = .waiting
        host.connect()
        try await settle { model.isListCurrent }
        XCTAssertEqual(told, [], "what waited before the app started is only counted")
        try await reconnect()
        XCTAssertEqual(told, [], "it was told before the loss")
        host.attention = .idle
        try await reconnect()
        host.attention = .waiting
        try await reconnect()
        XCTAssertEqual(told, ["a waiting"])
        host.listed = ["a", "b"]
        try await reconnect()
        XCTAssertEqual(told, ["a waiting", "b waiting"])
        try await reconnect()
        XCTAssertEqual(told.count, 2)
        host.summary = "Run the tests"
        try await reconnect()
        XCTAssertEqual(told.count, 4, "they wait for something else now")
        try await reconnect()
        XCTAssertEqual(told.count, 4)
    }

    func testAPutAwayTaskIsTakenAsGoneAgainWhenItWasRefused() async throws {
        let host = Host(), model = host.model
        host.connect()
        try await settle { model.isListCurrent }
        model.select(.task("a"))
        host.refuses = true
        model.send(.archiveTask(taskID: "a"))
        try await settle { model.commandError != nil }
        host.refuses = false
        host.listed = ["b", "c"]
        model.handle(.state(.waiting(retryAt: Date(), reason: "Closed")))
        host.connect()
        try await settle { model.isListCurrent }
        XCTAssertTrue(model.hasLostTask)
    }

    func testAFileIsToldToBeReadOnlyWhenSomebodyAskedForItAndItTakesAWhile() async throws {
        let host = Host(), model = host.model
        defer { model.files.removeAll() }
        host.holdsFiles = true
        host.connect()
        try await settle { model.isListCurrent }
        let quiet = Task { await model.files.copy(taskID: "a", path: "notes/open.md") }
        try await settle { host.sent.contains("file notes/open.md") }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(model.files.reading, "the panel read it again")
        let asked = Task { await model.files.copy(taskID: "a", path: "notes/plan.md", isAsked: true) }
        try await settle { model.files.reading == "plan.md" }
        model.handle(.state(.waiting(retryAt: Date(), reason: "Closed")))
        _ = await (quiet.value, asked.value)
        XCTAssertNil(model.files.reading)
    }

    func testAShellSaysThatItConnectsOnlyOnceItTakesAWhile() async throws {
        let host = Host(), model = host.model
        host.keepsTerminals = true
        host.connect()
        try await settle { model.isListCurrent }
        let shell = RemoteTerminalHosting(stream: model.terminals.makeStream(taskID: "a"))
        host.opensTerminals = false
        shell.start()
        XCTAssertEqual(shell.statusMessage, L10n.string("Connecting…"), "a new shell says so at once")
        model.handle(.state(.waiting(retryAt: Date(), reason: "Closed")))
        XCTAssertEqual(shell.statusMessage, L10n.string("Connecting…"))
        host.opensTerminals = true
        host.connect()
        try await settle { shell.isReady }
        XCTAssertNil(shell.statusMessage)
        model.handle(.state(.waiting(retryAt: Date(), reason: "Closed")))
        XCTAssertFalse(shell.isReady)
        XCTAssertNil(shell.statusMessage, "gone for a moment")
        host.connect()
        try await settle { shell.isReady }
        XCTAssertEqual(host.sent.last { $0.hasPrefix("terminal") }, "terminal one")
        model.handle(.state(.waiting(retryAt: Date(), reason: "Closed")))
        try await settle { shell.statusMessage == L10n.string("Connecting…") }
    }

    func testAShortLossLeavesTheCountOfWaitingTasksAndItsNotifications() async throws {
        let host = Host(), model = host.model
        var withdrawn: [String] = []
        model.onWithdrawTaskNotification = { withdrawn.append($0) }
        model.awayGrace = .milliseconds(20)
        host.attention = .waiting
        host.connect()
        try await settle { model.attentionBadgeCount == 3 }
        model.handle(.state(.waiting(retryAt: Date(), reason: "Closed")))
        model.handle(.state(.connecting))
        XCTAssertEqual(model.attentionBadgeCount, 3, "gone for a moment")
        host.listed = ["a", "b"]
        host.connect()
        try await settle { model.isListCurrent }
        XCTAssertEqual(model.attentionBadgeCount, 2)
        XCTAssertEqual(withdrawn, ["c"])
        model.handle(.state(.waiting(retryAt: Date().addingTimeInterval(60), reason: "Closed")))
        XCTAssertEqual(model.attentionBadgeCount, 2)
        try await settle { model.attentionBadgeCount == 0 }
        XCTAssertTrue(model.isLongAway)
        XCTAssertEqual(withdrawn, ["c"], "a notification outlasts a loss of a minute")
        host.listed = ["a"]
        host.connect()
        try await settle { model.attentionBadgeCount == 1 }
        XCTAssertEqual(withdrawn, ["c", "b"])
        model.noticeGrace = .milliseconds(20)
        model.handle(.state(.waiting(retryAt: Date().addingTimeInterval(60), reason: "Closed")))
        try await settle { withdrawn == ["c", "b", "a"] }
        host.listed = ["a", "b"]
        host.connect()
        try await settle { model.attentionBadgeCount == 2 }
        model.handle(.state(.revoked))
        XCTAssertEqual(model.attentionBadgeCount, 0)
    }

    func testAnAnswerThatWasNotTakenIsNotKeptAsSent() async throws {
        let host = Host(), model = host.model, replies = CodexUnsentReplies.shared, reply = "Yes \(Foundation.UUID().uuidString)"
        host.connect()
        try await settle { model.isListCurrent }
        func isTaken() async -> Bool {
            await model.answerQuestion(reply, turnID: "t1", in: "a", whileWorking: false).value
        }
        let first = await isTaken()
        XCTAssertTrue(first)
        XCTAssertFalse(replies.replies.contains(reply))
        model.handle(.state(.waiting(retryAt: Date(), reason: "Closed")))
        XCTAssertNil(model.nextStepsWait, "gone for a moment")
        host.isAway = true
        let lost = await isTaken()
        XCTAssertFalse(lost)
        XCTAssertTrue(replies.replies.contains(reply))
        host.isAway = false
        host.connect()
        try await settle { model.isListCurrent }
        let again = await isTaken()
        XCTAssertTrue(again)
        XCTAssertFalse(replies.replies.contains(reply))
    }

    func testAComputerOutOfReachStaysSoWhileItIsTriedAgain() async throws {
        let host = Host(), model = host.model
        let later = Date().addingTimeInterval(60)
        model.handle(.state(.connecting))
        XCTAssertEqual(model.listedConnection, .reconnecting)
        for _ in 0..<2 {
            model.handle(.state(.waiting(retryAt: later, reason: "No answer")))
            XCTAssertEqual(model.listedConnection, .offline)
            model.handle(.state(.connecting))
            XCTAssertEqual(model.connection, .connecting)
            XCTAssertEqual(model.settledConnection, .unreachable(retryAt: nil))
            XCTAssertEqual(model.listedConnection, .offline)
            XCTAssertEqual(model.awayLine, L10n.format("Can't reach %@ right now.", model.name))
            XCTAssertEqual(model.nothingChosenLine, model.awayLine)
        }
        model.reconnectNow()
        XCTAssertEqual(model.settledConnection, .connecting, "a try somebody asked for is told")
        XCTAssertEqual(model.listedConnection, .reconnecting)
        model.handle(.state(.waiting(retryAt: later, reason: "No answer")))
        XCTAssertEqual(model.listedConnection, .offline)
        host.connect()
        try await settle { model.isListCurrent }
        XCTAssertFalse(model.isOutOfReach)
        XCTAssertEqual(model.listedConnection, .connected)
        model.handle(.state(.waiting(retryAt: later, reason: "Closed")))
        XCTAssertEqual(model.listedConnection, .connected, "gone for a moment")
        try await settle { model.isBehind }
        XCTAssertEqual(model.listedConnection, .connected, "gone for a few seconds")
        XCTAssertEqual(model.settledConnection, .connecting)
        host.connect()
        try await settle { model.isListCurrent }
        model.handle(.state(.waiting(retryAt: later, reason: "quitting")))
        XCTAssertTrue(model.isLongAway, "it said why it is away")
        XCTAssertEqual(model.listedConnection, .offline)
        model.stop()
        XCTAssertFalse(model.isOutOfReach)
    }

    func testATaskNoPaneShowsIsLetGoAfterAWhileAndTakenAgainAtOnce() async throws {
        let pane = UUID()
        let host = try await shown("a", in: pane, turns: 30), model = host.model
        let first = try XCTUnwrap(model.conversations["a"])
        XCTAssertFalse(first.prepend((21...27).map { host.item($0) }, cursor: "t:t21", hasOlder: true))
        model.showTask("b", in: pane)
        try await settle { model.currentConversations.contains("b") }
        host.sent = []
        host.pass(20)
        model.showTask("a", in: pane)
        model.showTask("b", in: pane)
        host.pass(20)
        XCTAssertEqual(host.followed, [], "a look at it starts the time again")
        host.pass(31)
        XCTAssertEqual(host.followed, ["let go a"])
        XCTAssertFalse(model.currentConversations.contains("a"))
        host.pass(90)
        XCTAssertEqual(host.followed, ["let go a"], "the task that is shown stays")
        XCTAssertTrue(model.conversations["a"] === first)

        host.turns = 31
        model.showTask("a", in: pane)
        XCTAssertEqual(first.presentation.turns.count, 10, "what was there is shown until the host answers")
        try await settle { model.currentConversations.contains("a") }
        XCTAssertEqual(host.sent, ["unsubscribe a", "subscribe a"])
        XCTAssertEqual(host.followed, ["let go a", "taken a"])
        XCTAssertEqual(first.presentation.turns.map(\.id), (21...31).map { "t\($0)" }, "older turns stay")
    }

    func testATaskTakenAgainTellsWhatItHasAndTakesOnlyWhatDiffers() async throws {
        let pane = UUID()
        let host = try await shown("a", in: pane, turns: 30, sentFull: true), model = host.model
        XCTAssertTrue(host.have.allSatisfy { $0 == nil }, "nothing is held at first")
        let conversation = try XCTUnwrap(model.conversations["a"])
        conversation.prepend((21...27).map { host.item($0) }, cursor: "t:t21", hasOlder: true)
        host.answersLighter = true
        func takeAgain() async throws {
            model.letGo("a")
            model.takeAgain("a")
            try await settle { model.currentConversations.contains("a") }
        }
        host.turns = 31
        host.texts = [30: "changed"]
        try await takeAgain()
        XCTAssertEqual(host.arrived.last, ["i30", "i31"])
        XCTAssertEqual(conversation.newestItems.map(\.id), ["i29", "i30", "i31"])
        XCTAssertEqual(conversation.newestItems.map(\.text), ["", "changed", ""])
        XCTAssertEqual(conversation.presentation.turns.map(\.id), (21...31).map { "t\($0)" }, "older turns stay")
        try await takeAgain()
        XCTAssertEqual(host.arrived.last, [])
        XCTAssertEqual(conversation.newestItems.map(\.text), ["", "changed", ""])

        host.misnames = true
        host.texts = [30: "changed again"]
        try await takeAgain()
        XCTAssertEqual(host.have.suffix(2).map { $0 == nil }, [false, true], "asked for whole when an item is missing")
        XCTAssertEqual(conversation.newestItems.map(\.text), ["", "changed again", ""])

        host.answersLighter = false
        host.texts = [31: "older host"]
        try await takeAgain()
        XCTAssertEqual(host.arrived.last, ["i29", "i30", "i31"])
        XCTAssertEqual(conversation.newestItems.map(\.text), ["", "", "older host"])
    }

    func testATaskBeyondTheKeptOnesOpensWithWhatWasThereAndTakesTheHostsAnswer() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-left-\(UUID().uuidString)")
        let host = Host(sentFull: true, cache: RemoteHostCache(folder: folder)), model = host.model, pane = UUID()
        host.listed = (1...8).map { "task \($0)" }
        host.texts = [3: "from before"]
        host.connect()
        for taskID in host.listed {
            model.showTask(taskID, in: pane)
            try await settle { model.currentConversations.contains(taskID) }
        }
        XCTAssertEqual(model.conversations.count, RemoteHostModel.keptSubscriptions)
        XCTAssertNil(model.conversations["task 1"])

        host.answersPages = false
        model.showTask("task 1", in: pane)
        let again = try XCTUnwrap(model.conversations["task 1"])
        XCTAssertTrue(again.isLoaded)
        XCTAssertEqual(again.newestItems.last?.text, "from before")
        XCTAssertTrue(again.hasOlder)
        XCTAssertFalse(model.currentConversations.contains("task 1"), "it isn't taken for the host's answer")
        try await settle { host.sent.last == "subscribe task 1" }
        XCTAssertEqual(host.have.last??.count, 3)

        host.answersPages = true
        host.texts = [3: "from now"]
        model.letGo("task 1")
        model.takeAgain("task 1")
        try await settle { model.currentConversations.contains("task 1") }
        XCTAssertEqual(again.newestItems.last?.text, "from now")
    }

    func testTheLinksOfTheLastTimeAreOfferedBeforeTheHostAnswers() async throws {
        let all = RemoteLinkOffers(files: true, changes: true, pages: true)
        let none = RemoteLinkOffers(files: false, changes: false, pages: false)
        let host = Host(), model = host.model
        XCTAssertEqual(model.linkOffers, none)
        host.offers = true
        host.connect()
        try await settle { model.isListCurrent }
        XCTAssertEqual(model.linkOffers, all)
        let encoded = try JSONEncoder().encode(model.host)
        XCTAssertEqual(RemoteLinkOffers(try JSONDecoder().decode(RemoteSavedHost.self, from: encoded)), all)

        let next = Host(offered: true)
        XCTAssertEqual(next.model.linkOffers, all)
        XCTAssertFalse(next.model.offersTaskFiles || next.model.offersReview, "only the links are drawn ahead")
        next.connect()
        try await settle { next.model.isListCurrent }
        XCTAssertEqual(next.model.linkOffers, none, "a host that no longer offers them")
        XCTAssertEqual(RemoteLinkOffers(next.model.host), none)
    }

    func testNextStepsAreShownButWaitWhileTheLineIsDown() async throws {
        let host = try await shown("a", in: UUID()), model = host.model
        let conversation = try XCTUnwrap(model.conversations["a"])
        func shows() -> [Bool] {
            [model.showsRetry(in: conversation, isEditing: false), model.showsNextSteps,
             model.offersRetry(in: conversation, isEditing: false), model.nextStepsWait == nil]
        }
        XCTAssertEqual(shows(), [true, true, true, true])
        model.handle(.state(.waiting(retryAt: Date().addingTimeInterval(5), reason: "Closed")))
        XCTAssertEqual(shows(), [true, true, true, true], "gone for a moment")
        try await settle { model.isBehind }
        XCTAssertEqual(shows(), [true, true, false, false])
        host.connect()
        XCTAssertNotNil(model.nextStepsWait, "the list still says what was so before the loss")
        try await settle { model.isListCurrent }
        XCTAssertEqual(shows(), [true, true, true, true])
        model.handle(.state(.revoked))
        XCTAssertEqual(shows(), [false, false, false, false])
    }

    func testWhatIsKeptOfTasksThatWereLeftIsBounded() {
        func page(_ taskID: String, _ bytes: Int) -> RemoteHostCache.Page {
            var item = RemoteItem(id: "i", turnId: "t", kind: .assistant)
            item.text = String(repeating: "a", count: bytes)
            return .init(taskID: taskID, items: [item], cursor: nil, hasOlder: false)
        }
        var left = RemoteLeftPages()
        for number in 1...20 { left.keep(page("small \(number)", 100)) }
        XCTAssertEqual(left.taskIDs, (9...20).map { "small \($0)" }, "the ones left last")
        left.keep(page("small 9", 200))
        XCTAssertEqual(left.taskIDs.count, 12)
        XCTAssertEqual(left.taskIDs.last, "small 9")
        for number in 1...8 {
            left.keep(page("large \(number)", 900 * 1024))
            XCTAssertLessThanOrEqual(left.bytes, RemoteLeftPages.maxBytes)
        }
        XCTAssertEqual(left.taskIDs, (5...8).map { "large \($0)" })
        left.keep(page("large 8", RemoteLeftPages.maxPageBytes))
        XCTAssertNil(left.take("large 8"), "an older page doesn't stand in for one that is too large")
        XCTAssertNotNil(left.take("large 7"))
        XCTAssertNil(left.take("large 7"))
        left.retain(["large 6"])
        XCTAssertEqual(left.taskIDs, ["large 6"])
    }

    func testTheShownConversationIsAskedForOnceAndBeforeTheList() async throws {
        let host = Host(sentFull: true), model = host.model
        model.showTask("a", in: UUID())
        host.connect()
        try await settle { host.asked.contains("settings a") }
        XCTAssertEqual(host.asked, ["full a", "list", "settings a"])

        host.asked = []
        model.handle(.state(.waiting(retryAt: Date(), reason: "")))
        host.connect()
        try await settle { model.isListCurrent }
        XCTAssertEqual(host.asked, ["full a", "settings a", "list"], "the settings no longer wait for the page")

        let unknown = Host()
        unknown.model.showTask("a", in: UUID())
        unknown.connect()
        try await settle { unknown.asked.contains("settings a") }
        XCTAssertEqual(unknown.asked, ["basic a", "list", "full a", "settings a"])
        XCTAssertEqual(unknown.model.host.fullConversation, true, "the next start knows it")
    }

    func testAWindowNobodyCanSeeLetsItsTaskGoUnlessAnotherShowsIt() async throws {
        let pane = UUID(), other = UUID()
        let host = try await shown("a", in: pane), model = host.model
        model.setSight(false, for: pane, followsSelection: false)
        host.pass(20)
        model.setSight(true, for: pane, followsSelection: false)
        model.setSight(false, for: pane, followsSelection: false)
        host.pass(20)
        XCTAssertEqual(host.followed, [])
        model.select(.task("a"))
        model.setSight(true, for: other)
        host.pass(60)
        XCTAssertEqual(host.followed, [], "the computer's own window shows it too")
        model.setCovered(true, for: other)
        host.pass(60)
        XCTAssertEqual(host.followed, ["let go a"])
        model.setCovered(false, for: other)
        XCTAssertEqual(host.followed, ["let go a", "taken a"])
        try await settle { model.currentConversations.contains("a") }
        model.setSight(false, for: other)
        host.pass(60)
        XCTAssertEqual(host.followed.last, "let go a", "a closed window's choice isn't shown")
    }

    func testAReconnectTakesOnlyWhatIsWantedThen() async throws {
        let pane = UUID()
        let host = try await shown("a", in: pane), model = host.model
        for taskID in ["b", "c"] {
            model.showTask(taskID, in: pane)
            try await settle { model.currentConversations.contains(taskID) }
        }
        model.handle(.state(.waiting(retryAt: Date(), reason: "")))
        host.sent = []
        host.connect()
        try await settle { model.currentConversations.contains("c") }
        XCTAssertEqual(host.sent, ["subscribe c"])
        XCTAssertEqual(host.followed, ["let go a", "let go b"])

        model.setSight(false, for: pane, followsSelection: false)
        host.pass(31)
        model.handle(.state(.waiting(retryAt: Date(), reason: "")))
        host.connect()
        try await settle { model.isListCurrent }
        model.setSight(true, for: pane, followsSelection: false)
        try await settle { model.currentConversations.contains("c") }
        XCTAssertEqual(host.sent, ["subscribe c", "unsubscribe c", "subscribe c"])
    }

    func testAWindowTellsWhenItCanBeSeenAgain() async throws {
        let window = WindowActivity()
        var isSeen = true, told: [Bool] = []
        let sight = WindowsSight(sees: { _ in isSeen }, mayBeUncovered: { _ in false })
        let watch = RemoteHostSight(window: window, handle: { 1 }, interval: .milliseconds(20), sight: sight,
                                    sees: { _ in isSeen }, tell: { told.append($0) })
        watch.show(true)
        XCTAssertEqual(told, [true])
        isSeen = false
        try await settle { told == [true, false] }
        sight.look()
        XCTAssertEqual(told, [true, false])
        isSeen = true
        sight.look()
        XCTAssertEqual(told, [true, false, true])
        window.note(isSeen: false)
        XCTAssertEqual(told.last, false)
        watch.show(false)
        window.note(isSeen: true)
        sight.look()
        XCTAssertEqual(told, [true, false, true, false])
    }
}
