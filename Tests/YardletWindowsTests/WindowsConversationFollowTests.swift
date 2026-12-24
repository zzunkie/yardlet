import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsConversationFollowTests: XCTestCase {
    private final class Pane {}

    private final class Started {
        var tasks: [(id: UUID, work: Task<Void, Never>)] = []
        var running: [UUID] { tasks.filter { !$0.work.isCancelled }.map(\.id) }
    }

    private func follows(_ started: Started) -> ConversationFollows {
        ConversationFollows { id in
            let work = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
            started.tasks.append((id, work))
            return [work]
        }
    }

    func testPanesThatShowOneTaskFollowItOnce() {
        let started = Started(), follows = follows(started), task = UUID(), first = Pane(), second = Pane()
        follows.enter(task, isAttached: false, from: first)
        follows.enter(task, isAttached: false, from: second)
        follows.enter(task, isAttached: false, from: second)
        XCTAssertEqual(started.tasks.count, 1)

        follows.leave(task, from: second)
        XCTAssertEqual(started.running, [task])
        follows.leave(task, from: second)
        XCTAssertEqual(started.running, [task], "A pane that left twice doesn't end it for the other")
        follows.leave(task, from: first)
        XCTAssertEqual(started.running, [])
    }

    func testATaskIsReadAgainEachTimeItOpens() {
        let started = Started(), follows = follows(started), task = UUID(), other = UUID(), pane = Pane()
        follows.enter(task, isAttached: false, from: pane)
        follows.leave(task, from: pane)
        follows.enter(other, isAttached: false, from: pane)
        follows.leave(other, from: pane)
        follows.enter(task, isAttached: false, from: pane)
        XCTAssertEqual(started.tasks.map(\.id), [task, other, task])
        XCTAssertEqual(started.running, [task])
        follows.leave(task, from: pane)
    }

    func testAProcessThatStartsOrEndsReadsItOnceForAllPanes() {
        let started = Started(), follows = follows(started), task = UUID(), first = Pane(), second = Pane()
        for pane in [first, second] { follows.enter(task, isAttached: false, from: pane) }
        for pane in [first, second] { follows.enter(task, isAttached: true, from: pane) }
        XCTAssertEqual(started.tasks.count, 2)
        XCTAssertEqual(started.running, [task])
        follows.leave(task, from: first)
        XCTAssertEqual(started.running, [task])
        follows.leave(task, from: second)
        XCTAssertEqual(started.running, [])
    }
}
