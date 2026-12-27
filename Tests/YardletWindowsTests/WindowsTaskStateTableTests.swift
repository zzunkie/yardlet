import Foundation
import Observation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsTaskStateTableTests: XCTestCase {
    private final class Count: @unchecked Sendable {
        var value = 0
    }

    private func changes(reading read: () -> Void, when change: () -> Void) -> Int {
        let count = Count()
        withObservationTracking(read) { count.value += 1 }
        change()
        return count.value
    }

    private func agent(_ id: String, _ state: TranscriptActivityState = .running) -> TranscriptEntry {
        TranscriptEntry(content: .activity(HarnessActivity(id: id, kind: "Task", title: "Look"), state: state))
    }

    func testAChangeOfOneTaskLeavesTheReadersOfAnotherAlone() {
        let table = TaskStateTable<Int>(), one = UUID(), other = UUID()
        table[one, default: 4] += 1
        XCTAssertEqual(table[one], 5)
        XCTAssertEqual(changes(reading: { _ = table[one] }, when: { table[other, default: 0] += 1 }), 0)
        XCTAssertEqual(changes(reading: { _ = table[one] }, when: { table[one] = 6 }), 1)
        XCTAssertEqual(changes(reading: { _ = table.dictionary }, when: { table.removeValue(forKey: other) }), 1)
    }

    func testAValueThatGoesTakesItsPlaceAlongAndItsReaderHearsOfTheNextOne() {
        let table = TaskStateTable<Int>(), ids = (0..<50).map { _ in UUID() }
        for id in ids { table[id] = 1 }
        XCTAssertEqual(table.cellCount, 50)
        XCTAssertEqual(changes(reading: { _ = table[ids[0]] }, when: { table.removeValue(forKey: ids[0]) }), 1)
        for id in ids { table.removeValue(forKey: id) }
        XCTAssertEqual(table.cellCount, 0)
        XCTAssertEqual(changes(reading: { _ = table[ids[0]] }, when: { table[ids[0]] = 2 }), 1)
        XCTAssertEqual(table[ids[0]], 2)
    }

    func testAnAnswerThatGrowsDoesNotWakeTheRail() {
        let cache = TranscriptTurnsCache(), id = UUID()
        let question = TranscriptEntry(content: .user(text: "Look into it")), call = agent("one")
        func publish(_ entries: [TranscriptEntry], kept: Int) -> Int {
            changes(reading: { _ = cache.railChanges[id] }) {
                cache.willPublish(TranscriptChange(dropped: 0, kept: kept), for: id)
                cache.transcriptChanged(id, to: entries)
            }
        }
        func answer(_ text: String) -> TranscriptEntry { TranscriptEntry(content: .assistant(text: text, isStreaming: true)) }
        XCTAssertEqual(publish([question, call], kept: 0), 1)
        var woken = 0
        for step in 1...20 {
            woken += publish([question, call, answer(String(repeating: "a", count: step))], kept: 2)
        }
        XCTAssertEqual(woken, 0)
        XCTAssertEqual(publish([question, agent("one", .completed), answer("a")], kept: 1), 1)
        XCTAssertEqual(publish([question, agent("one", .completed), answer("a"), agent("two")], kept: 3), 1)
        XCTAssertEqual(publish([question, answer("b")], kept: 1), 1)
        XCTAssertEqual(publish([question, answer("bc")], kept: 1), 0)
    }
}
