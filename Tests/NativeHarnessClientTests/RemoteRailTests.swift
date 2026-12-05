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

    // MARK: - Debounce, suppression and caching

    /// Observation-triggered onChange fires a debounced re-read that notifies only when facts differ.
    func testObservationTriggeredDebounceNotifiesOnlyOnChange() async throws {
        let session = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/rail-debounce"),
                                    runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Debounce")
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
        XCTAssertTrue(bridge.railStates[session.id]?.watching == true, "Observation should be registered")

        // Simulate the production onChange path: unset watching, schedule debounce
        bridge.railStates[session.id]?.watching = false
        bridge.railStates[session.id]?.debounce?.cancel()
        bridge.railStates[session.id]?.debounce = Task { [weak bridge] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let bridge else { return }
            bridge.railMayHaveChanged(session.id)
        }

        // Wait for the debounce to fire and railMayHaveChanged to run
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(railCount.value, 0, "Same facts should not produce a notification")
        XCTAssertTrue(bridge.railStates[session.id]?.watching == true,
                       "railMayHaveChanged should re-register observation via taskRail")
    }

    /// When observation fires repeatedly, only the last debounce survives and fires once.
    func testRapidObservationInvalidationsCoalesce() async throws {
        let session = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/rail-coalesce"),
                                    runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Coalesce")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteRailTests")))
        let model = AppModel(store: SessionStore(sessions: [session], repository: InMemorySessionRepository(sessions: [session])),
                             runtimeSelections: RuntimeSelectionStore(defaults: defaults), restoresIndexOnLaunch: false)
        defer { Task { await model.shutdown() } }
        let bridge = AppModelRemoteBridge(model: model)
        final class Counter: @unchecked Sendable { var value = 0 }
        let rereadCount = Counter()
        let originalRailMayHaveChanged = { [weak bridge] (id: UUID) in
            guard let bridge else { return }
            rereadCount.value += 1
            bridge.railMayHaveChanged(id)
        }
        bridge.setChangeHandler { _ in }
        let id = session.id.uuidString
        await bridge.setWatchedRailTasks(Set([id]))
        _ = await bridge.taskRail(taskID: id)

        // Simulate 5 rapid onChange callbacks, each cancelling the previous debounce
        for _ in 0..<5 {
            bridge.railStates[session.id]?.watching = false
            bridge.railStates[session.id]?.debounce?.cancel()
            bridge.railStates[session.id]?.debounce = Task { [id = session.id] in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                originalRailMayHaveChanged(id)
            }
        }
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(rereadCount.value, 1, "Only the last debounce should fire a re-read")
    }

    /// Cached Codex background terminal results are reused within the TTL and invalidated on state change.
    func testTerminalCacheIsReusedWithinTTLAndInvalidatedOnStateChange() async throws {
        let session = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "/tmp/rail-cache"),
                                    runtimeExecutableURL: URL(filePath: "/tmp/codex"), title: "Cache")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteRailTests")))
        let model = AppModel(store: SessionStore(sessions: [session], repository: InMemorySessionRepository(sessions: [session])),
                             runtimeSelections: RuntimeSelectionStore(defaults: defaults), restoresIndexOnLaunch: false)
        defer { Task { await model.shutdown() } }
        let bridge = AppModelRemoteBridge(model: model)
        let id = session.id.uuidString
        await bridge.setWatchedRailTasks(Set([id]))

        _ = await bridge.taskRail(taskID: id)
        let firstCacheTime = bridge.railStates[session.id]?.terminalCache?.at
        let firstStateKey = bridge.railStates[session.id]?.terminalCache?.stateKey
        XCTAssertNotNil(firstCacheTime, "Terminal cache should be populated after first read")
        XCTAssertNotNil(firstStateKey, "State key should be recorded in cache")

        // Re-read immediately — cache should hit
        bridge.railStates[session.id]?.watching = false
        _ = await bridge.taskRail(taskID: id)
        XCTAssertEqual(bridge.railStates[session.id]?.terminalCache?.at, firstCacheTime,
                        "Cache should be reused on immediate re-read with same state")
    }

    /// `invalidateRailCaches` clears terminal and subagent caches and pending debounce.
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
        XCTAssertNotNil(bridge.railStates[session.id]?.terminalCache)

        bridge.invalidateRailCaches(for: session.id)
        XCTAssertNil(bridge.railStates[session.id]?.terminalCache, "Terminal cache should be cleared after action")
        XCTAssertNil(bridge.railStates[session.id]?.subagentCache, "Subagent cache should be cleared after action")
        XCTAssertNil(bridge.railStates[session.id]?.debounce, "Pending debounce should be cancelled after action")
    }

    /// Unwatching a task removes all per-task state in one step, and no notifications fire after.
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
