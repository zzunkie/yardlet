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

    /// (1) When facts are unchanged, the debounced re-read suppresses the notification.
    /// (2) After a real rail-reflected state change, the notification arrives exactly once.
    func testUnchangedFactsSuppressThenChangedFactsNotify() async throws {
        let session = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/rail-suppress"),
                                    runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Suppress")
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
        XCTAssertTrue(bridge.railStates[session.id]?.watching == true)

        // (1) Trigger an observable change — facts are identical, so no notification expected.
        try await model.store.updateSession(id: session.id, status: .running)
        try await waitUntil { bridge.railStates[session.id]?.watching == false }
        // Wait for the full debounce (500 ms) + reread + diff to settle.
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(railCount.value, 0, "Identical facts should suppress the notification")
        // After the suppressed re-read, observation should be re-registered for the next change.
        try await waitUntil { bridge.railStates[session.id]?.watching == true }

        // (2) Now make lastFacts stale so the re-read finds a genuine difference.
        var stale = bridge.railStates[session.id]?.lastFacts ?? RemoteRailFacts()
        stale.folderName = "__stale__"
        bridge.railStates[session.id]?.lastFacts = stale

        try await model.store.updateSession(id: session.id, status: .waitingForApproval)
        try await waitUntil(message: "Notification should fire for changed facts") {
            railCount.value > 0
        }
        XCTAssertEqual(railCount.value, 1)
    }

    /// `withObservationTracking` is one-shot: the first change disarms tracking (`watching = false`)
    /// and schedules a single 500 ms debounce; tracking only re-registers when that debounced re-read
    /// runs. Rapid observable changes during the debounce window therefore coalesce into that single
    /// re-read and produce exactly 1 notification.
    func testRapidObservableChangesCoalesceThroughDebounce() async throws {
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

        // Make lastFacts stale so the eventual re-read finds a difference.
        var stale = bridge.railStates[session.id]?.lastFacts ?? RemoteRailFacts()
        stale.folderName = "__stale__"
        bridge.railStates[session.id]?.lastFacts = stale

        // Fire 5 observable changes in rapid succession within the 500 ms debounce window.
        // The first change fires the one-shot onChange and schedules one 500 ms debounce; subsequent
        // changes occur while tracking is disarmed and are absorbed into that single debounced re-read.
        let statuses: [SessionStatus] = [.running, .waitingForApproval, .running, .ready, .running]
        for status in statuses {
            try await model.store.updateSession(id: session.id, status: status)
            try await Task.sleep(for: .milliseconds(30))
        }

        // Right after the burst: debounce should be pending, no notification yet.
        XCTAssertNotNil(bridge.railStates[session.id]?.debounce, "Debounce should be pending during the window")
        XCTAssertEqual(railCount.value, 0, "No notification should fire while debounce is pending")

        // Wait for the single coalesced notification.
        try await waitUntil(message: "Exactly one coalesced notification after debounce") {
            railCount.value == 1
        }
        // 700 ms more to confirm no additional notification arrives.
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(railCount.value, 1, "Only one notification from the coalesced burst")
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

        let result = await bridge.taskRail(taskID: id)
        XCTAssertNotNil(try? result.get(), "Unwatched taskRail should return .success(facts)")
        XCTAssertNil(bridge.railStates[session.id], "No state should be written for unwatched tasks")
        XCTAssertFalse(bridge.watchedRails.contains(session.id))
    }

    /// Terminal cache is reused within TTL for the same state key, and invalidated when the session
    /// status changes (different state key).
    func testTerminalCacheHitsWithinTTLAndInvalidatesOnStateChange() async throws {
        let session = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "/tmp/rail-cache-ttl"),
                                    runtimeExecutableURL: URL(filePath: "/tmp/codex"), title: "CacheTTL")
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
        XCTAssertNotNil(firstStateKey)

        // Re-read immediately — cache should hit (same state key, within TTL).
        bridge.railStates[session.id]?.watching = false
        _ = await bridge.taskRail(taskID: id)
        XCTAssertEqual(bridge.railStates[session.id]?.terminalCache?.at, firstCacheTime,
                        "Cache should be reused on immediate re-read with same state")

        // Change session status — different state key invalidates the cache.
        try await model.store.updateSession(id: session.id, status: .running)
        bridge.railStates[session.id]?.watching = false
        _ = await bridge.taskRail(taskID: id)
        XCTAssertNotEqual(bridge.railStates[session.id]?.terminalCache?.stateKey, firstStateKey,
                           "State key should change after session status change")
    }

    /// `railAction` invalidates caches, cancels a pending debounce, and fires `changeHandler`
    /// immediately. The cancelled debounce must not produce a second notification afterwards.
    func testRailActionInvalidatesCachesAndNotifiesImmediately() async throws {
        let session = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "/tmp/rail-action-cache"),
                                    runtimeExecutableURL: URL(filePath: "/tmp/codex"), title: "ActionCache")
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
        XCTAssertNotNil(bridge.railStates[session.id]?.terminalCache)
        let genBefore = bridge.railStates[session.id]?.cacheGeneration ?? 0

        // Trigger an observable change to create an active debounce, then make lastFacts stale.
        try await model.store.updateSession(id: session.id, status: .running)
        try await waitUntil { bridge.railStates[session.id]?.watching == false }
        XCTAssertNotNil(bridge.railStates[session.id]?.debounce, "Debounce should be active before action")
        XCTAssertNotNil(bridge.railStates[session.id]?.terminalCache, "Terminal cache should exist before action")
        var stale = bridge.railStates[session.id]?.lastFacts ?? RemoteRailFacts()
        stale.folderName = "__stale__"
        bridge.railStates[session.id]?.lastFacts = stale

        let error = await bridge.railAction(taskID: id, action: "refreshPR", targetID: nil, confirmed: false)
        XCTAssertNil(error, "refreshPR should succeed")
        XCTAssertNil(bridge.railStates[session.id]?.terminalCache, "Terminal cache should be cleared by action")
        XCTAssertNil(bridge.railStates[session.id]?.subagentCache, "Subagent cache should be cleared by action")
        XCTAssertNil(bridge.railStates[session.id]?.debounce, "Pending debounce should be cancelled by action")
        XCTAssertNil(bridge.railStates[session.id]?.reread, "Pending reread should be cancelled by action")
        let genAfter = bridge.railStates[session.id]?.cacheGeneration ?? 0
        XCTAssertGreaterThan(genAfter, genBefore, "cacheGeneration should increment")
        XCTAssertEqual(railCount.value, 1, "changeHandler should fire immediately on action")

        // Wait past the debounce window to confirm the cancelled debounce sends no second notification.
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(railCount.value, 1, "Cancelled debounce must not produce a second notification")
    }

    /// Unwatching with an active debounce removes all state and no notification fires, even after
    /// the debounce window has fully elapsed.
    func testUnwatchWithActiveDebounceRemovesAllStateCleanly() async throws {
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
        XCTAssertNotNil(bridge.railStates[session.id]?.timer)
        XCTAssertNotNil(bridge.railStates[session.id]?.lastFacts)

        // Trigger an observable change to create an active debounce.
        try await model.store.updateSession(id: session.id, status: .running)
        try await waitUntil { bridge.railStates[session.id]?.watching == false }
        XCTAssertNotNil(bridge.railStates[session.id]?.debounce, "Debounce should be active")

        final class Counter: @unchecked Sendable { var value = 0 }
        let railCount = Counter()
        bridge.setChangeHandler { if case .taskRail = $0 { railCount.value += 1 } }

        await bridge.setWatchedRailTasks(Set())
        XCTAssertFalse(bridge.watchedRails.contains(session.id))
        XCTAssertNil(bridge.railStates[session.id], "All state removed on unwatch")

        // Wait longer than the debounce window (500 ms) to confirm nothing fires.
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(railCount.value, 0, "No notifications should fire after unwatching")
    }

    /// Another Mac's Environment card names the task's place as the host's own rail does.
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
