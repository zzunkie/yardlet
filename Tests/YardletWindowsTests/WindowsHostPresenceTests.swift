import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsHostPresenceTests: XCTestCase {
    private typealias State = RemoteHostPresence.State

    @MainActor
    private final class Desk {
        let window = WindowActivity()
        var idle = 0.0
        var isAway = false
        var told: [State] = []

        func presence(interval: Duration = .seconds(60)) -> RemoteHostPresence {
            RemoteHostPresence(window: window, interval: interval, idleSeconds: { [unowned self] in idle },
                               isAway: { [unowned self] in isAway },
                               tell: { [unowned self] in told.append($0) })
        }
    }

    func testAPersonIsPresentWhileTheHostIsShownInTheFrontWindow() {
        let desk = Desk()
        let presence = desk.presence()
        presence.show(true)
        XCTAssertEqual(desk.told, [], "a window behind others tells the host nothing")
        desk.window.note(isActive: true)
        XCTAssertEqual(desk.told, [State(isPresent: true, isInFront: true)])
        desk.window.note(isActive: false)
        XCTAssertEqual(desk.told.last, State())
        desk.window.note(isActive: true)
        presence.show(false)
        XCTAssertEqual(desk.told.last, State())
        XCTAssertEqual(desk.told.count, 4)
        desk.window.note(isActive: false)
        desk.window.note(isActive: true)
        XCTAssertEqual(desk.told.count, 4, "a host that isn't shown hears nothing")
    }

    func testAnUntouchedComputerIsNotAPresentPerson() async throws {
        let desk = Desk()
        desk.window.note(isActive: true)
        let presence = desk.presence(interval: .milliseconds(20))
        presence.show(true)
        desk.idle = RemoteHostPresence.idleLimit
        try await settle { desk.told.last == State(isPresent: false, isInFront: true) }
        desk.idle = 1
        try await settle { desk.told.last == State(isPresent: true, isInFront: true) }
        presence.show(false)
        XCTAssertEqual(desk.told.last, State())
    }

    func testALockedComputerShowsNothing() async throws {
        let desk = Desk()
        desk.window.note(isActive: true)
        let presence = desk.presence(interval: .milliseconds(20))
        presence.show(true)
        desk.isAway = true
        try await settle { desk.told.last == State() }
        desk.isAway = false
        try await settle { desk.told.last == State(isPresent: true, isInFront: true) }
        presence.show(false)
    }

    func testAWindowTellsOnceThatItCannotBeSeen() {
        let window = WindowActivity(), id = UUID()
        var told: [Bool] = []
        window.follow(id) { told.append(window.isSeen) }
        window.note(isSeen: true)
        XCTAssertEqual(told, [], "a new window counts as seen")
        window.note(isSeen: false)
        window.note(isSeen: false)
        window.note(isSeen: true)
        XCTAssertEqual(told, [false, true])
        window.unfollow(id)
        window.note(isSeen: false)
        XCTAssertEqual(told, [false, true])
    }

    func testAWindowIsInViewOnlyWhileSeenAndSomebodyIsThere() {
        let window = WindowActivity(), id = UUID()
        var told: [Bool] = []
        window.follow(id) { told.append(window.isInView) }
        window.note(isAway: true)
        window.note(isAway: true)
        window.note(isSeen: false)
        window.note(isAway: false)
        window.note(isSeen: true)
        XCTAssertEqual(told, [false, false, false, true])
        window.isUncovered = { false }
        window.note(isAway: true)
        window.look()
        XCTAssertFalse(window.isCovered, "a locked PC says nothing about other windows")
    }

    func testAWindowNobodyLooksAtAnyMoreIsNotKeptAsCovered() {
        let window = WindowActivity(), id = UUID()
        var told: [Bool] = []
        window.follow(id) { told.append(window.isCovered) }
        window.isUncovered = { false }
        window.look()
        window.look()
        XCTAssertEqual(told, [true])
        window.stopLooking()
        window.stopLooking()
        XCTAssertEqual(told, [true, false])
    }

    func testATaskCountsAsShownOnlyInTheWindowInFrontThatShowsIt() {
        let model = RemoteHostModel(host: RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: []),
                                    clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        let own = UUID(), beside = UUID()
        model.select(.task("a"))
        model.showTask("b", in: beside)
        XCTAssertFalse(model.isShowingTaskInFront("b"))
        model.setPresence(true, front: true, for: beside, followsSelection: false)
        XCTAssertTrue(model.isShowingTaskInFront("b"))
        XCTAssertFalse(model.isShowingTaskInFront("a"), "the window that shows it is behind")
        model.setPresence(false, front: false, for: beside, followsSelection: false)
        model.setPresence(true, front: true, for: own)
        XCTAssertTrue(model.isShowingTaskInFront("a"))
        XCTAssertFalse(model.isShowingTaskInFront("b"))
    }

    func testTheTimeWithoutInputIsRead() {
        XCTAssertGreaterThanOrEqual(WindowsIdleTime.seconds, 0)
        XCTAssertLessThan(WindowsIdleTime.seconds, 60 * 60 * 24 * 50)
    }

    private func settle(_ done: () -> Bool) async throws {
        for _ in 0..<1_500 where !done() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(done())
    }
}
