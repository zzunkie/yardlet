import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsLateArchiveTests: XCTestCase {
    private func task(_ title: String, parent: UUID? = nil, connection: ProviderConnection? = nil) -> SessionRecord {
        SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "C:/late"),
                      runtimeExecutableURL: URL(filePath: "C:/claude.exe"), title: title,
                      connection: connection, parentTaskID: parent)
    }

    private func waitForRead(_ repository: SlowArchiveRepository) async throws {
        for _ in 0..<500 {
            if await repository.isReading { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("the archive was not read")
    }

    func testTheListIsThereWithParentsAndAccountsBeforeTheArchive() async throws {
        let account = ProviderConnection(id: "second", name: "Second", harness: .claudeCode, providerID: nil,
                                         homePath: nil, credentialSelector: nil)
        let top = task("top")
        let step = task("step", parent: top.id, connection: account)
        let listed = task("listed", parent: step.id)
        let repository = SlowArchiveRepository(sessions: [top, step, listed], archived: [step.id])
        let store = SessionStore(repository: repository)
        try await store.restore(readsArchive: false)
        XCTAssertEqual(Set(store.sessions.map(\.id)), [top.id, listed.id])
        XCTAssertNil(store.archivedSessions)
        XCTAssertEqual(store.archivedParentIDs, [step.id: top.id])
        XCTAssertEqual(store.archivedOutline?[step.id]?.connectionID, account.id)
        let refused = try await store.nest(id: top.id, under: listed.id)
        XCTAssertNil(refused, "a task cannot go under its own subtask, also when the one between is archived")
        try await store.loadArchivedSessions()
        XCTAssertEqual(store.archivedSessions?.map(\.id), [step.id])
        XCTAssertEqual(store.archivedParentIDs, [step.id: top.id])
    }

    func testATaskThatCannotBeWrittenBackHoldsUpNothing() async throws {
        var running = task("running"), waiting = task("waiting")
        running.status = .running
        waiting.status = .waitingForApproval
        let old = task("old")
        let repository = SlowArchiveRepository(sessions: [running, waiting, old], archived: [old.id])
        await repository.refuse(running.id)
        let store = SessionStore(repository: repository)
        try await store.restore(readsArchive: false)
        XCTAssertEqual(Set(store.sessions.map(\.status)), [.ready])
        XCTAssertEqual(Set(store.sessions.map(\.completionState)), [.interrupted])
        await store.loadArchivedSessionsIfNeeded()
        XCTAssertEqual(store.archivedSessions?.map(\.id), [old.id])
        let saved = try await repository.loadSessions()
        XCTAssertEqual(saved.first { $0.id == waiting.id }?.status, .ready)
        XCTAssertEqual(saved.first { $0.id == running.id }?.status, .running, "the next start tries again")
    }

    func testAWriteComesBetweenTheSlicesOfALongRead() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "archive-slices-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let repository = try SQLiteSessionRepository(databaseURL: folder.appending(path: "sessions.sqlite3"))
        let tasks = (0..<600).map { task("\($0)") }
        for task in tasks {
            try await repository.upsert(task)
            try await repository.archive(id: task.id)
        }
        let whole = try await repository.loadArchivedSessions()
        XCTAssertEqual(Set(whole.map(\.id)), Set(tasks.map(\.id)))
        let first = try XCTUnwrap(whole.first?.session), last = try XCTUnwrap(whole.last?.session)
        let writer = Task.detached(priority: .high) {
            var round = 0
            while !Task.isCancelled {
                round += 1
                for var task in [first, last] {
                    task.title = "round \(round)"
                    task.titleOrigin = .manual
                    try await repository.upsert(task)
                }
            }
        }
        defer { writer.cancel() }
        func round(_ record: ArchivedSessionRecord?) -> Int { record.flatMap { Int($0.session.title.dropFirst(6)) } ?? 0 }
        var read = try await repository.loadArchivedSessions()
        for _ in 0..<200 where round(read.last) <= round(read.first) { read = try await repository.loadArchivedSessions() }
        XCTAssertGreaterThan(round(read.last), round(read.first), "a write waits for one slice, not for the whole archive")
        XCTAssertEqual(read.map(\.id), whole.map(\.id))
        writer.cancel()
        _ = await writer.result
    }

    func testALateReadUndoesNothing() async throws {
        let first = task("first"), second = task("second"), old = task("old"), older = task("older")
        let repository = SlowArchiveRepository(sessions: [first, second, old, older], archived: [old.id, older.id])
        let store = SessionStore(repository: repository)
        try await store.restore(readsArchive: false)
        await repository.holdNextRead()
        let read = Task { try await store.loadArchivedSessions() }
        try await waitForRead(repository)
        try await store.archiveSession(id: first.id, providerArchived: true)
        try await store.unarchiveSession(id: old.id)
        try await store.archiveSession(id: second.id)
        try await store.unarchiveSession(id: second.id)
        XCTAssertNil(store.archivedSessions)
        await repository.release()
        try await read.value
        XCTAssertEqual(store.archivedSessions?.map(\.id), [first.id, older.id])
        XCTAssertEqual(store.archivedSessions?.first?.isProviderArchived, true)
        XCTAssertEqual(Set(store.sessions.map(\.id)), [second.id, old.id])
        try await store.loadArchivedSessions()
        XCTAssertEqual(store.archivedSessions?.map(\.id), [first.id, older.id])
    }

    func testAnOlderReadThatEndsLastUndoesNothing() async throws {
        let first = task("first"), old = task("old")
        let repository = SlowArchiveRepository(sessions: [first, old], archived: [old.id])
        let store = SessionStore(repository: repository)
        try await store.restore(readsArchive: false)
        await repository.holdNextRead()
        let read = Task { try await store.loadArchivedSessions() }
        try await waitForRead(repository)
        try await store.archiveSession(id: first.id)
        try await store.loadArchivedSessions()
        XCTAssertEqual(store.archivedSessions?.map(\.id), [first.id, old.id])
        await repository.release()
        try await read.value
        XCTAssertEqual(store.archivedSessions?.map(\.id), [first.id, old.id])
    }

    func testTheOutlineOnDiskSaysWhatTheArchiveSays() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "yardlet late \(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let account = ProviderConnection(id: "second", name: "Second", harness: .claudeCode, providerID: nil,
                                         homePath: nil, credentialSelector: nil)
        let repository = try SQLiteSessionRepository(databaseURL: folder.appending(path: "index.sqlite3"))
        let top = task("top")
        var step = task("step", parent: top.id, connection: account)
        step.providerOptions = ["model": "one"]
        let plain = task("plain"), gone = task("gone")
        for record in [top, step, plain, gone] { try await repository.upsert(record) }
        try await repository.archive(id: step.id)
        try await repository.archive(id: plain.id)
        try await repository.discard(id: gone.id)
        let outline = try await repository.loadArchivedOutline()
        let archived = try await repository.loadArchivedSessions()
        XCTAssertEqual(Set(outline), Set(archived.map(ArchivedSessionOutline.init)))
        XCTAssertEqual(Set(outline.map(\.id)), [step.id, plain.id])
        let stepOutline = outline.first { $0.id == step.id }
        XCTAssertEqual(stepOutline?.title, "step")
        XCTAssertEqual(stepOutline?.harness, .claudeCode)
        XCTAssertEqual(stepOutline?.startedFromTaskID, top.id)
        XCTAssertEqual(archived.first { $0.id == step.id }?.session.providerOptions, ["model": "one"])
        XCTAssertEqual(archived.first { $0.id == plain.id }?.session.providerOptions, [:])
    }
}

private actor SlowArchiveRepository: SessionRepository {
    private let base: InMemorySessionRepository
    private var gate: CheckedContinuation<Void, Never>?
    private var holds = false
    private var refused: UUID?
    var isReading: Bool { gate != nil }

    init(sessions: [SessionRecord], archived: [UUID]) {
        base = InMemorySessionRepository(sessions: sessions, archived: archived)
    }

    func holdNextRead() { holds = true }

    func refuse(_ id: UUID) { refused = id }

    func release() {
        gate?.resume()
        gate = nil
    }

    func loadSessions() async throws -> [SessionRecord] { try await base.loadSessions() }
    func upsert(_ session: SessionRecord) async throws {
        if session.id == refused { throw CocoaError(.fileWriteUnknown) }
        try await base.upsert(session)
    }
    func archive(id: UUID) async throws { try await base.archive(id: id) }

    func archive(id: UUID, providerArchived: Bool) async throws {
        try await base.archive(id: id, providerArchived: providerArchived)
    }

    func unarchive(id: UUID) async throws -> SessionRecord? { try await base.unarchive(id: id) }

    func loadArchivedSessions() async throws -> [ArchivedSessionRecord] {
        let read = try await base.loadArchivedSessions()
        if holds {
            holds = false
            await withCheckedContinuation { gate = $0 }
        }
        return read
    }
}
