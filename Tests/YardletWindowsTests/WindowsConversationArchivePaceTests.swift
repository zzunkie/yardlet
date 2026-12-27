import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsConversationArchivePaceTests: XCTestCase {
    private final class CountedStore: ConversationArchiveStore, @unchecked Sendable {
        private let base = SQLiteConversationArchiveStore(inMemory: true)
        private let lock = NSLock()
        private var count = 0

        var writes: Int { lock.withLock { count } }

        func syncItems(taskID: UUID, items: [ConversationArchiveRecordInput], anchorKey: String?, droppedFromHead: Int,
                       isFullSnapshot: Bool, timestamp: Date) async throws -> ConversationArchiveSyncResult {
            lock.withLock { count += 1 }
            return try await base.syncItems(taskID: taskID, items: items, anchorKey: anchorKey, droppedFromHead: droppedFromHead,
                                            isFullSnapshot: isFullSnapshot, timestamp: timestamp)
        }

        func enrollTask(_ identity: ConversationArchiveTaskIdentity) async throws { try await base.enrollTask(identity) }
        func isTaskEnrolled(_ taskID: UUID) async throws -> Bool { try await base.isTaskEnrolled(taskID) }
        func recordRevision(taskID: UUID, revision: ConversationArchiveRevision, timestamp: Date,
                            rewoundToKey: String?) async throws {
            try await base.recordRevision(taskID: taskID, revision: revision, timestamp: timestamp, rewoundToKey: rewoundToKey)
        }
        func deleteTask(_ taskID: UUID) async throws { try await base.deleteTask(taskID) }
        func loadItems(for taskID: UUID, limit: Int?, afterSequence: Int64?) async throws -> [ConversationArchiveItem] {
            try await base.loadItems(for: taskID, limit: limit, afterSequence: afterSequence)
        }
        func loadLog(for taskID: UUID) async throws -> [ConversationArchiveItem] { try await base.loadLog(for: taskID) }
        func taskMetadata(for taskID: UUID) async throws -> ConversationArchiveTaskMetadata? {
            try await base.taskMetadata(for: taskID)
        }
        func search(_ query: ConversationArchiveSearchQuery) async throws -> [ConversationArchiveSearchHit] {
            try await base.search(query)
        }
        func flush() { base.flush() }
        func flushed() async { await base.flushed() }
    }

    private func identity(_ id: UUID) -> ConversationArchiveTaskIdentity {
        ConversationArchiveTaskIdentity(taskID: id, harness: HarnessKind.claudeCode.rawValue, enrolledReason: .started)
    }

    private func tool(_ index: Int) -> TranscriptEntry {
        TranscriptEntry(content: .activity(HarnessActivity(id: "tool-\(index)", kind: "Bash", title: "step\(index)"),
                                           state: .completed))
    }

    func testFinishedToolsOfARunningTurnAreWrittenTogether() async throws {
        let store = CountedStore(), id = UUID()
        let coordinator = ConversationArchiveCoordinator(store: store, streamingDebounce: .seconds(60),
                                                         workingDebounce: .seconds(60))
        coordinator.enroll(identity(id))
        var entries: [TranscriptEntry] = []
        for index in 0..<200 {
            entries.append(tool(index))
            coordinator.syncTranscript(entries, change: TranscriptChange(dropped: 0, kept: index), for: id, isWorking: true)
        }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(store.writes, 0)
        coordinator.turnEnded(id)
        let written = try await coordinator.loadItems(for: id)
        XCTAssertEqual(written.count, 200)
        XCTAssertEqual(store.writes, 1)
        coordinator.syncTranscript(entries + [tool(200)], change: TranscriptChange(dropped: 0, kept: 200), for: id)
        let last = try await coordinator.search(ConversationArchiveSearchQuery(query: "step200", scope: .task(id)))
        XCTAssertEqual(last.count, 1)
        XCTAssertEqual(store.writes, 2)
    }

    func testASearchFindsWhatWaitsWhileTheTurnRuns() async throws {
        let store = CountedStore(), id = UUID()
        let coordinator = ConversationArchiveCoordinator(store: store, workingDebounce: .seconds(60))
        coordinator.enroll(identity(id))
        coordinator.syncTranscript([tool(7)], change: nil, for: id, isWorking: true)
        let found = try await coordinator.search(ConversationArchiveSearchQuery(query: "step7", scope: .task(id)))
        XCTAssertEqual(found.count, 1)
    }

    func testOnlySomeTasksStayInMemoryAndADroppedOneIsReadAgain() async throws {
        let store = SQLiteConversationArchiveStore(inMemory: true), most = SQLiteConversationArchiveStore.mostStates
        let ids = (0..<(most + 8)).map { _ in UUID() }
        func write(_ indices: Range<Int>, to id: UUID) async throws -> ConversationArchiveSyncResult {
            let records = ConversationArchiveProjection.records(from: indices.map(tool))
            return try await store.syncItems(taskID: id, items: records, anchorKey: nil, droppedFromHead: 0,
                                             isFullSnapshot: false, timestamp: Date())
        }
        for id in ids {
            try await store.enrollTask(identity(id))
            _ = try await write(0..<2, to: id)
        }
        XCTAssertEqual(store.heldStates, most)
        let added = try await write(2..<3, to: ids[0])
        XCTAssertEqual(added.insertedCount, 1)
        XCTAssertEqual(store.heldStates, most)
        let kept = try await store.loadItems(for: ids[0])
        XCTAssertEqual(kept.count, 3)
        await store.release(ids[0])
        XCTAssertEqual(store.heldStates, most - 1)
        let isEnrolled = try await store.isTaskEnrolled(ids[0])
        XCTAssertTrue(isEnrolled)
    }

    func testAnAnswerIsFoundByAllItsWordsOnceItIsFinal() async throws {
        let store = SQLiteConversationArchiveStore(inMemory: true), id = UUID(), answer = UUID(), other = UUID()
        try await store.enrollTask(identity(id))
        func write(_ key: UUID, _ text: String, isStreaming: Bool) async throws {
            let entry = TranscriptEntry(id: key, content: .assistant(text: text, isStreaming: isStreaming))
            _ = try await store.syncItems(taskID: id, items: [ConversationArchiveProjection.record(from: entry)], anchorKey: nil,
                                          droppedFromHead: 0, isFullSnapshot: false, timestamp: Date())
        }
        func finds(_ words: String) async throws -> Int {
            try await store.search(ConversationArchiveSearchQuery(query: words, scope: .task(id))).count
        }
        try await write(answer, "alpha", isStreaming: true)
        try await write(answer, "alpha 외주 계약", isStreaming: true)
        let whileWritten = try await finds("계약")
        XCTAssertEqual(whileWritten, 0)
        try await write(answer, "alpha 외주 계약 omega", isStreaming: false)
        try await write(other, "sigma", isStreaming: true)
        try await write(other, "sigma 견적서", isStreaming: true)
        try await write(other, "sigma 견적서", isStreaming: false)
        for words in ["alpha", "외주", "계약", "omega", "견적서"] {
            let count = try await finds(words)
            XCTAssertEqual(count, 1, words)
        }
    }

    func testAnAnswerCutOffIsFoundByAllItsWords() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("archive-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SQLiteConversationArchiveStore(databaseURL: folder.appendingPathComponent("archive.sqlite"))
        let archived = UUID(), quit = UUID()
        for id in [archived, quit] {
            try await store.enrollTask(identity(id))
            let key = UUID()
            for text in ["alpha", "alpha 외주 계약"] {
                let entry = TranscriptEntry(id: key, content: .assistant(text: text, isStreaming: true))
                _ = try await store.syncItems(taskID: id, items: [ConversationArchiveProjection.record(from: entry)], anchorKey: nil,
                                              droppedFromHead: 0, isFullSnapshot: false, timestamp: Date())
            }
        }
        await store.release(archived)
        await store.close()
        for id in [archived, quit] {
            for words in ["alpha", "외주", "계약"] {
                let count = try await store.search(ConversationArchiveSearchQuery(query: words, scope: .task(id))).count
                XCTAssertEqual(count, 1, words)
            }
        }
        await store.close()
    }
}
