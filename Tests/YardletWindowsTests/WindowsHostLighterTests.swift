import Foundation
import XCTest
@testable import YardletRemote

final class WindowsHostLighterTests: XCTestCase {
    private func item(_ number: Int, turn: Int = 1, _ text: String = "") -> RemoteItem {
        var item = RemoteItem(id: "i\(number)", turnId: "t\(turn)", kind: .assistant)
        item.text = text
        return item
    }

    func testTheFirstChangeGoesAtOnceWithItsBurstAndTheNextOnesTogether() async throws {
        let line = try await HostLine { $0.conversationInterval = .seconds(1) }
        let device = try await line.device()
        await line.bridge.say([item(1)], in: "A")
        await line.send(.subscribeTask(taskID: "A"), id: "page", on: device)
        try await line.answered("page", on: device)
        let began = ContinuousClock.now
        await line.bridge.say(each: (2...6).map { count in (1...count).map { item($0) } }, in: "A")
        let first = try await line.event(.conversation, on: device)
        let firstAt = ContinuousClock.now
        XCTAssertLessThan(firstAt - began, .milliseconds(900))
        XCTAssertEqual(first.changes?.compactMap(\.item?.id), (2...6).map { "i\($0)" }, "a burst is one event")

        for count in 7...9 {
            await line.bridge.say((1...count).map { item($0) }, in: "A")
            try await Task.sleep(for: .milliseconds(150))
        }
        let second = try await line.event(.conversation, after: first.seq ?? 0, on: device)
        XCTAssertGreaterThan(ContinuousClock.now - began, .milliseconds(950))
        XCTAssertEqual(second.changes?.compactMap(\.item?.id), ["i7", "i8", "i9"])
        let reads = await line.bridge.reads
        XCTAssertEqual(reads, 3, "the page, the first change and the rest")
    }

    func testTheTaskListsFirstChangeDoesNotWaitForTheWholeInterval() async throws {
        let line = try await HostLine { $0.tasksInterval = .seconds(2) }
        let device = try await line.device()
        await line.send(.snapshot, id: "list", on: device)
        try await line.answered("list", on: device)
        try await Task.sleep(for: .seconds(2))
        let began = ContinuousClock.now
        await line.bridge.rename(to: "One")
        await line.bridge.rename(to: "Two")
        let first = try await line.event(.tasksChanged, on: device)
        let firstAt = ContinuousClock.now
        XCTAssertLessThan(firstAt - began, .milliseconds(1_800))
        XCTAssertEqual(first.tasks?.map(\.title), ["Two"])
        await line.bridge.rename(to: "Three")
        let second = try await line.event(.tasksChanged, after: first.seq ?? 0, on: device)
        XCTAssertGreaterThan(ContinuousClock.now - began, .milliseconds(1_950))
        XCTAssertEqual(second.tasks?.map(\.title), ["Three"])
    }

    func testTheNewTaskAndTheWayOfWaitingMessagesAreToldWhenTheyChange() {
        var old = RemoteSnapshot(projects: [], tasks: [])
        old.followUp = .steer
        XCTAssertNil(RemoteServer.taskChanges(from: old, to: old).tasks)
        var new = old
        new.newTask = RemoteNewTask(harness: "codex", harnessName: "Codex")
        XCTAssertEqual(RemoteServer.taskChanges(from: old, to: new).tasks?.newTask?.harness, "codex")
        XCTAssertNil(RemoteServer.taskChanges(from: old, to: new).tasks?.followUp)
        XCTAssertNil(RemoteServer.taskChanges(from: new, to: old).tasks, "one that went is not told")
        var other = new
        other.followUp = .queue
        let told = RemoteServer.taskChanges(from: new, to: other).tasks
        XCTAssertEqual(told?.followUp, .queue)
        XCTAssertNil(told?.newTask)
        XCTAssertNil(told?.projects)
    }

    func testAMarkIsTheSameOnEveryComputerAndDiffersWithAnyField() throws {
        var item = RemoteItem(id: "i:1", turnId: "t1", kind: .assistant)
        item.text = "\"ä/ß\"\n🙂"
        item.startedAt = 1_792_158_000_000
        item.startedTaskId = "T2"
        item.optionTitles = ["b": "B", "B": "b", "a10": "x", "a9": "y"]
        item.streaming = true
        item.limit = RemoteLimit(status: "allowed", usedFraction: 0.62)
        item.images = [RemoteImagePreview(data: Data([255, 254, 253, 0]))]
        XCTAssertEqual(RemoteItemMark.mark(of: item), "RMaVbdOC00pWY34M")
        let read = try JSONDecoder().decode(RemoteItem.self, from: Data(RemoteJSON.string(item).utf8))
        XCTAssertEqual(RemoteItemMark.mark(of: read), "RMaVbdOC00pWY34M", "what a client holds has the host's mark")
        var marks: Set<String?> = [RemoteItemMark.mark(of: item)]
        for change: (inout RemoteItem) -> Void in [
            { $0.text = "other" }, { $0.streaming = nil }, { $0.truncated = true }, { $0.images = nil }, { $0.turnId = "t2" },
            { $0.body = RemoteConversationBody() }, { $0.optionTitles?["b"] = "C" }, { $0.limit?.usedFraction = 0.63 }
        ] {
            var other = item
            change(&other)
            XCTAssertTrue(marks.insert(RemoteItemMark.mark(of: other)).inserted)
        }
    }

    func testAClientThatTellsWhatItHasGetsOnlyWhatDiffers() async throws {
        let line = try await HostLine { $0.conversationInterval = .milliseconds(10) }
        let device = try await line.device()
        let old = (1...4).map { item($0, turn: $0, "words \($0)") }
        await line.bridge.say(old, in: "A")
        func page(_ id: String, have: [String: String]?) async throws -> RemoteResponse {
            await line.send(.subscribeTask(taskID: "A", have: have), id: id, on: device)
            return try await line.answered(id, on: device)
        }
        let first = try await page("first", have: nil)
        XCTAssertEqual(first.items, old)
        XCTAssertNil(first.order)
        let held = RemoteHeldItems(first.items ?? [])
        let marks = try XCTUnwrap(held.marks())
        await line.send(.unsubscribeTask(taskID: "A"), id: "leave", on: device)
        try await line.answered("leave", on: device)

        let new = [old[1], item(3, turn: 3, "other words"), old[3], item(5, turn: 5, "new")]
        await line.bridge.say(new, in: "A")
        let second = try await page("second", have: marks)
        XCTAssertEqual(second.items?.map(\.id), ["i3", "i5"])
        XCTAssertEqual(second.order, ["i2", "i3", "i4", "i5"])
        XCTAssertEqual(held.page(second.items ?? [], order: second.order), new)

        await line.bridge.say(new + [item(6, turn: 6, "later")], in: "A")
        let event = try await line.event(.conversation, on: device)
        XCTAssertEqual(event.changes?.map(\.item?.id), ["i6"], "events go on from the whole page")
        XCTAssertEqual(event.changes?.first?.after, "i5")

        let wrong = try await page("wrong", have: marks.mapValues { _ in "wrong" })
        XCTAssertEqual(wrong.items?.count, 5)
        XCTAssertNil(wrong.order)
        let many = Dictionary(uniqueKeysWithValues: (0..<RemoteProtocol.maxHeldItems).map { ("x\($0)", "") })
        let tooMany = try await page("many", have: marks.merging(many) { mark, _ in mark })
        XCTAssertEqual(tooMany.items?.count, 5)
        XCTAssertNil(tooMany.order)
    }

    func testAnAnswerThatDoesNotFitIsNotShown() {
        let held = RemoteHeldItems([item(1), item(2)])
        XCTAssertEqual(held.page([item(2, "new")], order: ["i1", "i2"]), [item(1), item(2, "new")])
        XCTAssertNil(held.page([], order: ["i1", "i3"]))
        XCTAssertNil(held.page([], order: ["i1", "i1"]))
        XCTAssertNil(held.page([item(4)], order: ["i1"]))
        XCTAssertNil(RemoteItemMark.lighter([item(1), item(1, "twice")], have: held.marks()))
        XCTAssertNil(RemoteHeldItems([]).marks())
    }

    func testAReadThatIsStillUnderWayIsNotOvertaken() {
        let now = ContinuousClock.now, interval = Duration.milliseconds(200)
        var pace = RemoteSendPace()
        XCTAssertEqual(pace.wait(interval, at: now), .zero)
        pace.begin()
        XCTAssertEqual(pace.wait(interval, at: now + .seconds(5)), interval)
        pace.end(at: now + .seconds(5))
        XCTAssertEqual(pace.wait(interval, at: now + .seconds(5) + .milliseconds(50)), .milliseconds(150))
        XCTAssertEqual(pace.wait(interval, at: now + .seconds(6)), .zero)
        XCTAssertEqual(pace.wait(interval, at: now), interval, "a clock read earlier never waits longer")
    }
}
