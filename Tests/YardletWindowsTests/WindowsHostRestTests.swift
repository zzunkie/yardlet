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
        var answersLighter = false
        var misnames = false

        init(sentFull: Bool? = nil) {
            var saved = RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: [])
            saved.fullConversation = sentFull
            model = RemoteHostModel(host: saved, clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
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
            var response = RemoteResponse(re: id)
            switch request {
            case .snapshot:
                asked.append("list")
                response.taskControls = true
                response.fullConversation = true
                response.tasks = ["a", "b", "c"].map {
                    RemoteTask(id: $0, title: $0, harness: "codex", harnessName: "Codex", projectId: nil, attention: .idle,
                               unread: false, lastActivityAt: 1)
                }
            case let .taskSettings(taskID, _, _):
                asked.append("settings \(taskID)")
            case let .subscribeTask(taskID, detail, marks):
                asked.append("\(detail) \(taskID)")
                sent.append("subscribe \(taskID)")
                have.append(marks)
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

    private func shown(_ taskID: String, in pane: UUID, turns: Int = 3) async throws -> Host {
        let host = Host()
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
        XCTAssertTrue(model.looksConnected)
        host.connect()
        XCTAssertEqual(model.listedConnection, .connected)
        try await settle { model.isListCurrent }
        model.handle(.state(.connecting))
        XCTAssertEqual(model.listedConnection, .connected, "a new line is no loss")
        model.handle(.state(.waiting(retryAt: Date(), reason: "Closed")))
        try await settle { model.isBehind }
        XCTAssertEqual(model.listedConnection, .reconnecting)
        XCTAssertFalse(model.looksConnected)
        model.handle(.state(.revoked))
        XCTAssertEqual(model.listedConnection, .offline)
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
        let host = try await shown("a", in: pane, turns: 30), model = host.model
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
