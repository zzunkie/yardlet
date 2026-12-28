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
        XCTAssertGreaterThan(ContinuousClock.now - firstAt, .milliseconds(900))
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
        XCTAssertGreaterThan(ContinuousClock.now - firstAt, .milliseconds(1_800))
        XCTAssertEqual(second.tasks?.map(\.title), ["Three"])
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
