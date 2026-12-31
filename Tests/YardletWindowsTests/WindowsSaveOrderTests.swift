import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsSaveOrderTests: XCTestCase {
    private func task(_ status: SessionStatus) -> SessionRecord {
        SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "C:/order"),
                      runtimeExecutableURL: URL(filePath: "C:/claude.exe"), title: "Order", status: status)
    }

    private func settle() async throws { try await Task.sleep(for: .milliseconds(20)) }

    func testATaskIsFoundByItsIDWhereverItStandsInTheList() async throws {
        let store = SessionStore(sessions: (0..<4).map { _ in task(.ready) })
        func finds(_ id: UUID) -> Bool { store.session(id) == store.sessions.first { $0.id == id } }
        let first = store.sessions.map(\.id)
        XCTAssertTrue(first.allSatisfy { store.session($0)?.id == $0 })
        let made = try await store.createSession(harness: .codex, workspaceURL: URL(filePath: "C:/order"),
                                                 runtimeExecutableURL: URL(filePath: "C:/codex.exe"), title: "Made")
        XCTAssertTrue((first + [made.id]).allSatisfy { store.session($0)?.id == $0 })
        try await store.renameSession(id: first[2], title: "Renamed")
        XCTAssertEqual(store.session(first[2])?.title, "Renamed")
        try await store.discardSession(id: first[0])
        XCTAssertNil(store.session(first[0]))
        XCTAssertTrue((first + [made.id, UUID()]).allSatisfy(finds))
    }

    func testTheLaterOfTwoSavesIsTheOneThatStays() async throws {
        let saved = task(.failed)
        let repository = UnevenRepository(saved, delays: [.init(before: 100, after: 0), .init(before: 0, after: 200)])
        let store = SessionStore(sessions: [saved], repository: repository)
        let earlier = Task {
            try await store.updateSession(id: saved.id, providerSessionID: nil, setProviderSessionID: true,
                                          updatesRecency: false)
        }
        try await settle()
        let later = Task { try await store.updateSession(id: saved.id, status: .ready, completionState: SessionCompletionState.none) }
        try await earlier.value
        try await later.value
        let disk = await repository.record
        XCTAssertEqual(disk?.status, .ready)
        XCTAssertEqual(disk, store.sessions.first)
    }

    func testManySavesAtOnceEndWithAllTheirChanges() async throws {
        let saved = task(.running)
        let repository = UnevenRepository(saved, delays: [
            .init(before: 60, after: 0), .init(before: 0, after: 90), .init(before: 30, after: 10),
            .init(before: 0, after: 50), .init(before: 20, after: 0)
        ])
        let store = SessionStore(sessions: [saved], repository: repository)
        let rename = Task { try await store.renameSession(id: saved.id, title: "Renamed") }
        try await settle()
        let finish = Task { try await store.updateSession(id: saved.id, status: .completed, hasUnreadUpdate: true) }
        try await settle()
        let runtime = Task {
            try await store.updateRuntimeExecutable(id: saved.id, to: URL(filePath: "C:/newer/claude.exe"))
        }
        try await settle()
        let read = Task { await store.markRead(id: saved.id) }
        try await rename.value
        try await finish.value
        _ = try await runtime.value
        await read.value
        await store.markRead(id: saved.id)
        let current = try XCTUnwrap(store.sessions.first)
        XCTAssertEqual(current.title, "Renamed")
        XCTAssertEqual(current.status, .completed)
        XCTAssertFalse(current.hasUnreadUpdate)
        XCTAssertEqual(current.runtimeExecutableURL, URL(filePath: "C:/newer/claude.exe").standardizedFileURL)
        let disk = await repository.record
        XCTAssertEqual(disk, current)
    }

    func testASaveThatFailsLetsTheNextOneGo() async throws {
        let saved = task(.running)
        let repository = UnevenRepository(saved, delays: [.init(before: 60, after: 0, fails: true)])
        let store = SessionStore(sessions: [saved], repository: repository)
        let refused = Task { try await store.renameSession(id: saved.id, title: "Renamed") }
        try await settle()
        try await store.updateSession(id: saved.id, status: .completed)
        do {
            try await refused.value
            XCTFail("the first save was refused")
        } catch {}
        let disk = await repository.record
        XCTAssertEqual(disk?.status, .completed)
        XCTAssertEqual(disk?.title, "Order")
        XCTAssertEqual(disk, store.sessions.first)
    }

    func testAChangeBegunWhileARenameAndAnArchiveWaitKeepsTheNewName() async throws {
        let saved = task(.running)
        let repository = UnevenRepository(saved, isHeld: true)
        let store = SessionStore(sessions: [saved], repository: repository)
        try await store.loadArchivedSessions()
        let rename = Task { try await store.renameSession(id: saved.id, title: "Renamed") }
        try await settle()
        let archive = Task { try await store.archiveSession(id: saved.id) }
        try await settle()
        let finish = Task { try await store.updateSession(id: saved.id, status: .completed) }
        try await settle()
        await repository.letGo()
        try await rename.value
        try await archive.value
        try await finish.value
        let disk = await repository.record
        XCTAssertEqual(disk?.title, "Renamed")
        XCTAssertEqual(disk?.status, .completed)
        let calls = await repository.calls
        XCTAssertEqual(calls, ["upsert", "archive", "upsert"])
    }

    func testARestoredTaskIsNotWrittenOverAsAnArchivedOne() async throws {
        var saved = task(.ready)
        saved.connection = ProviderConnection(id: "second", name: "Second", harness: .claudeCode, providerID: nil,
                                              homePath: nil, credentialSelector: nil)
        let repository = UnevenRepository(saved, delays: [.init(before: 0, after: 0), .init(before: 80, after: 0)])
        let store = SessionStore(sessions: [saved], repository: repository)
        try await store.loadArchivedSessions()
        try await store.archiveSession(id: saved.id)
        XCTAssertEqual(store.archivedSessions?.map(\.id), [saved.id])
        let restore = Task { try await store.unarchiveSession(id: saved.id) }
        try await settle()
        do {
            try await store.updateArchivedConnection(id: saved.id, connection: nil)
            XCTFail("the task is not archived any more")
        } catch {}
        _ = try await restore.value
        let disk = await repository.record
        XCTAssertEqual(disk, store.sessions.first)
        XCTAssertEqual(disk?.connection?.id, "second")
    }

    func testAStatusSavedDuringAnotherIsAnnounced() async throws {
        let saved = task(.ready)
        let repository = UnevenRepository(saved, delays: [.init(before: 80, after: 0)])
        let store = SessionStore(sessions: [saved], repository: repository)
        var announced = 0
        store.onStatusChange = { _ in announced += 1 }
        let start = Task { try await store.updateSession(id: saved.id, status: .running) }
        try await settle()
        try await store.updateSession(id: saved.id, status: .ready)
        try await start.value
        XCTAssertEqual(announced, 2)
        XCTAssertEqual(store.sessions.first?.status, .ready)
        try await store.updateSession(id: saved.id, status: .ready)
        XCTAssertEqual(announced, 2, "the same status again is no change")
    }

    func testATaskReadWhileTheLaunchWritesItBackStaysRead() async throws {
        var saved = task(.running)
        saved.hasUnreadUpdate = true
        let repository = UnevenRepository(saved, delays: [.init(before: 80, after: 0)])
        let store = SessionStore(repository: repository)
        let launch = Task { try await store.restore(readsArchive: false) }
        try await settle()
        await store.markRead(id: saved.id)
        try await launch.value
        let disk = await repository.record
        XCTAssertEqual(disk?.hasUnreadUpdate, false)
        XCTAssertEqual(disk?.completionState, .interrupted)
        XCTAssertEqual(disk, store.sessions.first)
    }

    func testASaveBegunDuringADeletionComesAfterIt() async throws {
        let saved = task(.running)
        let repository = UnevenRepository(saved, isHeld: true)
        let store = SessionStore(sessions: [saved], repository: repository)
        let deletion = Task { try await store.discardSession(id: saved.id) }
        try await settle()
        let finish = Task { try await store.updateSession(id: saved.id, status: .completed) }
        try await settle()
        await repository.letGo()
        try await deletion.value
        try await finish.value
        XCTAssertEqual(store.sessions, [])
        let calls = await repository.calls
        XCTAssertEqual(calls, ["archive", "upsert"])
    }
}

private actor UnevenRepository: SessionRepository {
    struct Delay {
        let before: Int
        let after: Int
        var fails = false
    }

    private(set) var record: SessionRecord?
    private(set) var calls: [String] = []
    private var delays: [Delay]
    private var isArchived = false
    private var isHeld: Bool

    init(_ record: SessionRecord, delays: [Delay] = [], isHeld: Bool = false) {
        self.record = record
        self.delays = delays
        self.isHeld = isHeld
    }

    func letGo() { isHeld = false }

    func loadSessions() async throws -> [SessionRecord] { record.map { [$0] } ?? [] }

    func upsert(_ session: SessionRecord) async throws {
        try await slowly("upsert") { record = session }
    }

    func archive(id: UUID) async throws {
        try await slowly("archive") { isArchived = true }
    }

    func unarchive(id: UUID) async throws -> SessionRecord? {
        try await slowly("unarchive") { isArchived = false }
        return record
    }

    func loadArchivedSessions() async throws -> [ArchivedSessionRecord] {
        guard isArchived, let record else { return [] }
        return [ArchivedSessionRecord(session: record, archivedAt: Date(), isProviderArchived: false)]
    }

    private func slowly(_ call: String, _ write: () -> Void) async throws {
        let delay = delays.isEmpty ? Delay(before: 0, after: 0) : delays.removeFirst()
        while isHeld { try await Task.sleep(for: .milliseconds(2)) }
        try await Task.sleep(for: .milliseconds(delay.before))
        if delay.fails { throw CocoaError(.fileWriteUnknown) }
        write()
        calls.append(call)
        try await Task.sleep(for: .milliseconds(delay.after))
    }
}
