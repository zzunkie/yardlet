import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

@MainActor
final class RemoteRailTests: XCTestCase {
    func testRailWireKeepsOldRequestsAndExplicitlyReleasesTheWatch() throws {
        for request in [RemoteRequest.taskRail(taskID: "task"), .taskRail(taskID: "task", watching: false),
                        .railAction(taskID: "task", action: "confirmMerge", targetID: "merge:SQUASH|abc", confirmed: true)] {
            let envelope = RemoteRequestEnvelope(id: "rail", request: request)
            XCTAssertEqual(try RemoteRequestEnvelope.decode(envelope.encoded()).get(), envelope)
            XCTAssertNil(request.requiredPermission)
        }
        let old = try RemoteRequestEnvelope.decode(Data(#"{"id":"old","type":"taskRail","taskId":"task"}"#.utf8)).get()
        XCTAssertEqual(old.request, .taskRail(taskID: "task", watching: true))
        let response = try JSONDecoder().decode(RemoteResponse.self, from: Data(#"{"re":"old","ok":true}"#.utf8))
        XCTAssertNil(response.taskRail)
        XCTAssertNil(response.rail)
    }

    func testRailTextDoesNotCarryEnvironmentValuesOrUnrelatedPaths() {
        let text = AppModelRemoteBridge.safeRailText(
            "MODE=private API_KEY='sensitive' tool /outside/private/file.txt /task/root/output.txt https://example.test/page",
            roots: [URL(filePath: "/task/root")])
        XCTAssertFalse(text.contains("private"))
        XCTAssertFalse(text.contains("sensitive"))
        XCTAssertFalse(text.contains("/outside/"))
        XCTAssertTrue(text.contains("/task/root/output.txt"))
        XCTAssertTrue(text.contains("https://example.test/page"))
    }

    func testRailActionsRejectForeignTargetsAndUnconfirmedWrites() async throws {
        let session = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/rail-contract"),
                                    runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Rail")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteRailTests")))
        let model = AppModel(store: SessionStore(sessions: [session], repository: InMemorySessionRepository(sessions: [session])),
                             runtimeSelections: RuntimeSelectionStore(defaults: defaults), restoresIndexOnLaunch: false)
        defer { Task { await model.shutdown() } }
        let bridge = AppModelRemoteBridge(model: model)
        let id = session.id.uuidString
        for action in ["stopAgent", "stopChild", "stopBackground"] {
            let error = await bridge.railAction(taskID: id, action: action, targetID: UUID().uuidString, confirmed: true)
            XCTAssertEqual(error?.code, .notFound)
        }
        for action in ["confirmMerge", "setAutoFix", "stopAllTerminals"] {
            let error = await bridge.railAction(taskID: id, action: action, targetID: "true", confirmed: false)
            XCTAssertEqual(error?.code, .notAllowed)
        }
        let unknown = await bridge.railAction(taskID: id, action: "invented", targetID: nil, confirmed: true)
        XCTAssertEqual(unknown?.code, .unsupportedCommand)
        let staleMerge = await bridge.railAction(taskID: id, action: "confirmMerge", targetID: "merge:SQUASH|stale", confirmed: true)
        XCTAssertEqual(staleMerge?.code, .notAllowed)
        let draft = await bridge.railDraft(taskID: id, confirmed: false)
        if case let .failure(error) = draft { XCTAssertEqual(error.code, .notAllowed) }
        else { XCTFail("A fix draft must follow confirmation") }
    }

    // MARK: - Observation, debounce and caching

    /// A watched task's first `taskRail` read registers `withObservationTracking`. When the model's
    /// observable state changes, the production onChange → debounce → `railMayHaveChanged` → re-read
    /// → diff path fires, and because the re-read finds different facts, `changeHandler` is called.
    func testRealObservationChangeTriggersDebouncedNotification() async throws {
        let session = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/rail-observe"),
                                    runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Observe")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteRailTests")))
        let model = AppModel(store: SessionStore(sessions: [session], repository: InMemorySessionRepository(sessions: [session])),
                             runtimeSelections: RuntimeSelectionStore(defaults: defaults), restoresIndexOnLaunch: false)
        defer { Task { await model.shutdown() } }
        let bridge = AppModelRemoteBridge(model: model)
        final class Counter: @unchecked Sendable { var value = 0 }
        let railCount = Counter()
        bridge.setChangeHandler { if case .taskRail = $0 { railCount.value += 1 } }
        let id = session.id.uuidString

        await bridge.setWatchedRailTasks(Set([id]))
        let first = await bridge.taskRail(taskID: id)
        XCTAssertNotNil(try? first.get(), "First read should succeed")
        XCTAssertTrue(bridge.railStates[session.id]?.watching == true, "Observation should be registered")

        // Make lastFacts stale so the re-read finds a difference — the diff-then-notify path is
        // what this test verifies, and the facts would be identical after a bare status change.
        var stale = bridge.railStates[session.id]?.lastFacts ?? RemoteRailFacts()
        stale.folderName = "__stale_sentinel__"
        bridge.railStates[session.id]?.lastFacts = stale

        // Mutate an @Observable property that railFacts reads. This triggers the production
        // withObservationTracking onChange → debounce → railMayHaveChanged → re-read → diff path.
        try await model.store.updateSession(id: session.id, status: .running)

        // onChange fires synchronously during the mutation, scheduling a debounce Task.
        try await waitUntil(message: "onChange should set watching to false") {
            bridge.railStates[session.id]?.watching == false
        }

        // Wait for debounce (500 ms) + railMayHaveChanged + reread + diff + changeHandler.
        try await waitUntil(message: "Debounced notification should fire after observable change") {
            railCount.value > 0
        }
        XCTAssertEqual(railCount.value, 1, "Exactly one notification for one state change")
        XCTAssertTrue(bridge.railStates[session.id]?.watching == true,
                       "Re-read should re-register observation for the next change")
    }

    /// When the same `railMayHaveChanged` is called multiple times rapidly (as rapid observable
    /// changes would do through the debounce path), the reread Task cancellation ensures at most
    /// one re-read runs to completion.
    func testRapidRailMayHaveChangedCoalescesRereads() async throws {
        let session = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/rail-coalesce"),
                                    runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Coalesce")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteRailTests")))
        let model = AppModel(store: SessionStore(sessions: [session], repository: InMemorySessionRepository(sessions: [session])),
                             runtimeSelections: RuntimeSelectionStore(defaults: defaults), restoresIndexOnLaunch: false)
        defer { Task { await model.shutdown() } }
        let bridge = AppModelRemoteBridge(model: model)
        final class Counter: @unchecked Sendable { var value = 0 }
        let railCount = Counter()
        bridge.setChangeHandler { if case .taskRail = $0 { railCount.value += 1 } }
        let id = session.id.uuidString

        await bridge.setWatchedRailTasks(Set([id]))
        _ = await bridge.taskRail(taskID: id)

        // Make lastFacts stale so the diff finds a difference.
        var stale = bridge.railStates[session.id]?.lastFacts ?? RemoteRailFacts()
        stale.folderName = "__stale_sentinel__"
        bridge.railStates[session.id]?.lastFacts = stale

        // Call railMayHaveChanged 5 times rapidly — each cancels the previous reread Task.
        for _ in 0..<5 { bridge.railMayHaveChanged(session.id) }

        try await waitUntil(message: "At least one notification after rapid calls") {
            railCount.value >= 1
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(railCount.value, 1, "Only the last reread should produce a notification")
    }

    /// An unwatched task's `taskRail` returns `.success` with computed facts but leaves no residual
    /// state in `railStates`: no timer, no debounce, no observation registration.
    func testUnwatchedTaskRailReturnsSuccessWithoutLeavingState() async throws {
        let session = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/rail-oneshot"),
                                    runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "OneShot")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteRailTests")))
        let model = AppModel(store: SessionStore(sessions: [session], repository: InMemorySessionRepository(sessions: [session])),
                             runtimeSelections: RuntimeSelectionStore(defaults: defaults), restoresIndexOnLaunch: false)
        defer { Task { await model.shutdown() } }
        let bridge = AppModelRemoteBridge(model: model)
        let id = session.id.uuidString

        // Do NOT call setWatchedRailTasks — task is unwatched.
        let result = await bridge.taskRail(taskID: id)
        XCTAssertNotNil(try? result.get(), "Unwatched taskRail should return .success(facts)")
        XCTAssertNil(bridge.railStates[session.id], "No state should be written for unwatched tasks")
        XCTAssertFalse(bridge.watchedRails.contains(session.id))
    }

    /// `invalidateRailCaches` clears terminal and subagent caches, cancels pending debounce and
    /// reread, and increments `cacheGeneration`.
    func testRailActionInvalidatesCaches() async throws {
        let session = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "/tmp/rail-action-cache"),
                                    runtimeExecutableURL: URL(filePath: "/tmp/codex"), title: "ActionCache")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteRailTests")))
        let model = AppModel(store: SessionStore(sessions: [session], repository: InMemorySessionRepository(sessions: [session])),
                             runtimeSelections: RuntimeSelectionStore(defaults: defaults), restoresIndexOnLaunch: false)
        defer { Task { await model.shutdown() } }
        let bridge = AppModelRemoteBridge(model: model)
        let id = session.id.uuidString
        await bridge.setWatchedRailTasks(Set([id]))
        _ = await bridge.taskRail(taskID: id)
        let genBefore = bridge.railStates[session.id]?.cacheGeneration ?? 0

        bridge.invalidateRailCaches(for: session.id)
        XCTAssertNil(bridge.railStates[session.id]?.terminalCache, "Terminal cache should be cleared")
        XCTAssertNil(bridge.railStates[session.id]?.subagentCache, "Subagent cache should be cleared")
        XCTAssertNil(bridge.railStates[session.id]?.debounce, "Pending debounce should be cancelled")
        XCTAssertNil(bridge.railStates[session.id]?.reread, "Pending reread should be cancelled")
        let genAfter = bridge.railStates[session.id]?.cacheGeneration ?? 0
        XCTAssertGreaterThan(genAfter, genBefore, "cacheGeneration should increment on invalidation")
    }

    /// Unwatching removes all per-task state atomically, and no notifications fire after.
    func testUnwatchCleansUpAllRailState() async throws {
        let session = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/rail-cleanup"),
                                    runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Cleanup")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteRailTests")))
        let model = AppModel(store: SessionStore(sessions: [session], repository: InMemorySessionRepository(sessions: [session])),
                             runtimeSelections: RuntimeSelectionStore(defaults: defaults), restoresIndexOnLaunch: false)
        defer { Task { await model.shutdown() } }
        let bridge = AppModelRemoteBridge(model: model)
        let id = session.id.uuidString
        await bridge.setWatchedRailTasks(Set([id]))
        _ = await bridge.taskRail(taskID: id)
        XCTAssertNotNil(bridge.railStates[session.id]?.timer, "Timer should exist while watched")
        XCTAssertNotNil(bridge.railStates[session.id]?.lastFacts, "Facts should be cached after a read")

        await bridge.setWatchedRailTasks(Set())
        XCTAssertFalse(bridge.watchedRails.contains(session.id), "Task should no longer be watched")
        XCTAssertNil(bridge.railStates[session.id], "All per-task state should be removed on unwatch")

        final class Counter: @unchecked Sendable { var value = 0 }
        let railCount = Counter()
        bridge.setChangeHandler { if case .taskRail = $0 { railCount.value += 1 } }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(railCount.value, 0, "No notifications should fire after unwatching")
    }

    /// Another Mac's Environment card names the task's place as the host's own rail does: its project, else Chats,
    /// whether its folder is one Yardlet keeps for a chat (`new-chat-2`) or one that is no project.
    func testTheRailNamesATasksPlaceAsTheHostsOwnRailDoes() throws {
        let home = URL(filePath: "/tmp/remote-rail-home", directoryHint: .isDirectory)
        let claude = URL(filePath: "/tmp/claude")
        let website = Project(name: "Website", primaryRoot: URL(filePath: "/tmp/remote-rail-website"))
        let sessions = [
            SessionRecord(harness: .claudeCode,
                          workspaceURL: ChatWorkspaces.yardletRoot(home: home).appending(path: "2026-11-21/new-chat-2"),
                          runtimeExecutableURL: claude, title: "Plan the trip"),
            SessionRecord(harness: .claudeCode, workspaceURL: website.primaryRoot, runtimeExecutableURL: claude,
                          title: "Fix the header"),
            SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/remote-rail-folder"),
                          runtimeExecutableURL: claude, title: "Look around")
        ]
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteRailTests")))
        let model = AppModel(
            store: SessionStore(sessions: sessions, repository: InMemorySessionRepository(sessions: sessions)),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
            preferences: defaults,
            projectRepository: InMemoryProjectRepository(
                snapshot: ProjectSnapshot(projects: [website], didImportFolderPreferences: true)),
            chatWorkspaceHome: home, legacyProjectFolderPreferences: LegacyProjectFolderPreferences(),
            sessionTitleResolver: { _ in nil }, restoresIndexOnLaunch: false)
        defer { Task { await model.shutdown() } }
        XCTAssertEqual(sessions.map { AppModelRemoteBridge.railFacts(session: $0, model: model, git: nil).folderName },
                       [L10n.string("Chats"), "Website", L10n.string("Chats")])
    }

}
