import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsTranscriptReadingTests: XCTestCase {
    private final class Saved: TranscriptRepository, @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [UUID: [TranscriptEntry]] = [:]
        private var read: [UUID] = []

        var reads: [UUID] { lock.withLock { read } }

        func load(for sessionID: UUID) -> [TranscriptEntry] {
            lock.withLock {
                read.append(sessionID)
                return entries[sessionID] ?? []
            }
        }

        func save(_ entries: [TranscriptEntry], for sessionID: UUID) {
            lock.withLock { self.entries[sessionID] = entries }
        }

        func remove(for sessionID: UUID) {
            lock.withLock { entries[sessionID] = nil }
        }
    }

    private func table(reading writer: TranscriptSnapshotWriter) -> TranscriptBuilderTable {
        let table = TranscriptBuilderTable()
        table.readNow = { [weak table] id in
            table?.fill(id, with: writer.restoreNow(id) { _, saved in
                (saved.isEmpty ? nil : TranscriptBuilder(entries: saved), nil)
            })
        }
        return table
    }

    func testAnUnreadTranscriptIsReadBeforeAnythingIsAddedToIt() {
        let saved = Saved(), id = UUID(), other = UUID(), new = UUID()
        let first = TranscriptEntry(content: .user(text: "Earlier"))
        saved.save([first], for: id)
        let table = table(reading: TranscriptSnapshotWriter(repository: saved))
        table.expect([id, other])

        var builder = table.removeValue(forKey: id) ?? TranscriptBuilder()
        builder.appendUser("Now", images: [])
        table[id] = builder
        XCTAssertEqual(table[id]?.entries.map(\.content), [.user(text: "Earlier"), .user(text: "Now")])
        XCTAssertEqual(saved.reads, [id], "read once, and only the one that is needed")

        XCTAssertNil(table[new])
        XCTAssertTrue(table.isUnread(other))
        XCTAssertEqual(saved.reads, [id], "a new task has nothing to read")
    }

    func testALateReadDoesNotReplaceWhatHasBeenReadOrDeleted() {
        let saved = Saved(), id = UUID(), deleted = UUID()
        saved.save([TranscriptEntry(content: .user(text: "Earlier"))], for: id)
        let table = table(reading: TranscriptSnapshotWriter(repository: saved))
        table.expect([id, deleted])
        table[id]?.appendUser("Now", images: [])
        table.removeValue(forKey: deleted)

        let late = TranscriptBuilder(entries: [TranscriptEntry(content: .user(text: "Late"))])
        table.fill(id, with: late)
        table.fill(deleted, with: late)
        XCTAssertEqual(table[id]?.entries.count, 2)
        XCTAssertNil(table[deleted])
    }

    func testWithEverythingReadBeforehandNothingIsReadWhenAsked() {
        let saved = Saved(), id = UUID(), changed = UUID(), deleted = UUID()
        let table = table(reading: TranscriptSnapshotWriter(repository: saved))
        table.expect([id, changed, deleted], readsWhenAsked: false)
        XCTAssertNil(table[id])
        var builder = TranscriptBuilder()
        builder.appendUser("Now", images: [])
        table[changed] = builder
        table.removeValue(forKey: deleted)
        XCTAssertEqual(saved.reads, [])
        XCTAssertTrue(table.isUnread(id))
        XCTAssertFalse(table.isUnread(changed))
        XCTAssertFalse(table.isUnread(deleted))
        let earlier = TranscriptBuilder(entries: [TranscriptEntry(content: .user(text: "Earlier"))])
        for each in [id, changed, deleted] { table.fill(each, with: earlier) }
        XCTAssertEqual(table[id]?.entries.map(\.content), [.user(text: "Earlier")])
        XCTAssertEqual(table[changed]?.entries.map(\.content), [.user(text: "Now")])
        XCTAssertNil(table[deleted])
    }

    func testTheTableOfTranscriptsAsksBeforeATaskIsRead() {
        let transcripts = TaskStateTable<Int>(), id = UUID()
        transcripts.willRead = { [weak transcripts] in transcripts?[$0] = 7 }
        XCTAssertNil(transcripts[id])
        XCTAssertEqual(transcripts.reader[id], 7)
    }
}
