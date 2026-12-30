import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsKeptRowsTests: XCTestCase {
    func testAPageLeftForAWhileLetsItsRowsGoOnce() async {
        let (passed, pass) = AsyncStream<Void>.makeStream()
        let rows = KeptRows { for await _ in passed { return } }
        let gone = expectation(description: "let go")
        rows.leave { gone.fulfill() }
        pass.yield()
        await fulfillment(of: [gone], timeout: 30)
    }

    func testAPageThatCameBackKeepsItsRows() async {
        let ended = expectation(description: "the wait has ended")
        let rows = KeptRows {
            while !Task.isCancelled { await Task.yield() }
            ended.fulfill()
        }
        var letGo = 0
        rows.leave { letGo += 1 }
        rows.comeBack()
        await fulfillment(of: [ended], timeout: 30)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(letGo, 0)
    }

    func testOnlyProjectionsNobodyUsedOrShowsAreLetGo() {
        let left = UUID(), shown = UUID(), recent = UUID(), start = ContinuousClock.now
        var kept = KeptProjections<Int>(limit: 3)
        _ = kept.take(left, at: start) { 1 }
        _ = kept.take(shown, at: start) { 2 }
        _ = kept.take(recent, at: start) { 3 }
        kept.note(recent, at: start + .seconds(500))
        kept.letGo(unusedFor: .seconds(600), at: start + .seconds(600)) { $0 == shown }
        XCTAssertEqual(kept.ids, [shown, recent])
        XCTAssertEqual(kept.take(left, at: start + .seconds(601)) { 4 }, 4)
        XCTAssertEqual(kept.take(recent, at: start + .seconds(602)) { 5 }, 3)
    }

    func testTheProjectionUsedLongestAgoMakesRoom() {
        let first = UUID(), second = UUID(), third = UUID(), now = ContinuousClock.now
        var kept = KeptProjections<Int>(limit: 2)
        _ = kept.take(first, at: now) { 1 }
        _ = kept.take(second, at: now) { 2 }
        XCTAssertEqual(kept.take(first, at: now) { 9 }, 1)
        _ = kept.take(third, at: now) { 3 }
        XCTAssertEqual(kept.ids, [first, third])
    }
}
