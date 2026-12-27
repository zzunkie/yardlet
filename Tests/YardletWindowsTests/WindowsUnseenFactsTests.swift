import Observation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsUnseenFactsTests: XCTestCase {
    @Observable
    final class Processor {
        var percent = 0
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    func testARowReadsNothingWhileNobodySeesItAndOnceWhenItIsSeenAgain() async {
        let processor = Processor()
        var changes: [Bool] = []
        let facts = UnseenFacts(0) { processor.percent }
        facts.onChange = { changes.append($0) }
        facts.follow()
        processor.percent = 5
        await settle()
        XCTAssertEqual(facts.value, 5)
        XCTAssertEqual(facts.reads, 2)

        facts.setPaused(true)
        for percent in 6...30 {
            processor.percent = percent
            await settle()
        }
        XCTAssertEqual(facts.reads, 2)
        XCTAssertEqual(facts.value, 5)
        facts.setPaused(false)
        XCTAssertEqual(facts.value, 30)
        XCTAssertEqual(facts.reads, 3)
        XCTAssertEqual(changes, [true, true])

        facts.setPaused(true)
        facts.setPaused(false)
        XCTAssertEqual(facts.reads, 3)
        processor.percent = 31
        await settle()
        XCTAssertEqual(facts.value, 31)
    }
}
