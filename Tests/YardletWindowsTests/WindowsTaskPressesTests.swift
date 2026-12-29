import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsTaskPressesTests: XCTestCase {
    private let id = UUID()

    private func presses(sign: Int = 40, end: Int = 40, stops: Int = 60, patience: Int = 5_000) -> TaskPresses {
        TaskPresses(pace: .init(beforeSign: .milliseconds(sign), afterEnd: .milliseconds(end),
                                stopTurnsOff: .milliseconds(stops), stopPatience: .milliseconds(patience)))
    }

    private func wait(_ isTrue: () -> Bool) async throws -> Bool {
        for _ in 0..<300 {
            if isTrue() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return isTrue()
    }

    func testAQuickAnswerShowsNoSign() async throws {
        let presses = presses(sign: 80)
        let end = presses.begin(id)
        XCTAssertTrue(presses.holds(id))
        XCTAssertTrue(presses.signs.isEmpty)
        end()
        XCTAssertFalse(presses.holds(id))
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(presses.signs.isEmpty)
    }

    func testASlowOneIsShownUntilAWhileAfterItsEnd() async throws {
        let presses = presses()
        let end = presses.begin(id)
        let isShown = try await wait { presses.signs == [id] }
        XCTAssertTrue(isShown)
        end()
        XCTAssertFalse(presses.holds(id))
        XCTAssertEqual(presses.signs, [id])
        let isGone = try await wait { presses.signs.isEmpty }
        XCTAssertTrue(isGone)
    }

    func testTheSignStaysWhileAnotherGoesOnAndAnEndCountsOnce() async throws {
        let presses = presses()
        let first = presses.begin(id), second = presses.begin(id)
        let isShown = try await wait { presses.signs == [id] }
        XCTAssertTrue(isShown)
        first()
        first()
        XCTAssertTrue(presses.holds(id))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(presses.signs, [id])
        second()
        let isGone = try await wait { presses.signs.isEmpty }
        XCTAssertTrue(isGone)
    }

    func testSeveralEndEachOnItsOwn() {
        let presses = presses(), other = UUID()
        let end = presses.begin([id, other, id])
        end(id)
        XCTAssertFalse(presses.holds(id))
        XCTAssertTrue(presses.holds(other))
        end(other)
        XCTAssertFalse(presses.holds(other))
    }

    func testAStopIsAskedOnceAndEndsWithItsTurn() throws {
        let presses = presses()
        let stop = try XCTUnwrap(presses.beginStop(id))
        XCTAssertNil(presses.beginStop(id))
        XCTAssertTrue(presses.isStopping(id))
        presses.endStop(id, stop, stillRuns: false)
        XCTAssertFalse(presses.isStopping(id))
        XCTAssertNotNil(presses.beginStop(id))
    }

    func testTheNextTurnCanBeStoppedAtOnce() throws {
        let presses = presses()
        let stop = try XCTUnwrap(presses.beginStop(id))
        presses.endStop(id, stop, stillRuns: true)
        presses.turnEnded(id)
        XCTAssertFalse(presses.isStopping(id))
        XCTAssertNotNil(presses.beginStop(id))
        presses.endStop(id, stop, stillRuns: false)
        XCTAssertTrue(presses.isStopping(id))
    }

    func testAStopThatWasTakenGivesTheTurnAMoment() async throws {
        let presses = presses()
        let stop = try XCTUnwrap(presses.beginStop(id))
        presses.endStop(id, stop, stillRuns: true)
        XCTAssertTrue(presses.isStopping(id))
        let isOver = try await wait { !presses.isStopping(id) }
        XCTAssertTrue(isOver)
    }

    func testAStopNobodyAnswersCanBePressedAgainAndAnOldEndLeavesTheNewOne() async throws {
        let presses = presses(patience: 60)
        let old = try XCTUnwrap(presses.beginStop(id))
        let isOver = try await wait { !presses.isStopping(id) }
        XCTAssertTrue(isOver)
        XCTAssertNotNil(presses.beginStop(id))
        presses.endStop(id, old, stillRuns: false)
        XCTAssertTrue(presses.isStopping(id))
    }
}
