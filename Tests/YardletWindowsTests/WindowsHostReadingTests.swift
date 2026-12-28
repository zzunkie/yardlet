import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsHostReadingTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 0)

    private func task(_ id: String, unread: Bool = true, at activity: Int64 = 1) -> RemoteTask {
        RemoteTask(id: id, title: id, harness: "codex", harnessName: "Codex", projectId: nil, attention: unread ? .unread : .idle,
                   unread: unread, lastActivityAt: activity)
    }

    func testATaskIsAskedForOnceEachTimeItTurnsUnread() {
        var marks = RemoteReadMarks(isQuick: true, now: start)
        marks.listed(task("a"), before: task("a", unread: false, at: 0))
        XCTAssertEqual(marks.unseen, ["a"])
        marks.ask(task("a"))
        XCTAssertEqual(marks.unseen, [])
        marks.listed(task("a"), before: task("a"))
        XCTAssertEqual(marks.unseen, [], "the list says it again before the mark arrived")
        marks.listed(task("a", at: 2), before: task("a"))
        XCTAssertEqual(marks.unseen, ["a"], "another turn ended meanwhile")
        XCTAssertEqual(marks.waiting, [])
        marks.listed(task("a", unread: false, at: 2), before: task("a", at: 2))
        XCTAssertEqual(marks.unseen, [])
    }

    func testATaskMarkedUnreadByHandStaysUnread() {
        var marks = RemoteReadMarks(now: start)
        marks.listed(task("a", at: 5), before: task("a", unread: false, at: 5))
        XCTAssertEqual(marks.unseen, [])
        marks.listed(task("b", at: 5), before: nil)
        XCTAssertEqual(marks.unseen, ["b"], "a first list tells what came while away")
    }

    func testAnOlderHostGetsAFewMarksAndThenOneAtATime() {
        let tasks = (0..<30).map { task("\($0)") }
        var marks = RemoteReadMarks(now: start), host = RemoteRateLimiter(now: start)
        for task in tasks { marks.ask(task) }
        var now = start, sent: [String] = [], first = 0
        steps: for _ in 0..<200 {
            switch marks.next(in: tasks, now: now) {
            case let .send(mark):
                XCTAssertTrue(host.admit(isCommand: true, now: now))
                sent.append(mark.taskID)
                marks.answered(.settled, now: now)
            case let .wait(seconds):
                if first == 0 { first = sent.count }
                now += seconds
            case .done:
                break steps
            }
        }
        XCTAssertEqual(sent, tasks.map(\.id))
        XCTAssertEqual(first, 4, "the rest of the burst is the person's")
    }

    func testARefusedOrLostMarkIsSentAgainAndAnOutdatedOneIsNot() {
        var marks = RemoteReadMarks(isQuick: true, now: start)
        let first = task("a"), second = task("b")
        marks.ask(first)
        marks.ask(second)
        XCTAssertEqual(marks.next(in: [first, second], now: start), .send(.init(first)))
        marks.answered(.refusedForNow, now: start)
        guard case .wait = marks.next(in: [first, second], now: start) else { return XCTFail("It asks again at once") }
        let later = start.addingTimeInterval(10)
        XCTAssertEqual(marks.next(in: [first, second], now: later), .send(.init(first)))
        marks.answered(.lost, now: later)
        XCTAssertEqual(marks.next(in: [first, second], now: later), .send(.init(first)))
        marks.answered(.settled, now: later)
        XCTAssertEqual(marks.next(in: [first, task("b", at: 9)], now: later), .done, "a newer result isn't read by an older mark")
    }

    func testAPlaceOverTheTaskHidesItAndARevealIsCounted() {
        let model = RemoteHostModel(host: RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: []),
                                    clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        let own = UUID(), beside = UUID()
        model.select(.task("a"))
        model.setPresence(true, front: true, for: own)
        XCTAssertTrue(model.isShowingTaskInFront("a"))
        model.setCovered(true, for: own)
        XCTAssertFalse(model.isShowingTaskInFront("a"))
        XCTAssertTrue(model.isShowingTask("a"))
        model.setPresence(false, front: true, for: own)
        XCTAssertFalse(model.isShowingTaskInFront("a"), "it stays covered when the person rests")
        model.reveal("a")
        XCTAssertEqual(model.reveals, 1, "the same task still asks its window to show it")
        model.setCovered(false, for: own)
        XCTAssertTrue(model.isShowingTaskInFront("a"))

        model.showTask("b", in: beside)
        model.setPresence(true, front: true, for: beside, followsSelection: false)
        model.setCovered(true, for: beside)
        XCTAssertFalse(model.isShowingTaskInFront("b"))
        XCTAssertTrue(model.isShowingTaskInFront("a"))
    }
}
