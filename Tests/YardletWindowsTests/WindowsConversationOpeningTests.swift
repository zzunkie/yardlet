import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsConversationOpeningTests: XCTestCase {
    private let rows = ["one", "two", "three", "four", "five"]

    private func opened(_ rows: [String], filledBy count: Int = 1) -> ConversationOpening {
        var opening = ConversationOpening()
        opening.begin(with: rows)
        for _ in 1..<max(1, count) { _ = opening.widen(in: rows, joining: true) }
        return opening
    }

    func testItBeginsWithTheLastRow() {
        let opening = opened(rows)
        XCTAssertTrue(opening.isUnderway)
        XCTAssertEqual(Array(opening.drawn(of: rows)), ["five"])
        XCTAssertTrue(opening.hidden(in: rows).isEmpty)
    }

    func testAShortConversationIsDrawnWholeAtOnce() {
        XCTAssertFalse(opened(["one"]).isUnderway)
        XCTAssertFalse(opened([]).isUnderway)
        let opening = opened(rows, filledBy: 5)
        XCTAssertFalse(opening.isUnderway)
        XCTAssertEqual(Array(opening.drawn(of: rows)), rows)
        XCTAssertTrue(opening.hidden(in: rows).isEmpty)
    }

    func testOlderRowsComeOneByOneAndAreReachedTogether() {
        var opening = opened(rows, filledBy: 2), steps: [ConversationOpening.Step] = []
        while opening.isUnderway, steps.count < 20 {
            let step = opening.next(in: rows, on: .init())
            steps.append(step)
            switch step {
            case .draw: XCTAssertTrue(opening.widen(in: rows))
            case .join: opening.join(in: rows)
            case .wait, .stop: XCTFail("nothing to wait for")
            }
            if opening.isUnderway { XCTAssertEqual(opening.hidden(in: rows).last, "three") }
        }
        XCTAssertEqual(steps, [.draw, .draw, .draw, .join])
        XCTAssertEqual(Array(opening.drawn(of: rows)), rows)
    }

    func testNothingIsDrawnWhileNobodySeesItOrThePageMoves() {
        let opening = opened(rows)
        XCTAssertEqual(opening.next(in: rows, on: .init(isSeen: false)), .stop)
        XCTAssertEqual(opening.next(in: rows, on: .init(isStill: false)), .wait)
        XCTAssertEqual(ConversationOpening().next(in: rows, on: .init()), .stop)
    }

    func testAHeldButtonPutsOffOnlyTheJoining() {
        var opening = opened(rows)
        XCTAssertEqual(opening.next(in: rows, on: .init(isPressed: true)), .draw)
        while opening.widen(in: rows) {}
        XCTAssertEqual(opening.next(in: rows, on: .init(isPressed: true)), .wait)
        XCTAssertEqual(opening.next(in: rows, on: .init()), .join)
    }

    func testRowsJoinedEarlyLeaveTheRestToCome() {
        var opening = opened(rows)
        _ = opening.widen(in: rows)
        opening.join(in: rows)
        XCTAssertTrue(opening.isUnderway)
        XCTAssertTrue(opening.hidden(in: rows).isEmpty)
        _ = opening.widen(in: rows)
        XCTAssertEqual(Array(opening.hidden(in: rows)), ["three"])
    }

    func testANewTurnAndADroppedOneLeaveItsPlace() {
        var opening = opened(rows, filledBy: 2)
        _ = opening.widen(in: rows)
        let next = Array(rows.dropFirst()) + ["six"]
        opening.follow(next)
        XCTAssertEqual(Array(opening.drawn(of: next)), ["three", "four", "five", "six"])
        XCTAssertEqual(Array(opening.hidden(in: next)), ["three"])
    }

    func testATurnThatIsPutTogetherKeepsItsPlace() {
        var opening = opened(["one", "two", "two#part1", "two#part2"])
        opening.follow(["one", "two"])
        XCTAssertEqual(Array(opening.drawn(of: ["one", "two"])), ["two"])
        opening.follow(["one", "two", "two#part1"])
        XCTAssertEqual(Array(opening.drawn(of: ["one", "two", "two#part1"])), ["two", "two#part1"])
    }

    func testRowsThatAreGoneEndIt() {
        var opening = opened(rows)
        opening.follow(["six", "seven"])
        XCTAssertFalse(opening.isUnderway)
        XCTAssertEqual(Array(opening.drawn(of: ["six", "seven"])), ["six", "seven"])
    }

    func testAPageAndAHalfIsEnoughToBeginWith() {
        XCTAssertFalse(ConversationOpening.fills(399, of: 800))
        XCTAssertTrue(ConversationOpening.fills(400, of: 800))
        XCTAssertFalse(ConversationOpening.nearsTop(400, of: 800))
        XCTAssertTrue(ConversationOpening.nearsTop(199, of: 800))
    }

    func testTheLineTellsBothTimes() {
        let began = ContinuousClock.now
        var times = ConversationOpeningTimes(began: began)
        times.first = times.mark(turns: 2, at: began.advanced(by: .milliseconds(63)))
        let last = times.mark(turns: 10, at: began.advanced(by: .milliseconds(1214)))
        XCTAssertEqual(times.line(last: last),
                       "conversation drawn: last answer after 63 ms with 2 turns, all after 1214 ms with 10 turns")
        XCTAssertEqual(times.line(last: last, isLeft: true),
                       "conversation drawn: last answer after 63 ms with 2 turns, left after 1214 ms with 10 turns")
        times.isKept = true
        XCTAssertTrue(times.line(last: last).hasSuffix("with 10 turns, kept"))
    }
}
