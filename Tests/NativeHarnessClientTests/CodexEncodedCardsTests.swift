import Foundation
import XCTest
@testable import NativeHarnessClient

final class CodexEncodedCardsTests: XCTestCase {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [String] = []

        func encode(_ item: CodexPersistedTimelineItem) throws -> Data {
            lock.withLock { ids.append(item.id) }
            return try JSONEncoder().encode(item)
        }

        func take() -> [String] {
            lock.withLock {
                defer { ids = [] }
                return ids
            }
        }
    }

    private func card(_ index: Int, output: String = "done", turn: String = "turn") -> CodexPersistedTimelineItem {
        let raw: JSONValue = .object([
            "id": .string("command-\(index)"), "type": .string("commandExecution"), "command": .string("swift build"),
            "status": .string("completed"), "aggregatedOutput": .string(output)
        ])
        return CodexPersistedTimelineItem(
            turnID: turn, item: CodexTaskDecoder().item(from: raw, fallbackID: "command-\(index)", lifecycle: .completed))
    }

    private func read(_ file: Data) throws -> [CodexPersistedTimelineItem] {
        try JSONDecoder().decode([CodexPersistedTimelineItem].self, from: file)
    }

    func testOnlyChangedCardsAreEncodedAgain() throws {
        let counter = Counter()
        let encoded = CodexEncodedCards(encode: counter.encode)
        let task = UUID()
        var cards = (0..<4).map { card($0) }
        XCTAssertEqual(try read(encoded.file(of: cards, for: task)), cards)
        XCTAssertEqual(counter.take(), cards.map(\.id))

        cards[1] = card(1, output: "\"one\"\r\n한글, [two]")
        cards.append(card(4))
        cards.removeFirst()
        XCTAssertEqual(try read(encoded.file(of: cards, for: task)), cards)
        XCTAssertEqual(counter.take(), ["command-1", "command-4"])

        XCTAssertEqual(try read(encoded.file(of: cards, for: task)), cards)
        XCTAssertEqual(counter.take(), [])
    }

    func testCardsWithTheSameIDInTwoTurnsStayApart() throws {
        let counter = Counter()
        let encoded = CodexEncodedCards(encode: counter.encode)
        let task = UUID()
        let cards = [card(0, output: "first", turn: "one"), card(0, output: "second", turn: "two")]
        XCTAssertEqual(try read(encoded.file(of: cards, for: task)), cards)
        _ = counter.take()
        XCTAssertEqual(try read(encoded.file(of: cards, for: task)), cards)
        XCTAssertEqual(counter.take(), [])
    }

    func testATaskThatStoppedSavingIsLetGo() throws {
        let encoded = CodexEncodedCards(lifetime: 60)
        let start = Date(timeIntervalSince1970: 1_000)
        let first = UUID(), second = UUID()
        _ = try encoded.file(of: [card(0)], for: first, at: start)
        _ = try encoded.file(of: [card(0)], for: second, at: start.addingTimeInterval(30))
        XCTAssertEqual(encoded.taskCount, 2)
        _ = try encoded.file(of: [card(0)], for: second, at: start.addingTimeInterval(61))
        XCTAssertEqual(encoded.taskCount, 1)
        encoded.forget(second)
        XCTAssertEqual(encoded.taskCount, 0)
    }

    func testTheFileReadsBackAfterEachSave() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "YardletEncodedCards-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let repository = FileCodexTimelineItemRepository(directoryURL: folder)
        let task = UUID()
        var cards = (0..<3).map { card($0) }
        repository.save(cards, for: task)
        cards[2] = card(2, output: "changed")
        repository.save(cards, for: task)
        XCTAssertEqual(FileCodexTimelineItemRepository(directoryURL: folder).load(for: task), cards)
        repository.save([], for: task)
        XCTAssertEqual(repository.load(for: task), [])
        repository.remove(for: task)
        XCTAssertEqual(repository.load(for: task), [])
    }
}
