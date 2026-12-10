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
                   tasks: [task("w", "Waiting", project: "p-full", attention: .waiting), task("u", "Unread", unread: true)]),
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
        XCTAssertEqual(full.attentionCount, 1)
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
        XCTAssertFalse(try XCTUnwrap(layout.section(.remote("re"))).isCollapsed)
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
        func retryAt(_ id: String) -> Date? {
            guard case let .unreachable(retryAt)? = directory.model(for: id)?.connection else { return nil }
            return retryAt
        }

        directory.startAutoConnect()
        XCTAssertEqual(directory.openModels.map(\.id), [auto.id])
        try await waitUntil { retryAt(auto.id) != nil }
        let first = try XCTUnwrap(retryAt(auto.id))
        XCTAssertEqual(first.timeIntervalSinceNow, 5, accuracy: 2)

        directory.pauseAutoConnect()
        XCTAssertNil(retryAt(auto.id))
        XCTAssertEqual(directory.model(for: auto.id)?.connection, .unreachable(retryAt: nil))

        directory.wakeAutoConnect()
        try await waitUntil { (retryAt(auto.id) ?? .distantPast) > first }
        XCTAssertEqual(try XCTUnwrap(retryAt(auto.id)).timeIntervalSinceNow, 15, accuracy: 2)
        XCTAssertEqual(directory.openModels.map(\.id), [auto.id])

        directory.reconnectNow(hostID: manual.id)
        XCTAssertEqual(directory.openModels.map(\.id), [auto.id, manual.id])

        directory.setAutoConnect(false, for: auto.id)
        XCTAssertEqual(store.host(auto.id)?.autoConnect, false)
        XCTAssertFalse(try XCTUnwrap(directory.host(auto.id)).connectsAutomatically)
        directory.setAutoConnect(true, for: manual.id)
        XCTAssertTrue(try XCTUnwrap(store.host(manual.id)).connectsAutomatically)
    }
}
