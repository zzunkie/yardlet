import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsConversationFollowTests: XCTestCase {
    private final class Pane {}
    private let folder = URL(filePath: #"C:\work"#)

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

    func testAConversationRestsAtItsEndUntilTheReaderLeavesIt() {
        var rest = ConversationEndRest()
        rest.scrolls(to: 1_000, of: 1_000)
        rest.stands(at: 1_000, of: 1_400, byReader: false)
        XCTAssertTrue(rest.isResting, "Content that grew later doesn't leave the end")
        rest.stands(at: 1_380, of: 1_400, byReader: true)
        XCTAssertTrue(rest.isResting)
        rest.stands(at: 900, of: 1_400, byReader: true)
        XCTAssertFalse(rest.isResting)
        rest.stands(at: 900, of: 1_800, byReader: false)
        XCTAssertFalse(rest.isResting, "Growth below a reader higher up doesn't move them")
        rest.stands(at: 1_790, of: 1_800, byReader: true)
        XCTAssertTrue(rest.isResting)
        rest.scrolls(to: 200, of: 1_800)
        XCTAssertFalse(rest.isResting, "A turn that was asked for is higher up")
        rest.scrolls(to: 1_800, of: 1_800)
        XCTAssertTrue(rest.isResting)
    }

    func testPanesThatShowOneTaskFollowItOnce() {
        let started = Started(), follows = follows(started), task = UUID(), first = Pane(), second = Pane()
        follows.enter(task, .init(isAttached: false, folder: folder), from: first)
        follows.enter(task, .init(isAttached: false, folder: folder), from: second)
        follows.enter(task, .init(isAttached: false, folder: folder), from: second)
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
        follows.enter(task, .init(isAttached: false, folder: folder), from: pane)
        follows.leave(task, from: pane)
        follows.enter(other, .init(isAttached: false, folder: folder), from: pane)
        follows.leave(other, from: pane)
        follows.enter(task, .init(isAttached: false, folder: folder), from: pane)
        XCTAssertEqual(started.tasks.map(\.id), [task, other, task])
        XCTAssertEqual(started.running, [task])
        follows.leave(task, from: pane)
    }

    func testATaskThatMovesToAnotherFolderIsReadThere() {
        let started = Started(), follows = follows(started), task = UUID(), first = Pane(), second = Pane()
        for pane in [first, second] { follows.enter(task, .init(isAttached: false, folder: folder), from: pane) }
        let moved = folder.appending(path: "moved")
        for pane in [first, second] { follows.enter(task, .init(isAttached: false, folder: moved), from: pane) }
        XCTAssertEqual(started.tasks.count, 2)
        XCTAssertEqual(started.running, [task])
        for pane in [first, second] { follows.leave(task, from: pane) }
        XCTAssertEqual(started.running, [])
    }

    func testATaskThatGoesOnWithAnotherAccountOrProgramIsFollowedAgain() {
        let started = Started(), follows = follows(started), task = UUID(), pane = Pane()
        var state = ConversationFollows.State(isAttached: false, folder: folder)
        follows.enter(task, state, from: pane)
        state.connection = ProviderConnection(id: "other", name: "other", harness: .claudeCode, providerID: nil, homePath: nil,
                                              credentialSelector: nil)
        follows.enter(task, state, from: pane)
        follows.enter(task, state, from: pane)
        XCTAssertEqual(started.tasks.count, 2)
        state.program = URL(filePath: #"C:\other\claude.exe"#)
        follows.enter(task, state, from: pane)
        XCTAssertEqual(started.tasks.count, 3)
        XCTAssertEqual(started.running, [task])
        follows.leave(task, from: pane)
        XCTAssertEqual(started.running, [])
    }

    func testAProcessThatStartsOrEndsReadsItOnceForAllPanes() {
        let started = Started(), follows = follows(started), task = UUID(), first = Pane(), second = Pane()
        for pane in [first, second] { follows.enter(task, .init(isAttached: false, folder: folder), from: pane) }
        for pane in [first, second] { follows.enter(task, .init(isAttached: true, folder: folder), from: pane) }
        XCTAssertEqual(started.tasks.count, 2)
        XCTAssertEqual(started.running, [task])
        follows.leave(task, from: first)
        XCTAssertEqual(started.running, [task])
        follows.leave(task, from: second)
        XCTAssertEqual(started.running, [])
    }
}
