import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsConversationArchiveFileTests: XCTestCase {
    private var folder = FileManager.default.temporaryDirectory
    private var file: URL { folder.appending(path: "conversation-archive.sqlite3") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "yardlet 보관 \(Foundation.UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func hold(_ file: URL) throws -> HANDLE {
        let handle = file.nativePath.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), 0, nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        return try XCTUnwrap(handle == INVALID_HANDLE_VALUE ? nil : handle)
    }

    private func identity(_ taskID: Foundation.UUID) -> ConversationArchiveTaskIdentity {
        ConversationArchiveTaskIdentity(taskID: taskID, harness: HarnessKind.claudeCode.rawValue, enrolledReason: .started)
    }

    @MainActor
    private func texts(_ taskID: Foundation.UUID) async throws -> [String?] {
        try await SQLiteConversationArchiveStore(databaseURL: file).loadItems(for: taskID).map(\.payload.text)
    }

    @MainActor
    func testQuittingWritesAnAnswerThatIsStillBeingWritten() async throws {
        let taskID = Foundation.UUID()
        let coordinator = ConversationArchiveCoordinator(store: SQLiteConversationArchiveStore(databaseURL: file),
                                                         streamingDebounce: .seconds(60), blockingLimit: 30)
        coordinator.enroll(identity(taskID))
        coordinator.syncTranscript([TranscriptEntry(content: .assistant(text: "아직 쓰는 답", isStreaming: true))],
                                   change: nil, for: taskID)
        coordinator.flush()
        let written = try await texts(taskID)
        XCTAssertEqual(written, ["아직 쓰는 답"])
    }

    @MainActor
    func testATaskStartedInYardletStaysSoWhenItIsOpenedRightAway() async throws {
        let taskID = Foundation.UUID()
        let coordinator = ConversationArchiveCoordinator(store: SQLiteConversationArchiveStore(databaseURL: file))
        coordinator.enroll(identity(taskID))
        coordinator.enroll(ConversationArchiveTaskIdentity(taskID: taskID, harness: HarnessKind.claudeCode.rawValue,
                                                           providerSessionID: "session-1", enrolledReason: .opened))
        await coordinator.flushed()
        let kept = try await SQLiteConversationArchiveStore(databaseURL: file).taskMetadata(for: taskID)
        XCTAssertEqual(kept?.enrolledReason, .started)
        XCTAssertEqual(kept?.providerSessionID, "session-1")
    }

    @MainActor
    func testQuittingDoesNotWaitForAnArchiveAnotherProgramHolds() async throws {
        let taskID = Foundation.UUID()
        try Data().write(to: file)
        let holder = try hold(file)
        let store = SQLiteConversationArchiveStore(databaseURL: file)
        let coordinator = ConversationArchiveCoordinator(store: store, streamingDebounce: .zero)
        coordinator.enroll(identity(taskID))
        coordinator.syncTranscript([TranscriptEntry(content: .user(text: "질문"))], change: nil, for: taskID)
        let start = ContinuousClock.now
        coordinator.flush()
        let blocked = ContinuousClock.now - start
        CloseHandle(holder)
        await coordinator.flushed()
        XCTAssertLessThan(blocked, .seconds(3))
    }

    @MainActor
    func testQuittingWaitsOnceForAnArchiveAnotherProgramHolds() async throws {
        let taskID = Foundation.UUID()
        try Data().write(to: file)
        let holder = try hold(file)
        let coordinator = ConversationArchiveCoordinator(store: SQLiteConversationArchiveStore(databaseURL: file),
                                                         streamingDebounce: .zero, blockingLimit: 30)
        coordinator.enroll(identity(taskID))
        coordinator.syncTranscript([TranscriptEntry(content: .user(text: "질문"))], change: nil, for: taskID)
        await coordinator.close(within: .milliseconds(100))
        let start = ContinuousClock.now
        coordinator.flush()
        let blocked = ContinuousClock.now - start
        CloseHandle(holder)
        await coordinator.flushed()
        XCTAssertLessThan(blocked, .seconds(1))
    }

    @MainActor
    func testAConversationIsWrittenWholeOnceItsArchiveIsFree() async throws {
        let taskID = Foundation.UUID()
        try Data().write(to: file)
        let holder = try hold(file)
        let lines = LogLines()
        let store = SQLiteConversationArchiveStore(databaseURL: file, log: { lines.append($0) })
        let coordinator = ConversationArchiveCoordinator(store: store, streamingDebounce: .zero)
        let entries = ["하나", "둘", "셋"].map { TranscriptEntry(content: .user(text: $0)) }
        coordinator.enroll(identity(taskID))
        coordinator.syncTranscript(Array(entries.prefix(1)), change: nil, for: taskID)
        coordinator.syncTranscript(Array(entries.prefix(2)), change: TranscriptChange(dropped: 0, kept: 1), for: taskID)
        await coordinator.flushed()
        XCTAssertFalse(coordinator.isKnownEnrolled(taskID))
        XCTAssertEqual(lines.all.count, 1)
        CloseHandle(holder)
        coordinator.syncTranscript(entries, change: TranscriptChange(dropped: 0, kept: 2), for: taskID)
        await coordinator.flushed()
        XCTAssertTrue(coordinator.isKnownEnrolled(taskID))
        let written = try await texts(taskID)
        XCTAssertEqual(written, ["하나", "둘", "셋"])
        XCTAssertEqual(lines.all.count, 1)
        XCTAssertFalse(lines.all.contains { $0.contains("하나") || $0.contains(folder.lastPathComponent) })
    }

    @MainActor
    func testTheArchiveIsClosedWithEverythingInItsFile() async throws {
        let taskID = Foundation.UUID()
        let coordinator = ConversationArchiveCoordinator(store: SQLiteConversationArchiveStore(databaseURL: file),
                                                         streamingDebounce: .seconds(60))
        coordinator.enroll(identity(taskID))
        coordinator.syncTranscript([TranscriptEntry(content: .assistant(text: "마지막 답", isStreaming: true))],
                                   change: nil, for: taskID)
        await coordinator.close(within: .seconds(30))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.nativePath), [file.lastPathComponent])
        CloseHandle(try hold(file))
        let written = try await texts(taskID)
        XCTAssertEqual(written, ["마지막 답"])
    }

    @MainActor
    func testAnArchivedConversationGoesOnAfterItsArchiveWasHeldAtTheStart() async throws {
        let taskID = Foundation.UUID()
        let entries = ["하나", "둘"].map { TranscriptEntry(content: .user(text: $0)) }
        let first = ConversationArchiveCoordinator(store: SQLiteConversationArchiveStore(databaseURL: file))
        first.enroll(identity(taskID))
        first.syncTranscript(Array(entries.prefix(1)), change: nil, for: taskID)
        await first.close(within: .seconds(30))
        let holder = try hold(file)
        let store = SQLiteConversationArchiveStore(databaseURL: file)
        let coordinator = ConversationArchiveCoordinator(store: store, streamingDebounce: .zero)
        coordinator.syncTranscript(entries, change: nil, for: taskID, forceCheckPersistedEnrollment: true)
        await coordinator.flushed()
        CloseHandle(holder)
        coordinator.syncTranscript(entries, change: TranscriptChange(dropped: 0, kept: 2), for: taskID,
                                   forceCheckPersistedEnrollment: true)
        await coordinator.flushed()
        let written = try await store.loadItems(for: taskID).map(\.payload.text)
        XCTAssertEqual(written, ["하나", "둘"])
    }

    @MainActor
    func testAnArchiveOfANewerVersionIsLeftAlone() async throws {
        let taskID = Foundation.UUID()
        let first = SQLiteConversationArchiveStore(databaseURL: file)
        try await first.enrollTask(identity(taskID))
        await first.close()
        var newer = try Data(contentsOf: file)
        newer.replaceSubrange(60..<64, with: [0, 0, 0, 9])
        try newer.write(to: file)
        let lines = LogLines()
        let store = SQLiteConversationArchiveStore(databaseURL: file, log: { lines.append($0) })
        let coordinator = ConversationArchiveCoordinator(store: store, streamingDebounce: .zero)
        coordinator.enroll(identity(taskID))
        for text in ["하나", "둘"] {
            coordinator.syncTranscript([TranscriptEntry(content: .user(text: text))], change: nil, for: taskID)
        }
        await coordinator.flushed()
        let hits = try await coordinator.search(ConversationArchiveSearchQuery(query: "하나", scope: .task(taskID)))
        XCTAssertTrue(hits.isEmpty)
        let isEnrolled = try await store.isTaskEnrolled(taskID)
        XCTAssertFalse(isEnrolled)
        await store.close()
        XCTAssertEqual(try Data(contentsOf: file), newer)
        XCTAssertEqual(lines.all.count, 1)
    }

    @MainActor
    func testADamagedArchiveIsSetAsideOnceAndANewOneIsBegun() async throws {
        let taskID = Foundation.UUID()
        let damaged = Data(String(repeating: "no database ", count: 1000).utf8)
        try damaged.write(to: file)
        let lines = LogLines()
        let store = SQLiteConversationArchiveStore(databaseURL: file, log: { lines.append($0) })
        let coordinator = ConversationArchiveCoordinator(store: store, streamingDebounce: .zero)
        let entries = ["하나", "둘"].map { TranscriptEntry(content: .user(text: $0)) }
        coordinator.enroll(identity(taskID))
        coordinator.syncTranscript(entries, change: nil, for: taskID)
        await coordinator.flushed()
        let written = try await store.loadItems(for: taskID).map(\.payload.text)
        XCTAssertEqual(written, ["하나", "둘"])
        await store.close()
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.nativePath)
        let kept = names.filter { $0.hasPrefix("conversation-archive-unreadable-") }
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: try XCTUnwrap(kept.first))), damaged)
        XCTAssertEqual(lines.all.count, 1)
    }
}

private final class LogLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    var all: [String] { lock.withLock { lines } }
    func append(_ line: String) { lock.withLock { lines.append(line) } }
}
