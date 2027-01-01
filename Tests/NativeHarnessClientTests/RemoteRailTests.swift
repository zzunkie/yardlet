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

        try await model.store.updateSession(id: session.id, status: .running)
        try await waitUntil { bridge.railStates[session.id]?.watching == false }
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(railCount.value, 0, "Identical facts should suppress the notification")
        try await waitUntil { bridge.railStates[session.id]?.watching == true }

        var stale = bridge.railStates[session.id]?.lastFacts ?? RemoteRailFacts()
        stale.folderName = "__stale__"
        bridge.railStates[session.id]?.lastFacts = stale

        try await model.store.updateSession(id: session.id, status: .waitingForApproval)
        try await waitUntil(message: "Notification should fire for changed facts") {
            railCount.value > 0
        }
        XCTAssertEqual(railCount.value, 1)
    }

    func testAWatchedTaskTellsItsPullRequestWhileNoWindowShowsTheTask() async throws {
        let session = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/rail-pull-request"),
                                    runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Pull request",
                                    providerSessionID: "talk")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteRailTests")))
        let model = AppModel(store: SessionStore(sessions: [session], repository: InMemorySessionRepository(sessions: [session])),
                             runtimeSelections: RuntimeSelectionStore(defaults: defaults), restoresIndexOnLaunch: false)
        defer { Task { await model.shutdown() } }
        let address = try XCTUnwrap(URL(string: "https://github.com/o/r/pull/7"))
        let link = TaskPullRequestLink(number: 7, url: address, repository: "o/r")
        model.pullRequests.start(TaskPullRequestSources(
            scanLink: { _, _ in nil }, gitHubBranch: { _ in nil },
            gitHub: GitHubPullRequestClient(cli: FakeGitHubCLI { _, _ in throw GitHubCLIFailure.timedOut }),
            appLinks: { _ in [link] }))
        model.pullRequests.setApplicationActive(false)
        defer { model.pullRequests.stop() }
        let bridge = AppModelRemoteBridge(model: model)
        final class Counter: @unchecked Sendable { var value = 0 }
        let railCount = Counter()
        bridge.setChangeHandler { if case .taskRail = $0 { railCount.value += 1 } }
        let id = session.id.uuidString
        await bridge.setWatchedRailTasks(Set([id]))
        _ = await bridge.taskRail(taskID: id)
        try await waitUntil(message: "The pull request should be told") { railCount.value > 0 }
        let facts = try await bridge.taskRail(taskID: id).get()
        XCTAssertEqual(facts.pullRequest?.number, 7)
        await bridge.setWatchedRailTasks(Set())
    }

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
        final class Burst: @unchecked Sendable { var isOver = false }
        let burst = Burst()
        bridge.railBurstPause = {
            while !burst.isOver, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
        }
        let id = session.id.uuidString

        await bridge.setWatchedRailTasks(Set([id]))
        _ = await bridge.taskRail(taskID: id)

        var stale = bridge.railStates[session.id]?.lastFacts ?? RemoteRailFacts()
        stale.folderName = "__stale__"
        bridge.railStates[session.id]?.lastFacts = stale

        let statuses: [SessionStatus] = [.running, .waitingForApproval, .running, .ready, .running]
        for status in statuses {
            try await model.store.updateSession(id: session.id, status: status)
            try await Task.sleep(for: .milliseconds(30))
        }

        XCTAssertNotNil(bridge.railStates[session.id]?.debounce, "Debounce should be pending during the window")
        XCTAssertEqual(railCount.value, 0, "No notification should fire while debounce is pending")
        burst.isOver = true

        try await waitUntil(message: "Exactly one coalesced notification after debounce") {
            railCount.value == 1
        }
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(railCount.value, 1, "Only one notification from the coalesced burst")
    }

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

        bridge.railStates[session.id]?.watching = false
        _ = await bridge.taskRail(taskID: id)
        XCTAssertEqual(bridge.railStates[session.id]?.terminalCache?.at, firstCacheTime,
                        "Cache should be reused on immediate re-read with same state")

        try await model.store.updateSession(id: session.id, status: .running)
        bridge.railStates[session.id]?.watching = false
        _ = await bridge.taskRail(taskID: id)
        XCTAssertNotEqual(bridge.railStates[session.id]?.terminalCache?.stateKey, firstStateKey,
                           "State key should change after session status change")
    }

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

        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(railCount.value, 1, "Cancelled debounce must not produce a second notification")
    }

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

        try await model.store.updateSession(id: session.id, status: .running)
        try await waitUntil { bridge.railStates[session.id]?.watching == false }
        XCTAssertNotNil(bridge.railStates[session.id]?.debounce, "Debounce should be active")

        final class Counter: @unchecked Sendable { var value = 0 }
        let railCount = Counter()
        bridge.setChangeHandler { if case .taskRail = $0 { railCount.value += 1 } }

        await bridge.setWatchedRailTasks(Set())
        XCTAssertFalse(bridge.watchedRails.contains(session.id))
        XCTAssertNil(bridge.railStates[session.id], "All state removed on unwatch")

        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(railCount.value, 0, "No notifications should fire after unwatching")
    }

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
