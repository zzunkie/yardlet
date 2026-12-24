import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class MultiHostSidebarTests: XCTestCase {
    private let hello = RemoteHandshakeHello(name: "Client", platform: "macos", appVersion: "test")

    private func task(_ id: String, _ title: String, project: String? = nil, unread: Bool = false, pinned: Bool = false,
                      attention: RemoteAttention = .idle, at time: Int64 = 1_800_000_000_000) -> RemoteTask {
        RemoteTask(id: id, title: title, harness: "codex", harnessName: "Codex", projectId: project,
                   attention: attention, unread: unread, pinned: pinned, lastActivityAt: time)
    }

    private func local(_ tasks: [RemoteTask] = []) -> MultiHostSidebarProjection.LocalHost {
        let mirror = RemoteSidebarMirror(hostID: "local", projects: [], tasks: tasks)
        let layout = SidebarProjection.layout(visibleGroups: mirror.groups, allGroups: mirror.groups, chats: mirror.chats,
                                              splits: [], isFiltering: false)
        return .init(name: "Studio", os: .mac, layout: layout, sessions: mirror.sessions)
    }

    private func remote(_ id: String, _ name: String, os: DesktopHostOS = .mac,
                        connection: DesktopHostConnectionState = .connected,
                        capabilities: DesktopHostCapabilities, tasks: [RemoteTask] = [],
                        cachedAt: Date? = nil) -> MultiHostSidebarProjection.RemoteHost {
        let projects = [RemoteProject(id: "p-\(id)", name: "App", kind: .project)]
        return .init(id: id, name: name, os: os, connection: connection, capabilities: capabilities,
                     sidebar: RemoteSidebarMirror(hostID: id, projects: projects, tasks: tasks), cachedAt: cachedAt)
    }

    private var fullAccess: DesktopHostCapabilities {
        DesktopHostCapabilities(canStartTasks: true, canManageTasks: true, offersHostSettings: true,
                                offersTerminalPanel: true, offersBrowserPanel: true)
    }

    func testOneMachineKeepsTheSingleHostSidebar() {
        let layout = MultiHostSidebarProjection.layout(local: local([task("a", "Alpha", pinned: true)]), remotes: [])
        XCTAssertFalse(layout.showsHostSections)
        XCTAssertFalse(layout.showsConnectAnotherRow)
        XCTAssertEqual(layout.sections.map(\.host), [.local])
        XCTAssertFalse(layout.sections[0].isCollapsed)
        XCTAssertEqual(layout.pinnedRows.map(\.hostBadge), [nil])
    }

    func testPairedHostsFollowThisComputerWithTheirOwnGates() throws {
        let basic = DesktopHostCapabilities(canStartTasks: true)
        let linux = DesktopHostCapabilities(canStartTasks: true, offersHostSettings: true, offersTerminalPanel: true)
        let windows = DesktopHostCapabilities(offersHostSettings: true)
        let layout = MultiHostSidebarProjection.layout(local: local(), remotes: [
            remote("full", "MacBook Pro", capabilities: fullAccess,
                   tasks: [task("w", "Waiting", project: "p-full", attention: .waiting), task("u", "Unread", unread: true, attention: .unread)]),
            remote("basic", "Office Mac", capabilities: basic),
            remote("linux", "Build box", os: .linux, capabilities: linux),
            remote("win", "Game PC", os: .windows, capabilities: windows)
        ], collapsed: ["host:remote:basic": true])

        XCTAssertTrue(layout.showsHostSections)
        XCTAssertTrue(layout.showsConnectAnotherRow)
        XCTAssertEqual(layout.sections.map(\.host), [.local, .remote("full"), .remote("basic"), .remote("linux"), .remote("win")])
        XCTAssertEqual(Set(layout.sections.map(\.disclosureKey)).count, 5)
        XCTAssertEqual(layout.sections.map(\.isCollapsed), [false, false, true, false, false])

        let full = try XCTUnwrap(layout.section(.remote("full")))
        XCTAssertEqual(full.unreadCount, 1)
        XCTAssertEqual(full.attentionCount, 2)
        XCTAssertTrue(full.offersNewTask)
        XCTAssertTrue(full.offersHostSettings)
        XCTAssertEqual(full.layout.sections.first?.group.displayName, "App")
        XCTAssertEqual(full.layout.chats?.allRows.map(\.title), ["Unread"])

        let office = try XCTUnwrap(layout.section(.remote("basic")))
        XCTAssertTrue(office.offersNewTask)
        XCTAssertFalse(office.offersHostSettings)
        XCTAssertTrue(try XCTUnwrap(layout.section(.remote("linux"))).offersHostSettings)
        let pc = try XCTUnwrap(layout.section(.remote("win")))
        XCTAssertFalse(pc.offersNewTask)
        XCTAssertEqual(layout.newTaskHosts.first { $0.host == .remote("win") }?.unavailable, .cannotStartTasks)
    }

    func testOfflineAndReconnectingHostsCannotStartTasks() throws {
        let seen = Date(timeIntervalSince1970: 1_800_000_000)
        let layout = MultiHostSidebarProjection.layout(local: local(), remotes: [
            remote("off", "MacBook Pro", connection: .offline, capabilities: fullAccess,
                   tasks: [task("u", "Last title", unread: true, attention: .waiting)], cachedAt: seen),
            remote("re", "Mini", connection: .reconnecting, capabilities: fullAccess)
        ])
        let offline = try XCTUnwrap(layout.section(.remote("off")))
        XCTAssertTrue(offline.isCollapsed)
        XCTAssertEqual(offline.cachedAt, seen)
        XCTAssertEqual(offline.unreadCount, 0)
        XCTAssertEqual(offline.attentionCount, 0)
        XCTAssertFalse(offline.offersNewTask)
        XCTAssertFalse(offline.offersHostSettings)
        XCTAssertEqual(offline.sessions.map(\.title), ["Last title"])
        XCTAssertEqual(offline.connectionNote, L10n.string("Offline"))
        let reconnecting = try XCTUnwrap(layout.section(.remote("re")))
        XCTAssertFalse(reconnecting.isCollapsed)
        XCTAssertEqual(reconnecting.connectionNote, L10n.string("Reconnecting…"))
        XCTAssertEqual(layout.newTaskHosts.map(\.unavailable), [nil, .offline, .reconnecting])
        XCTAssertEqual(layout.newTaskHosts.map(\.isAvailable), [true, false, false])
    }

    func testPinnedAndSearchRowsNameTheirRemoteHost() {
        let layout = MultiHostSidebarProjection.layout(local: local([task("l", "Fix login", pinned: true)]), remotes: [
            remote("mbp", "MacBook Pro", capabilities: fullAccess, tasks: [
                task("r1", "Fix login on phone", pinned: true, at: 1_800_000_100_000),
                task("r2", "Fix logout", at: 1_800_000_200_000)
            ]),
            remote("off", "Mini", connection: .offline, capabilities: fullAccess,
                   tasks: [task("r3", "Fix login offline", pinned: true)])
        ])
        XCTAssertEqual(layout.pinnedRows.map(\.session.title), ["Fix login", "Fix login on phone", "Fix login offline"])
        XCTAssertEqual(layout.pinnedRows.map(\.hostBadge), [nil, "MacBook Pro", "Mini"])
        XCTAssertEqual(layout.pinnedRows.map(\.isOffline), [false, false, true])
        XCTAssertEqual(layout.pinnedRows[1].key,
                       DesktopTaskKey(host: .remote("mbp"), sessionID: RemoteSidebarMirror.sessionID(for: "r1")))

        let found = layout.searchRows(matching: "login")
        XCTAssertEqual(found.map(\.session.title), ["Fix login", "Fix login on phone", "Fix login offline"])
        XCTAssertEqual(found.map(\.hostBadge), [nil, "MacBook Pro", "Mini"])
        XCTAssertEqual(layout.searchRows(matching: "log").map(\.session.title).prefix(3),
                       ["Fix login", "Fix logout", "Fix login on phone"])
        XCTAssertTrue(layout.searchRows(matching: "  ").isEmpty)
        let inside = layout.searchRows(matching: "said in the conversation") { _, _ in true }
        XCTAssertFalse(inside.isEmpty)
        XCTAssertTrue(inside.allSatisfy { $0.key.host == .local }, "only this computer's conversations are read")
    }

    func testSidebarCacheRoundTripsListsAndSkipsUnreadableOnes() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "sidebar-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let saved = Date(timeIntervalSince1970: 1_800_000_000)
        var waiting = task("t1", "Ship it", project: "p1", unread: true, attention: .waiting)
        waiting.pendingSummary = "Run rm?"
        waiting.answerLine = "Done"
        waiting.running = true
        var list = RemoteHostCache.List()
        list.projects = [RemoteProject(id: "p1", name: "Site", kind: .project)]
        list.tasks = [waiting]
        list.savedAt = saved
        for (hostID, data) in [("good", try JSONEncoder().encode(list)), ("broken", Data("{not json".utf8))] {
            let folder = try XCTUnwrap(RemoteHostCache.folder(in: root, hostID: hostID))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appending(path: "list.json"))
        }

        let loaded = await RemoteSidebarCache.load(in: root, hostIDs: ["good", "broken", "missing", "../x"])
        XCTAssertEqual(Array(loaded.keys), ["good"])
        let snapshot = try XCTUnwrap(loaded["good"])
        XCTAssertEqual(snapshot.savedAt, saved)
        XCTAssertEqual(snapshot.mirror.groups.map(\.displayName), ["Site"])
        let session = try XCTUnwrap(snapshot.mirror.sessions.first)
        XCTAssertEqual(session.title, "Ship it")
        XCTAssertTrue(session.hasUnreadUpdate)
        XCTAssertNotEqual(session.status, .running)
        XCTAssertNil(snapshot.mirror.answerLines[session.id])
        XCTAssertNil(snapshot.mirror.details[session.id])
    }

    func testDirectoryShowsCachedHostsAndForgetDeletesTheirCache() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "sidebar-dir-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RemoteHostStore(fileURL: nil)
        let keys = RemoteMemoryClientKeys()
        let host = RemoteSavedHost(name: "MacBook Pro", hostKey: RemoteKeyPair.generate().publicKey, direct: [])
        store.save(host)
        keys.save(RemoteKeyPair.generate(), hostID: host.id)
        var list = RemoteHostCache.List()
        list.tasks = [task("t1", "Cached task")]
        let folder = try XCTUnwrap(RemoteHostCache.folder(in: root, hostID: host.id))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(list).write(to: folder.appending(path: "list.json"))

        let directory = RemoteHostDirectory(store: store, keys: keys, hello: hello, cacheRoot: root)
        try await waitUntil { directory.cachedSidebars[host.id] != nil }
        let shown = try XCTUnwrap(directory.sidebarHosts.first)
        XCTAssertEqual(shown.connection, .offline)
        XCTAssertEqual(shown.sidebar.sessions.map(\.title), ["Cached task"])
        XCTAssertFalse(shown.capabilities.canStartTasks)

        await directory.forget(host.id)
        XCTAssertNil(directory.cachedSidebars[host.id])
        XCTAssertTrue(directory.sidebarHosts.isEmpty)
        try await waitUntil { !FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) }
    }

    func testOfflineRetriesBackOffToFiveMinutes() {
        XCTAssertEqual((0..<8).map(RemoteHostDirectory.retryDelay(afterFailures:)), [5, 15, 30, 60, 180, 300, 300, 300])
        XCTAssertEqual(RemoteHostConnection.Timing.desktop.backoff, RemoteHostDirectory.offlineBackoff)
    }

    func testAutoConnectSkipsOptOutPausesForSleepAndChecksOnceOnWake() async throws {
        let store = RemoteHostStore(fileURL: nil)
        let keys = RemoteMemoryClientKeys()
        let auto = RemoteSavedHost(name: "Auto", hostKey: RemoteKeyPair.generate().publicKey, direct: [])
        var manual = RemoteSavedHost(name: "Manual", hostKey: RemoteKeyPair.generate().publicKey, direct: [])
        manual.autoConnect = false
        for host in [auto, manual] {
            store.save(host)
            keys.save(RemoteKeyPair.generate(), hostID: host.id)
        }
        let directory = RemoteHostDirectory(store: store, keys: keys, hello: hello)
        defer { for host in [auto, manual] { directory.close(host.id) } }
        func connection(_ id: String) -> RemoteHostModel.Connection? {
            directory.openModels.first { $0.id == id }?.connection
        }
        func retryAt(_ id: String) -> Date? {
            guard case let .unreachable(retryAt)? = connection(id) else { return nil }
            return retryAt
        }

        directory.startAutoConnect()
        XCTAssertEqual(directory.openModels.map(\.id), [auto.id])
        try await waitUntil { retryAt(auto.id) != nil }
        let first = try XCTUnwrap(retryAt(auto.id))
        XCTAssertEqual(first.timeIntervalSinceNow, 5, accuracy: 2)

        directory.pauseAutoConnect()
        directory.wakeAutoConnect()
        try await waitUntil { (retryAt(auto.id) ?? .distantPast) > first }
        XCTAssertEqual(try XCTUnwrap(retryAt(auto.id)).timeIntervalSinceNow, 15, accuracy: 2)

        directory.pauseAutoConnect()
        XCTAssertEqual(connection(auto.id), .unreachable(retryAt: nil))
        XCTAssertEqual(directory.sidebarHosts.map(\.connection), [.offline, .offline])

        directory.reconnectNow(hostID: manual.id)
        XCTAssertEqual(directory.openModels.map(\.id), [auto.id, manual.id])
        XCTAssertEqual(directory.sidebarHosts.map(\.id), [auto.id, manual.id])
        try await waitUntil { connection(manual.id) == .unreachable(retryAt: nil) }
        directory.wakeAutoConnect()
        try await waitUntil { retryAt(auto.id) != nil }
        XCTAssertEqual(directory.openModels.first { $0.id == manual.id }?.isReconnectPaused, true)

        directory.setAutoConnect(false, for: auto.id)
        XCTAssertEqual(store.host(auto.id)?.autoConnect, false)
        XCTAssertFalse(try XCTUnwrap(directory.host(auto.id)).connectsAutomatically)
        XCTAssertEqual(directory.openModels.first { $0.id == auto.id }?.isReconnectPaused, true)
        directory.setAutoConnect(true, for: manual.id)
        XCTAssertTrue(try XCTUnwrap(store.host(manual.id)).connectsAutomatically)
        XCTAssertEqual(directory.openModels.first { $0.id == manual.id }?.isReconnectPaused, false)
    }

    func testPausedConnectionIgnoresStartAndDiscoveryUntilResumed() async throws {
        let connection = RemoteHostConnection(target: RemoteHostTarget(hostKey: RemoteKeyPair.generate().publicKey, direct: []),
                                              clientKey: RemoteKeyPair.generate(), hello: hello, timing: .desktop)
        var states = connection.inbound.makeAsyncIterator()
        await connection.pause()
        await connection.start()
        let afterStart = await connection.hasScheduledAttempt
        XCTAssertFalse(afterStart)
        await connection.discovered(["127.0.0.1:9"])
        let afterDiscovery = await connection.hasScheduledAttempt
        XCTAssertFalse(afterDiscovery)
        await connection.resume()
        guard case .state(.connecting)? = await states.next() else { return XCTFail("Resuming did not connect") }
        guard case .state(.waiting)? = await states.next() else { return XCTFail("The attempt did not end") }
        await connection.stop()
    }

    func testOfflineHostDropsLiveStateFromItsLastList() throws {
        var running = task("t1", "Deploy", attention: .waiting)
        running.running = true
        running.indicator = .awaitingApproval
        running.pendingSummary = "Allow deploy?"
        running.answerLine = "Working"
        let seen = Date(timeIntervalSince1970: 1_800_000_000)
        let saved = RemoteSavedHost(name: "MacBook Pro", hostKey: RemoteKeyPair.generate().publicKey, direct: [],
                                    lastConnectedAt: seen)
        let live = RemoteSidebarMirror(hostID: saved.id, projects: [], tasks: [running])
        XCTAssertNotNil(live.details[RemoteSidebarMirror.sessionID(for: "t1")])
        let last = RemoteSidebarSnapshot(hostID: saved.id, projects: [], tasks: [running], savedAt: nil)

        let host = RemoteHostDirectory.sidebarHost(saved, state: .reconnecting, live: (live, fullAccess), cached: last)
        XCTAssertEqual(host.cachedAt, seen)
        XCTAssertFalse(host.capabilities.canStartTasks)
        let session = try XCTUnwrap(host.sidebar.sessions.first)
        XCTAssertNotEqual(session.status, .running)
        XCTAssertNotEqual(session.status, .waitingForApproval)
        XCTAssertTrue(host.sidebar.details.isEmpty)
        XCTAssertTrue(host.sidebar.answerLines.isEmpty)

        let connected = RemoteHostDirectory.sidebarHost(saved, state: .connected, live: (live, fullAccess), cached: last)
        XCTAssertNil(connected.cachedAt)
        XCTAssertEqual(connected.sidebar, live)
    }

    func testCachedListKeepsTheNewestThousandTasks() {
        let tasks = (0...RemoteSidebarSnapshot.maxTasks).map { task("t\($0)", "Task \($0)", at: Int64($0)) }
        let snapshot = RemoteSidebarSnapshot(hostID: "h", projects: [], tasks: tasks.shuffled(), savedAt: nil)
        XCTAssertEqual(snapshot.mirror.sessions.count, RemoteSidebarSnapshot.maxTasks)
        XCTAssertFalse(snapshot.mirror.sessions.contains { $0.title == "Task 0" })
        XCTAssertTrue(snapshot.mirror.sessions.contains { $0.title == "Task \(RemoteSidebarSnapshot.maxTasks)" })
    }

    func testFilesFromEarlierBuildsStillDecode() throws {
        let host = RemoteSavedHost(name: "Mini", hostKey: RemoteKeyPair.generate().publicKey, direct: [])
        let hostJSON = try JSONEncoder().encode(host)
        XCTAssertFalse(String(decoding: hostJSON, as: UTF8.self).contains("autoConnect"))
        XCTAssertTrue(try JSONDecoder().decode(RemoteSavedHost.self, from: hostJSON).connectsAutomatically)

        let list = Data(#"{"projects":[],"tasks":[{"id":"t1","title":"Old","harness":"codex","harnessName":"Codex","attention":"idle","unread":false,"running":false,"pinned":false,"lastActivityAt":1}],"conversations":[]}"#.utf8)
        let decoded = try JSONDecoder().decode(RemoteHostCache.List.self, from: list)
        XCTAssertNil(decoded.savedAt)
        let seen = Date(timeIntervalSince1970: 1_800_000_000)
        let saved = RemoteSavedHost(name: "Mini", hostKey: RemoteKeyPair.generate().publicKey, direct: [], lastConnectedAt: seen)
        let snapshot = RemoteSidebarSnapshot(hostID: saved.id, projects: decoded.projects, tasks: decoded.tasks,
                                             savedAt: decoded.savedAt)
        let shown = RemoteHostDirectory.sidebarHost(saved, state: .offline, live: nil, cached: snapshot)
        XCTAssertEqual(shown.cachedAt, seen)
        XCTAssertEqual(shown.sidebar.sessions.map(\.title), ["Old"])
    }

    func testCountsSkipParentReadTasksAndPinnedKeepsFamilies() {
        let parentID = UUID().uuidString
        var child = task(UUID().uuidString, "Child step", pinned: true, at: 1_800_000_100_000)
        child.parentTaskId = parentID
        var seenChild = task(UUID().uuidString, "Seen by parent", unread: true, pinned: true)
        seenChild.parentTaskId = parentID
        let tasks = [task(parentID, "Parent", pinned: true), child, seenChild,
                     task(UUID().uuidString, "New", unread: true, attention: .unread)]
        let layout = MultiHostSidebarProjection.layout(local: local(tasks), remotes: [
            remote("mbp", "MacBook Pro", capabilities: fullAccess, tasks: tasks)
        ])
        for section in layout.sections {
            XCTAssertEqual(section.unreadCount, 1)
            XCTAssertEqual(section.attentionCount, 1)
        }
        XCTAssertEqual(layout.pinnedRows.filter { $0.key.host == .local }.map(\.session.title).sorted(),
                       ["Child step", "Parent", "Seen by parent"])
        XCTAssertEqual(layout.pinnedRows.filter { $0.key.host == .remote("mbp") }.count, 3)
    }

    func testSameNamedAndEmptyHostsStayApart() throws {
        let layout = MultiHostSidebarProjection.layout(local: local(), remotes: [
            remote("a", "Mac mini", capabilities: fullAccess, tasks: [task("same", "Build", pinned: true)]),
            remote("b", "Mac mini", capabilities: fullAccess, tasks: [task("same", "Build", pinned: true)]),
            .init(id: "empty", name: "New Mac", connection: .connected, capabilities: fullAccess, sidebar: RemoteSidebarMirror())
        ])
        XCTAssertEqual(layout.sections.map(\.disclosureKey),
                       ["host:local", "host:remote:a", "host:remote:b", "host:remote:empty"])
        XCTAssertEqual(Set(layout.pinnedRows.map(\.key)).count, 2)
        XCTAssertEqual(layout.pinnedRows.map(\.hostBadge), ["Mac mini", "Mac mini"])
        XCTAssertEqual(Set(layout.searchRows(matching: "Build").map(\.id)).count, 2)
        let empty = try XCTUnwrap(layout.section(.remote("empty")))
        XCTAssertTrue(empty.sessions.isEmpty)
        XCTAssertTrue(empty.layout.rows.isEmpty)
        XCTAssertNil(empty.layout.chats)
        XCTAssertEqual(empty.unreadCount, 0)
        XCTAssertTrue(empty.offersNewTask)
    }
}
