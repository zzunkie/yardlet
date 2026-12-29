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
            case .lower, .wait, .stop: XCTFail("nothing to wait for")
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

    private let long = (0..<400).map { "turn-\($0)" }

    func testAJumpMakesTheWantedRowFirstAndOnlyWhatTheViewNeeds() {
        let leap = ConversationLeap(to: 20, of: long.count, drawn: 390...399)
        XCTAssertFalse(leap.isNear)
        let window = Array(long.suffix(leap.turnCount))
        XCTAssertEqual(window.first, "turn-15")
        var opening = ConversationOpening()
        opening.begin(at: "turn-20", in: long)
        opening.follow(window, from: long)
        XCTAssertEqual(Array(opening.drawn(of: window)), ["turn-20"])
        var made = 1
        while made < 100 {
            let step = opening.next(in: window, on: .init(needsMoreBelow: made < 8))
            if step == .lower { XCTAssertTrue(opening.lower(in: window)) }
            if step == .draw { XCTAssertTrue(opening.widen(in: window)) }
            if step == .join { opening.join(in: window) }
            if step == .stop { break }
            made = opening.drawn(of: window).count
        }
        XCTAssertEqual(made, 13)
        XCTAssertEqual(Array(opening.drawn(of: window)), Array(long[15...27]))
        XCTAssertTrue(opening.isCut)
        XCTAssertFalse(opening.isUnderway)
    }

    func testRowsAboveAFoundRowAreThereAtOnce() {
        let window = Array(long[15...])
        var opening = ConversationOpening()
        opening.begin(at: "turn-20", in: window)
        XCTAssertTrue(opening.raise(in: window, by: 2))
        XCTAssertEqual(Array(opening.drawn(of: window)), Array(long[18...20]))
        XCTAssertTrue(opening.hidden(in: window).isEmpty)
        XCTAssertTrue(opening.raise(in: window, by: 9))
        XCTAssertEqual(Array(opening.drawn(of: window)), Array(long[15...20]))
        XCTAssertFalse(opening.isUnderway)
        XCTAssertFalse(opening.raise(in: window, by: 1))
        XCTAssertTrue(opening.isCut)
    }

    func testRowsBelowComeWhileThePageMovesAndTheOnesAboveWait() {
        var opening = ConversationOpening()
        opening.begin(at: "three", in: rows)
        XCTAssertEqual(opening.next(in: rows, on: .init(isStill: false, isPressed: true, needsMoreBelow: true)), .lower)
        XCTAssertEqual(opening.next(in: rows, on: .init(isStill: false)), .wait)
        XCTAssertEqual(opening.next(in: rows, on: .init(isSeen: false, needsMoreBelow: true)), .stop)
        XCTAssertTrue(opening.lower(in: rows))
        XCTAssertTrue(opening.isCut)
        XCTAssertTrue(opening.lower(in: rows))
        XCTAssertFalse(opening.isCut, "the last row is the end again")
        XCTAssertFalse(opening.lower(in: rows))
        XCTAssertEqual(Array(opening.drawn(of: rows)), ["three", "four", "five"])
        opening.finish()
        XCTAssertEqual(Array(opening.drawn(of: rows)), rows)
    }

    func testShortRowsBelowAJumpComeSeveralAtATime() {
        var added = 0, passes = 0, missing = 900.0
        while missing > 0 {
            let count = ConversationOpening.more(missing: missing, edgeRow: 60, added: added)
            added += count
            passes += 1
            missing -= Double(count) * 60
        }
        XCTAssertEqual(added, 15)
        XCTAssertEqual(passes, 5)
        XCTAssertEqual(ConversationOpening.more(missing: 100, edgeRow: 700, added: 8), 1)
        XCTAssertEqual(ConversationOpening.more(missing: 5000, edgeRow: 0, added: 28), 2)
    }

    func testTheLowerEdgeMovesSeveralRowsButNotPastTheEnd() {
        let rows = (0..<6).map { "\($0)" }
        var opening = ConversationOpening()
        opening.begin(at: "1", in: rows)
        XCTAssertTrue(opening.lower(in: rows, by: 2))
        XCTAssertEqual(opening.last, "3")
        XCTAssertTrue(opening.lower(in: rows, by: 9))
        XCTAssertFalse(opening.isCut)
    }

    func testDrawingTheRestAboveLeavesTheLowerEdge() {
        var opening = ConversationOpening()
        opening.begin(at: "three", in: rows)
        opening.finish()
        XCTAssertEqual(Array(opening.drawn(of: rows)), ["one", "two", "three"])
        opening.follow(rows + ["six"], from: rows)
        XCTAssertEqual(Array(opening.drawn(of: rows + ["six"])), ["one", "two", "three"])
        XCTAssertFalse(opening.isLost(in: rows))
        XCTAssertTrue(opening.isLost(in: ["six", "seven"]))
    }

    func testASecondJumpStartsAnew() {
        var opening = ConversationOpening()
        opening.begin(at: "two", in: rows)
        _ = opening.widen(in: rows)
        opening.begin(at: "four", in: rows)
        XCTAssertEqual(Array(opening.drawn(of: rows)), ["four"])
        XCTAssertTrue(opening.hidden(in: rows).isEmpty)
        opening.begin(at: "five", in: rows)
        XCTAssertFalse(opening.isCut)
    }

    func testAJumpBesideTheDrawnRowsKeepsThem() {
        XCTAssertTrue(ConversationLeap(to: 28, of: 400, drawn: 15...27).isNear)
        XCTAssertTrue(ConversationLeap(to: 12, of: 400, drawn: 15...27).isNear)
        XCTAssertEqual(ConversationLeap(to: 12, of: 400, drawn: 15...27).turnCount, 388)
        XCTAssertFalse(ConversationLeap(to: 31, of: 400, drawn: 15...27).isNear)
        XCTAssertFalse(ConversationLeap(to: 0, of: 400, drawn: nil).isNear)
        XCTAssertEqual(ConversationLeap(to: 0, of: 400, drawn: nil).turnCount, 400)
        var opening = ConversationOpening()
        opening.begin(at: "three", in: rows)
        opening.raise(to: "two", in: rows)
        XCTAssertEqual(Array(opening.drawn(of: rows)), ["two", "three"])
        XCTAssertTrue(opening.hidden(in: rows).isEmpty)
    }

    func testTheLowerEdgeFollowsATurnThatIsSplitOrPutTogether() {
        let whole = ["one", "two", "three"], parts = ["one", "two", "two#part1", "two#part2", "three"]
        var opening = ConversationOpening()
        opening.cut(after: "two", in: whole)
        opening.follow(parts, from: whole)
        XCTAssertEqual(opening.last, "two#part2")
        opening.follow(whole, from: parts)
        XCTAssertEqual(opening.last, "two")
        opening.cut(after: "two", in: parts)
        opening.follow(parts, from: parts)
        XCTAssertEqual(opening.last, "two", "the rest of the turn is not made yet")
    }

    func testTheMarksReachAStepPastTheLowerEdge() {
        XCTAssertEqual(ConversationOpening.marked(400, last: nil), 400)
        XCTAssertEqual(ConversationOpening.marked(385, last: 12), 23)
        XCTAssertEqual(ConversationOpening.marked(15, last: 12), 15)
    }

    func testTwoViewsAreKeptReadyBelow() {
        XCTAssertTrue(ConversationOpening.needsMoreBelow(0, of: 1_599, viewport: 800))
        XCTAssertFalse(ConversationOpening.needsMoreBelow(0, of: 1_600, viewport: 800))
        XCTAssertFalse(ConversationOpening.needsMoreBelow(0, of: 0, viewport: 40))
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
