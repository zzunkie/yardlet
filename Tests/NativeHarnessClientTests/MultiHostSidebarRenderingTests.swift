import AppKit
import Observation
import SwiftUI
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote
@testable import YardletRemoteFixtureSupport

@MainActor
final class MultiHostSidebarRenderingTests: XCTestCase {
    private let hello = RemoteHandshakeHello(name: "Studio", platform: "macos", appVersion: "test")
    private let monitor = TaskResourceMonitor(table: FakeProcessTable())
    private let pullRequests = TaskPullRequestMonitor()
    private let folder = URL(filePath: "/tmp/multi-host-qa/yardlet", directoryHint: .isDirectory)

    private func localSessions() -> [SessionRecord] {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        return [("Ship the sidebar", true, false), ("Review the release notes", false, true), ("Fix the flaky test", false, false)]
            .enumerated().map { index, task in
                SessionRecord(harness: index == 1 ? .codex : .claudeCode, workspaceURL: folder,
                              runtimeExecutableURL: URL(filePath: "/tmp/agent"), title: task.0, titleOrigin: .provider,
                              updatedAt: now.addingTimeInterval(Double(-index) * 60), hasUnreadUpdate: task.2,
                              isPinned: task.1)
            }
    }

    private func sidebar(hosts: MultiHostSidebarContext?, disclosure: SidebarDisclosureStore,
                         searchText: String = "", grouping: SidebarGrouping? = nil,
                         allPinned: Bool = false) -> some View {
        let projects = ProjectStore()
        _ = projects.ensureProject(forRoot: folder, name: "Yardlet")
        let sessions = localSessions().map { session in
            var session = session
            if allPinned { session.isPinned = true }
            return session
        }
        let groups = projects.visibleGroups(sessions: sessions)
        let layout = SidebarProjection.layout(visibleGroups: groups, allGroups: groups, splits: [], isFiltering: false,
                                              disclosure: disclosure.disclosure,
                                              state: grouping == .state ? { _ in .idle } : nil)
        return TaskSidebar(layout: layout, allGroups: groups, isRestoring: false, selection: .home,
            searchText: .constant(searchText), grouping: grouping.map { .constant($0) }, onNewTask: {}, onActivate: { _ in }, onNewTaskInProject: { _ in },
            projects: projects, onEditProject: { _ in }, onArchiveProjectChats: { _ in }, onRemoveProject: { _ in },
            onTogglePinned: { _ in }, onArchive: { _ in }, onDelete: { _ in }, onRename: { _ in }, onMarkRead: { _ in },
            disclosure: disclosure, hosts: hosts)
            .environment(monitor)
            .environment(pullRequests)
            .tint(Color.primary)
    }

    private func disclosure(_ name: String) throws -> SidebarDisclosureStore {
        SidebarDisclosureStore(defaults: try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite(name))))
    }

    private func render(_ name: String, size: NSSize, _ view: some View) throws -> [WindowlessRender.Capture] {
        let directory = try WindowlessRender.directory("multi-host-qa")
        let captures = try WindowlessRender.hostedInBothAppearances(name, in: directory, size: size) { appearance in
            view
                .environment(\.colorScheme, appearance.colorScheme)
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(ParityTheme.sidebar)
        }
        for capture in captures { XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 6)) }
        return captures
    }

    private func labels(_ view: some View, size: NSSize) -> [String] {
        let host = WindowlessRender.Host(view.frame(width: size.width, height: size.height, alignment: .top), size: size)
        defer { host.close() }
        host.settle()
        return host.accessibilityElements().map(\.label)
    }

    private func pair(_ stack: LoopbackStack, name: String, in directory: RemoteHostDirectory) async throws -> RemoteHostModel {
        let ticket = await stack.server.openPairing()
        let link = try XCTUnwrap(RemoteSecurePairingURL(macKey: stack.identity.noise.publicKey, secret: ticket.secret,
                                                        name: name, hosts: ["127.0.0.1:\(stack.port)"]).url)
        let paired = try await directory.pair(link: link.absoluteString)
        let model = try XCTUnwrap(directory.model(for: paired.id))
        try await waitUntil { model.hasSnapshot && model.isConnected }
        return model
    }

    private func offlineHost(_ name: String, tasks: [RemoteTask], in store: RemoteHostStore, keys: RemoteMemoryClientKeys,
                             cacheRoot: URL) throws -> RemoteSavedHost {
        let host = RemoteSavedHost(name: name, hostKey: RemoteKeyPair.generate().publicKey, direct: [])
        store.save(host)
        keys.save(RemoteKeyPair.generate(), hostID: host.id)
        var list = RemoteHostCache.List()
        list.projects = [RemoteProject(id: UUID().uuidString, name: "Game", kind: .project)]
        list.tasks = tasks.map { task in
            var task = task
            task.projectId = list.projects[0].id
            return task
        }
        let folder = try XCTUnwrap(RemoteHostCache.folder(in: cacheRoot, hostID: host.id))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(list).write(to: folder.appending(path: "list.json"))
        return host
    }

    func testSidebarWithoutPairedComputersDrawsExactlyAsBefore() throws {
        let size = NSSize(width: ParityTheme.sidebarWidth, height: 360)
        let empty = RemoteHostDirectory(store: RemoteHostStore(fileURL: nil), keys: RemoteMemoryClientKeys(), hello: hello)
        let store = try disclosure("MultiHostNone")
        let before = try render("multi-host-none-before", size: size, sidebar(hosts: nil, disclosure: store))
        let after = try render("multi-host-none", size: size,
                               sidebar(hosts: MultiHostSidebarContext(directory: empty, disclosure: store), disclosure: store))
        for (old, new) in zip(before, after) {
            XCTAssertEqual(old.bitmap.tiffRepresentation, new.bitmap.tiffRepresentation,
                           "The sidebar changed although no computer is paired")
        }
        let shown = labels(sidebar(hosts: MultiHostSidebarContext(directory: empty, disclosure: store), disclosure: store),
                           size: size)
        XCTAssertFalse(shown.contains(L10n.string("This Mac")))
        XCTAssertFalse(shown.contains(L10n.string("Connect another computer…")))
    }

    func testSidebarListsThisMacThenEachPairedComputer() async throws {
        let cacheRoot = FileManager.default.temporaryDirectory.appending(path: "multi-host-qa-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cacheRoot) }
        let store = RemoteHostStore(fileURL: nil)
        let keys = RemoteMemoryClientKeys()
        let offline = try offlineHost("Gaming PC with a long name", tasks: [
            RemoteTask(id: UUID().uuidString, title: "Profile the shader cache", harness: "codex", harnessName: "Codex",
                       projectId: nil, attention: .idle, pinned: true, lastActivityAt: 1_800_000_000_000),
            RemoteTask(id: UUID().uuidString, title: "Update the controller bindings", harness: "claude-code",
                       harnessName: "Claude Code", projectId: nil, attention: .idle, lastActivityAt: 1_799_999_000_000)
        ], in: store, keys: keys, cacheRoot: cacheRoot)
        let directory = RemoteHostDirectory(store: store, keys: keys, hello: hello, cacheRoot: cacheRoot)
        try await waitUntil { directory.cachedSidebars[offline.id] != nil }
        let stack = try await LoopbackStack(name: "MacBook Pro", bridge: RemoteFixtureBridge(speed: 1))
        defer { stack.stop() }
        let model = try await pair(stack, name: "MacBook Pro", in: directory)
        defer { directory.close(model.id) }

        let disclosure = try disclosure("MultiHostSections")
        let context = MultiHostSidebarContext(
            directory: directory, disclosure: disclosure,
            shownRemote: RemoteTaskRef(hostID: model.id, taskID: try XCTUnwrap(UUID(uuidString: RemoteFixtureBridge.ID.history))))
        let size = NSSize(width: ParityTheme.sidebarWidth, height: 1100)
        _ = try render("multi-host-sections", size: size, sidebar(hosts: context, disclosure: disclosure))
        let shown = labels(sidebar(hosts: context, disclosure: disclosure), size: size)
        let thisMac = try XCTUnwrap(shown.firstIndex(of: L10n.string("This Mac")), shown.description)
        let connect = try XCTUnwrap(shown.firstIndex(of: L10n.string("Connect another computer…")), shown.description)
        for name in ["MacBook Pro", "Gaming PC with a long name"] {
            let index = try XCTUnwrap(shown.firstIndex(of: name), shown.description)
            XCTAssertTrue(thisMac < index && index < connect, shown.description)
        }
        XCTAssertFalse(shown.contains("Update the controller bindings"), "An offline computer starts collapsed")
        XCTAssertTrue(shown.contains { $0.hasPrefix("Profile the shader cache") }, "Pinned rows include offline computers")

        HostDisclosure.toggle(.remote(offline.id), isCollapsed: true, in: disclosure)
        _ = try render("multi-host-offline-open", size: size, sidebar(hosts: context, disclosure: disclosure))
        let opened = labels(sidebar(hosts: context, disclosure: disclosure), size: size)
        XCTAssertTrue(opened.contains { $0.hasPrefix("Update the controller bindings") }, opened.description)
        XCTAssertTrue(opened.contains(L10n.string("Reconnect")), opened.description)

        HostDisclosure.toggle(.remote(offline.id), isCollapsed: false, in: disclosure)
        HostDisclosure.toggle(.local, isCollapsed: false, in: disclosure)
        let searchSize = NSSize(width: ParityTheme.sidebarWidth, height: 700)
        _ = try render("multi-host-this-mac-closed", size: searchSize,
                       sidebar(hosts: context, disclosure: disclosure, searchText: "release"))
        let searched = labels(sidebar(hosts: context, disclosure: disclosure, searchText: "release"), size: searchSize)
        XCTAssertFalse(searched.contains { $0.hasPrefix("Profile the shader cache") }, "Search filters remote pinned rows")
        XCTAssertTrue(searched.contains { $0.hasPrefix("Review the release notes") }, "Search shows a closed This Mac's matches")
        XCTAssertFalse(searched.contains(L10n.string("No matching tasks.")), searched.description)
        let offlineMatch = labels(sidebar(hosts: context, disclosure: disclosure, searchText: "controller"), size: searchSize)
        XCTAssertTrue(offlineMatch.contains { $0.hasPrefix("Update the controller bindings") },
                      "Search shows a collapsed offline computer's matches")

        let scoped = try self.disclosure("MultiHostChats")
        scoped.showMore(RemoteHostSidebarRows.chatsKey("a"))
        XCTAssertEqual(RemoteHostSidebarRows.disclosure("a", in: scoped).revealedPages[SidebarChats.disclosureKey], 1)
        XCTAssertNil(RemoteHostSidebarRows.disclosure("b", in: scoped).revealedPages[SidebarChats.disclosureKey])
        XCTAssertNil(scoped.disclosure.revealedPages[SidebarChats.disclosureKey])

        let headers = VStack(alignment: .leading, spacing: 0) {
            ForEach([DesktopHostConnectionState.connected, .reconnecting, .offline], id: \.title) { state in
                HostSidebarHeader(section: MultiHostSidebarProjection.Section(
                    host: .remote(state.title), name: "Build server in the office", os: .linux, connection: state,
                    autoConnect: state != .offline, isCollapsed: state == .offline, unreadCount: 2, attentionCount: 1,
                    canStartTasks: true, hasHostSettings: true, layout: .init(), sessions: []),
                    subtitle: state == .connected ? nil : state.title, onToggle: {})
            }
        }
        _ = try render("multi-host-headers", size: NSSize(width: ParityTheme.sidebarWidth, height: 160), headers)
    }

    func testTheGroupingMenuStaysWhenNothingIsListedUnderIt() async throws {
        NewDesign.isOn = true
        defer { NewDesign.isOn = false }
        let size = NSSize(width: ParityTheme.sidebarWidth, height: 520)
        let groupBy = L10n.string("Group by")
        let pinned = try disclosure("GroupingAllPinned")
        let statesEmpty = sidebar(hosts: nil, disclosure: pinned, grouping: .state, allPinned: true)
        _ = try render("grouping-states-empty", size: size, statesEmpty)
        XCTAssertTrue(labels(statesEmpty, size: size).contains(groupBy), "Every task pinned leaves no state to hold the menu")

        let cacheRoot = FileManager.default.temporaryDirectory.appending(path: "grouping-qa-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cacheRoot) }
        let store = RemoteHostStore(fileURL: nil)
        let keys = RemoteMemoryClientKeys()
        let offline = try offlineHost("Gaming PC", tasks: [], in: store, keys: keys, cacheRoot: cacheRoot)
        let directory = RemoteHostDirectory(store: store, keys: keys, hello: hello, cacheRoot: cacheRoot)
        try await waitUntil { directory.cachedSidebars[offline.id] != nil }
        let closed = try disclosure("GroupingThisMacClosed")
        HostDisclosure.toggle(.local, isCollapsed: false, in: closed)
        for grouping in [SidebarGrouping.state, .project] {
            let view = sidebar(hosts: MultiHostSidebarContext(directory: directory, disclosure: closed), disclosure: closed,
                               grouping: grouping)
            _ = try render("grouping-this-mac-closed-\(grouping)", size: size, view)
            let shown = labels(view, size: size)
            XCTAssertTrue(shown.contains(L10n.string("This Mac")), shown.description)
            XCTAssertTrue(shown.contains(groupBy), "A closed This Mac keeps the menu in its header: \(shown)")
        }
    }

    func testInlineRemoteTaskNamesItsComputerInTheHeader() async throws {
        let directory = RemoteHostDirectory(store: RemoteHostStore(fileURL: nil), keys: RemoteMemoryClientKeys(), hello: hello)
        let stack = try await LoopbackStack(name: "MacBook Pro", bridge: RemoteFixtureBridge(speed: 1))
        defer { stack.stop() }
        let model = try await pair(stack, name: "MacBook Pro", in: directory)
        defer { directory.close(model.id) }
        let ref = RemoteTaskRef(hostID: model.id, taskID: try XCTUnwrap(UUID(uuidString: RemoteFixtureBridge.ID.history)))
        let hosts = RemoteInlineHosts()
        let titleBar = RemoteTitleBarContext(isSidebarVisible: true, toggleSidebar: {}, newTask: {},
                                             banner: AnyView(EmptyView()), tabs: nil)
        let view = RemoteInlineTaskView(ref: ref, directory: directory, hosts: hosts, titleBar: titleBar)
            .environment(\.yardletSendFeedback, YardletSendFeedbackAction { _ in })
        let size = NSSize(width: 1000, height: 640)
        let host = WindowlessRender.Host(view.frame(width: size.width, height: size.height), size: size)
        defer { host.close() }
        await host.settle { model.conversations[RemoteFixtureBridge.ID.history]?.isLoaded == true }
        await host.settle {
            host.accessibilityElements().contains { $0.label == L10n.format("On %@, %@", "MacBook Pro", L10n.string("Connected")) }
        }
        let directoryURL = try WindowlessRender.directory("multi-host-qa")
        try WindowlessRender.hostedInBothAppearances("multi-host-inline-task", in: directoryURL, size: size, passes: 30) { appearance in
            view.environment(\.colorScheme, appearance.colorScheme).frame(width: size.width, height: size.height)
                .background(ParityTheme.canvas)
        }
    }

    func testInlineTasksOpenTheirOwnConversationsWithoutTakingTheHostWindowsSelection() async throws {
        typealias ID = RemoteFixtureBridge.ID
        let directory = RemoteHostDirectory(store: RemoteHostStore(fileURL: nil), keys: RemoteMemoryClientKeys(), hello: hello)
        let stack = try await LoopbackStack(name: "MacBook Pro", bridge: RemoteFixtureBridge(speed: 1))
        defer { stack.stop() }
        let model = try await pair(stack, name: "MacBook Pro", in: directory)
        defer { directory.close(model.id) }
        func ref(_ id: String) throws -> RemoteTaskRef {
            RemoteTaskRef(hostID: model.id, taskID: try XCTUnwrap(UUID(uuidString: id)))
        }
        model.select(.task(ID.idle))
        let shown = ShownRemoteTask(try ref(ID.history))
        let hosts = RemoteInlineHosts()
        let titleBar = RemoteTitleBarContext(isSidebarVisible: true, toggleSidebar: {}, newTask: {},
                                             banner: AnyView(EmptyView()), tabs: nil)
        let second = try ref(ID.approval)
        let view = HStack(spacing: 0) {
            ShownRemoteTaskView(shown: shown, directory: directory, hosts: hosts, titleBar: titleBar)
            RemoteInlineTaskView(ref: second, directory: directory, hosts: hosts, titleBar: titleBar, isFocused: false)
        }
        .environment(\.yardletSendFeedback, YardletSendFeedbackAction { _ in })
        let size = NSSize(width: 1400, height: 600)
        let host = WindowlessRender.Host(view.frame(width: size.width, height: size.height), size: size)
        defer { host.close() }
        await host.settle {
            model.conversations[ID.history]?.isLoaded == true && model.conversations[ID.approval]?.isLoaded == true
        }
        shown.ref = try ref(ID.question)
        await host.settle { model.conversations[ID.question]?.isLoaded == true }
        XCTAssertEqual(model.selection, .task(ID.idle), "Inline tasks leave the host window's task alone")
        XCTAssertTrue(model.isShowingTask(ID.approval))
        XCTAssertTrue(model.isShowingTask(ID.question))
        XCTAssertFalse(model.isShowingTask(ID.history), "Switching a tab stops following its earlier task")

        let one = UUID(), two = UUID()
        model.setPresence(true, front: true, for: one)
        model.setPresence(true, front: true, for: two)
        model.setPresence(false, front: false, for: two)
        XCTAssertTrue(model.isWindowInFront, "Closing one view keeps the other's presence")
        model.setPresence(false, front: false, for: one)
        XCTAssertFalse(model.isWindowInFront)
    }

    func testInlineNewTaskOpensTheStartedTaskWithoutSelectingIt() async throws {
        let directory = RemoteHostDirectory(store: RemoteHostStore(fileURL: nil), keys: RemoteMemoryClientKeys(), hello: hello)
        let stack = try await LoopbackStack(name: "MacBook Pro", bridge: RemoteFixtureBridge(speed: 1))
        defer { stack.stop() }
        let model = try await pair(stack, name: "MacBook Pro", in: directory)
        defer { directory.close(model.id) }
        let before = model.selection
        var opened: String?
        let draft = TaskComposerDraft()
        draft.text = "Write the release notes"
        let form = RemoteNewTaskForm(model: model, draft: draft)
        form.openTask = { opened = $0 }
        form.start()
        try await waitUntil { opened != nil || model.commandError != nil }
        XCTAssertNil(model.commandError)
        XCTAssertNotNil(opened)
        XCTAssertEqual(model.selection, before)
    }

    func testHostSectionsFollowOnlyTheirOwnComputer() async throws {
        let directory = RemoteHostDirectory(store: RemoteHostStore(fileURL: nil), keys: RemoteMemoryClientKeys(), hello: hello)
        var task = RemoteTask(id: UUID().uuidString, title: "First", harness: "codex", harnessName: "Codex", projectId: nil,
                              attention: .idle, lastActivityAt: 1)
        let quiet = FakeBridge(), busy = FakeBridge()
        await quiet.setSnapshot(RemoteSnapshot(projects: [], tasks: [task]))
        await busy.setSnapshot(RemoteSnapshot(projects: [], tasks: [task]))
        let quietStack = try await LoopbackStack(name: "Quiet", bridge: quiet)
        let busyStack = try await LoopbackStack(name: "Busy", bridge: busy)
        defer { quietStack.stop(); busyStack.stop() }
        let quietModel = try await pair(quietStack, name: "Quiet", in: directory)
        let busyModel = try await pair(busyStack, name: "Busy", in: directory)
        defer { directory.close(quietModel.id); directory.close(busyModel.id) }

        final class Flag: @unchecked Sendable { var changed = false }
        func follow(_ hostID: String) -> Flag {
            let flag = Flag()
            withObservationTracking { _ = directory.sidebarHost(hostID) } onChange: { flag.changed = true }
            return flag
        }
        let quietFlag = follow(quietModel.id)
        let busyFlag = follow(busyModel.id)
        task.title = "Streaming update"
        await busy.setSnapshot(RemoteSnapshot(projects: [], tasks: [task]))
        await busy.signal(.tasks)
        try await waitUntil { busyModel.tasks.first?.title == "Streaming update" }
        XCTAssertTrue(busyFlag.changed)
        XCTAssertFalse(quietFlag.changed, "A change on one computer redrew another computer's section")
    }
}

@MainActor
@Observable
private final class ShownRemoteTask {
    var ref: RemoteTaskRef

    init(_ ref: RemoteTaskRef) { self.ref = ref }
}

private struct ShownRemoteTaskView: View {
    let shown: ShownRemoteTask
    let directory: RemoteHostDirectory
    let hosts: RemoteInlineHosts
    let titleBar: RemoteTitleBarContext

    var body: some View {
        RemoteInlineTaskView(ref: shown.ref, directory: directory, hosts: hosts, titleBar: titleBar)
    }
}
