import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsConversationArchiveTests: XCTestCase {
    func testPortableSQLiteArchiveSupportsKoreanAndEnglishScopedSearch() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-win-archive-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appending(path: "conversation-archive.sqlite3")
        let store = SQLiteConversationArchiveStore(databaseURL: dbURL)
        let allowedTask = UUID()
        let hiddenTask = UUID()
        let now = Date(timeIntervalSince1970: 1_750_900_000)

        try await store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: allowedTask,
            harness: HarnessKind.codex.rawValue,
            enrolledReason: .started
        ))
        try await store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: hiddenTask,
            harness: HarnessKind.codex.rawValue,
            enrolledReason: .started
        ))

        let allowedEntry = TranscriptEntry(
            createdAt: now,
            content: .user(text: "외주 계약서 금액을 확인해 주세요. Windows winsqlite3 verification.")
        )
        let hiddenEntry = TranscriptEntry(
            createdAt: now,
            content: .user(text: "외주 금액을 숨겨진 작업입니다.")
        )

        _ = try await store.syncItems(
            taskID: allowedTask,
            items: [ConversationArchiveProjection.record(from: allowedEntry)],
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: now
        )
        _ = try await store.syncItems(
            taskID: hiddenTask,
            items: [ConversationArchiveProjection.record(from: hiddenEntry)],
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: now
        )

        let twoChar = try await store.search(ConversationArchiveSearchQuery(
            query: "외주",
            scope: .allowedTasks([allowedTask])
        ))
        XCTAssertEqual(twoChar.map(\.taskID), [allowedTask])

        let threeChar = try await store.search(ConversationArchiveSearchQuery(
            query: "금액을",
            scope: .allowedTasks([allowedTask])
        ))
        XCTAssertEqual(threeChar.map(\.taskID), [allowedTask])

        let english = try await store.search(ConversationArchiveSearchQuery(
            query: "winsqlite3",
            scope: .task(allowedTask)
        ))
        XCTAssertEqual(english.count, 1)

        try await store.deleteTask(allowedTask)
        let afterDelete = try await store.loadItems(for: allowedTask)
        XCTAssertTrue(afterDelete.isEmpty)
    }
}
