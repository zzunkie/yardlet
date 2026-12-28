import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class TaskPullRequestRenderingTests: XCTestCase {
    private static let workspace = URL(filePath: "/tmp/pr-badge-qa/yardlet", directoryHint: .isDirectory)
    private static let url = URL(string: "https://github.com/example-org/yardlet/pull/123")!

    static let states: [(name: String, pullRequest: TaskPullRequest)] = [
        ("no gh", .init(number: 123, url: url, repository: nil)),
        ("open", .init(number: 123, url: url, repository: nil, state: .open)),
        ("open, checks running", .init(number: 123, url: url, repository: nil, state: .open, checks: .pending)),
        ("open, checks failing", .init(number: 123, url: url, repository: nil, state: .open, checks: .failing)),
        ("changes requested", .init(number: 123, url: url, repository: nil, state: .open, checks: .passing,
                                    review: .changesRequested)),
        ("approved, checks passing", .init(number: 123, url: url, repository: nil, state: .open, checks: .passing,
                                           review: .approved)),
        ("draft, checks failing", .init(number: 123, url: url, repository: nil, state: .draft, checks: .failing)),
        ("merged", .init(number: 123, url: url, repository: nil, state: .merged, checks: .passing, review: .approved)),
        ("closed", .init(number: 123, url: url, repository: nil, state: .closed))
    ]

    private static func session(status: SessionStatus = .ready, title: String = "Show the task's pull request",
                                harness: HarnessKind = .claudeCode, in folder: URL = workspace) -> SessionRecord {
        SessionRecord(harness: harness, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                      title: title, titleOrigin: .provider, status: status)
    }

    func testTheTitleBarBadgeRendersInEachState() throws {
        let directory = try WindowlessRender.directory("pr-badge-qa")
        let width: CGFloat = 900
        let size = NSSize(width: width, height: ParityTheme.titleBarHeight * CGFloat(Self.states.count))
        let session = Self.session()
        for appearance in WindowlessRender.Appearance.allCases {
            let sheet = VStack(spacing: 0) {
                ForEach(Array(Self.states.enumerated()), id: \.offset) { _, state in
                    TitleBarShowcase(session: session, pullRequest: state.pullRequest)
                        .frame(width: width)
                }
            }
            .frame(width: width, height: size.height, alignment: .top)
            .background(ParityTheme.canvas)
            .environment(\.colorScheme, appearance.colorScheme)
            let capture = try WindowlessRender.hosted(sheet, size: size, appearance: appearance, passes: 4)
            try WindowlessRender.writePNG(capture.bitmap, to: directory.appending(path: "title-bar-\(appearance.suffix).png"))
        }

        let failing = try XCTUnwrap(Self.states.first { $0.name == "open, checks failing" }?.pullRequest)
        let host = WindowlessRender.Host(TitleBarShowcase(session: session, pullRequest: failing).frame(width: width),
                                         size: NSSize(width: width, height: ParityTheme.titleBarHeight), appearance: .light)
        defer { host.close() }
        host.settle(passes: 4)
        let elements = host.accessibilityElements()
        let badge = try XCTUnwrap(elements.first { $0.label == L10n.format("Pull request #%@", String(123)) }, "\(elements)")
        XCTAssertEqual(badge.value, [L10n.string("Pull request state open"), L10n.string("Checks failing")]
            .joined(separator: ", "))

        let none = WindowlessRender.Host(TitleBarShowcase(session: session, pullRequest: nil).frame(width: width),
                                         size: NSSize(width: width, height: ParityTheme.titleBarHeight), appearance: .light)
        defer { none.close() }
        none.settle(passes: 4)
        XCTAssertFalse(none.accessibilityElements().contains { $0.label.hasPrefix(L10n.format("Pull request #%@", String(123))) })
    }

    func testTheTitleBarShowsATasksOtherPullRequestsAndGathersThemWhenNarrow() throws {
        let directory = try WindowlessRender.directory("pr-badge-qa")
        func other(_ number: Int, _ state: TaskPullRequest.State, checks: TaskPullRequest.Checks? = nil) -> TaskPullRequest {
            TaskPullRequest(number: number, url: URL(string: "https://github.com/o/r/pull/\(number)")!, repository: "o/r",
                            state: state, checks: checks, title: "Change \(number)")
        }
        let others = [other(1_352, .open, checks: .pending), other(1_340, .merged), other(1_330, .closed), other(1_320, .draft)]
        let session = Self.session()
        let current = Self.states[1].pullRequest
        let rows: [(CGFloat, Int)] = [(1_000, 1), (1_200, 4), (1_000, 4), (800, 1), (700, 4)]
        let size = NSSize(width: 1_200, height: ParityTheme.titleBarHeight * CGFloat(rows.count))
        for appearance in WindowlessRender.Appearance.allCases {
            let sheet = VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    TitleBarShowcase(session: session, pullRequest: current, others: Array(others.prefix(row.1)))
                        .frame(width: row.0)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(ParityTheme.canvas)
            .environment(\.colorScheme, appearance.colorScheme)
            let capture = try WindowlessRender.hosted(sheet, size: size, appearance: appearance, passes: 4)
            try WindowlessRender.writePNG(capture.bitmap, to: directory.appending(path: "title-bar-others-\(appearance.suffix).png"))
        }
        func labels(width: CGFloat) -> [String] {
            let host = WindowlessRender.Host(
                TitleBarShowcase(session: session, pullRequest: current, others: others).frame(width: width),
                size: NSSize(width: width, height: ParityTheme.titleBarHeight), appearance: .light)
            defer { host.close() }
            host.settle(passes: 4)
            return host.accessibilityElements().map(\.label)
        }
        let wide = labels(width: 1_200)
        for number in [123, 1_352, 1_340] {
            XCTAssertTrue(wide.contains(L10n.format("Pull request #%@", String(number))), "\(number) in \(wide)")
        }
        XCTAssertFalse(wide.contains(L10n.format("Pull request #%@", "1330")))
        for shown in [wide, labels(width: 700)] {
            XCTAssertTrue(shown.contains(L10n.string("This task's other pull requests")), "\(shown)")
        }
    }

    func testPressingTheBadgeOpensThePullRequest() throws {
        var opened: [URL] = []
        let badge = TaskPullRequestBadgeView(badge: TaskPullRequestBadge(Self.states[1].pullRequest)) { opened.append($0) }
        let host = WindowlessRender.Host(badge.padding(4), size: NSSize(width: 120, height: 30), appearance: .light)
        defer { host.close() }
        host.settle(passes: 2)
        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.format("Pull request #%@", String(123))))
        host.settle(passes: 2)
        XCTAssertEqual(opened, [Self.url])
    }

    func testSidebarRowsShowTheStateGlyphWithoutTheNumber() throws {
        let directory = try WindowlessRender.directory("pr-badge-qa")
        let home = URL(filePath: "/tmp/pr-badge-qa/home", directoryHint: .isDirectory)
        let projects = ProjectStore(chatWorkspaceHome: home)
        _ = projects.ensureProject(forRoot: Self.workspace)
        let rows: [(String, TaskPullRequest?)] = [
            ("Open pull request", Self.states[1].pullRequest),
            ("Draft pull request", .init(number: 98, url: Self.url, repository: nil, state: .draft)),
            ("Checks failing", .init(number: 131, url: Self.url, repository: nil, state: .open, checks: .failing)),
            ("Changes requested", .init(number: 140, url: Self.url, repository: nil, state: .open,
                                        review: .changesRequested)),
            ("Waiting for review", .init(number: 141, url: Self.url, repository: nil, state: .open,
                                         review: .awaitingReview)),
            ("Merged pull request", .init(number: 77, url: Self.url, repository: nil, state: .merged)),
            ("Closed pull request", .init(number: 60, url: Self.url, repository: nil, state: .closed)),
            ("No gh", .init(number: 55, url: Self.url, repository: nil)),
            ("No pull request", nil)
        ]
        let now = Date()
        var sessions: [SessionRecord] = []
        let monitor = TaskPullRequestMonitor()
        for (index, row) in rows.enumerated() {
            var session = Self.session(title: row.0, harness: index.isMultiple(of: 2) ? .claudeCode : .codex)
            session.updatedAt = now.addingTimeInterval(Double(-index) * 60)
            sessions.append(session)
            monitor.setPullRequest(row.1, for: session.id)
        }
        let groups = projects.visibleGroups(sessions: sessions)
        let layout = SidebarProjection.layout(visibleGroups: groups, allGroups: groups, chats: [], splits: [],
                                              isFiltering: false, selection: .session(sessions[0].id))
        let size = NSSize(width: ParityTheme.sidebarWidth, height: 470)
        for appearance in WindowlessRender.Appearance.allCases {
            let sidebar = TaskSidebar(
                layout: layout, allGroups: groups, isRestoring: false, selection: .session(sessions[0].id),
                searchText: .constant(""), onNewTask: {}, onActivate: { _ in }, onNewTaskInProject: { _ in },
                projects: projects, onEditProject: { _ in }, onArchiveProjectChats: { _ in },
                onRemoveProject: { _ in }, onTogglePinned: { _ in }, onArchive: { _ in }, onDelete: { _ in },
                onRename: { _ in }, onMarkRead: { _ in })
                .environment(monitor)
                .frame(width: size.width, height: size.height)
                .background(ParityTheme.sidebar)
                .environment(\.colorScheme, appearance.colorScheme)
            let host = WindowlessRender.Host(sidebar, size: size, appearance: appearance)
            defer { host.close() }
            host.settle(passes: 6)
            try WindowlessRender.writePNG(try host.capture().bitmap,
                                          to: directory.appending(path: "sidebar-rows-\(appearance.suffix).png"))
            guard appearance == .light else { continue }
            let values = host.accessibilityElements().map(\.value)
            for (number, shows) in [(123, true), (98, true), (131, true), (140, true), (141, true), (77, true), (60, true), (55, false)] {
                let name = L10n.format("Pull request #%@", String(number))
                XCTAssertEqual(values.contains { $0.contains(name) }, shows, "#\(number): \(values)")
            }
        }
    }

    func testAFamilysTopTaskOffersToArchiveItsTasksWithMergedPullRequests() throws {
        let directory = try WindowlessRender.directory("pr-badge-qa")
        let home = URL(filePath: "/tmp/pr-badge-qa/home", directoryHint: .isDirectory)
        let projects = ProjectStore(chatWorkspaceHome: home)
        _ = projects.ensureProject(forRoot: Self.workspace)
        let now = Date()
        var top = Self.session(title: "Coordinate the release")
        top.updatedAt = now
        let monitor = TaskPullRequestMonitor()
        let children: [(title: String, state: TaskPullRequest.State?)] = [
            ("Fix the login", .merged), ("Add the export", .open), ("Update the docs", .merged),
            ("Try the cache", .closed), ("Read the logs", nil)
        ]
        var sessions = [top]
        for (index, child) in children.enumerated() {
            var session = Self.session(title: child.title, harness: index.isMultiple(of: 2) ? .claudeCode : .codex)
            session.parentTaskID = top.id
            session.updatedAt = now.addingTimeInterval(Double(-(index + 1)) * 60)
            sessions.append(session)
            if let state = child.state {
                monitor.setPullRequest(.init(number: 201 + index, url: Self.url, repository: nil, state: state),
                                       for: session.id)
            }
        }
        let groups = projects.visibleGroups(sessions: sessions)
        let layout = SidebarProjection.layout(visibleGroups: groups, allGroups: groups, chats: [], splits: [],
                                              isFiltering: false, selection: .session(top.id))
        let family = try XCTUnwrap(layout.sections.first?.rows.first)
        XCTAssertEqual(family.children.count, children.count)
        var asked: [[UUID]] = []
        func entry(_ row: SidebarRow, archive: (([UUID]) -> Void)?) throws -> SidebarTaskEntry {
            let session = try XCTUnwrap(row.sessions.first)
            return SidebarTaskEntry(
                session: session, title: session.title, familyPlace: row.familyPlace,
                familyToggle: row.hasFamily ? SidebarFamilyToggle(isCollapsed: false, action: {}) : nil,
                nestedTaskIDs: row.nestedSessions.map(\.id), isSelected: false, onSelect: {},
                onTogglePinned: { _ in }, onArchive: { _ in }, onDelete: { _ in }, onRename: { _ in },
                onMarkRead: { _ in }, onMarkUnread: { _ in }, projectMove: .none, onMoveToProject: { _ in },
                onDropTask: nil,
                mergedNestedArchive: archive.map { confirm in SidebarMergedNestedArchive(isHeld: { _ in false }, confirm: confirm) })
        }
        let menu = try entry(family) { asked.append($0) }
        let title = L10n.format("Archive %lld tasks with merged pull requests…", 2)
        let size = NSSize(width: ParityTheme.sidebarWidth + 1 + 320, height: 372)
        for appearance in WindowlessRender.Appearance.allCases {
            let view = HStack(alignment: .top, spacing: 0) {
                TaskSidebar(
                    layout: layout, allGroups: groups, isRestoring: false, selection: .session(top.id),
                    searchText: .constant(""), onNewTask: {}, onActivate: { _ in }, onNewTaskInProject: { _ in },
                    projects: projects, onEditProject: { _ in }, onArchiveProjectChats: { _ in },
                    onRemoveProject: { _ in }, onTogglePinned: { _ in }, onArchive: { _ in }, onDelete: { _ in },
                    onRename: { _ in }, onMarkRead: { _ in },
                    mergedNestedArchive: SidebarMergedNestedArchive(isHeld: { _ in false }, confirm: { _ in }))
                    .frame(width: ParityTheme.sidebarWidth)
                    .background(ParityTheme.sidebar)
                ParityTheme.separator.frame(width: 1)
                VStack(alignment: .leading, spacing: 8) { menu.menuContents }
                    .buttonStyle(.borderless).font(.system(size: 13))
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(ParityTheme.canvas)
            }
            .environment(monitor)
            .environment(\.colorScheme, appearance.colorScheme)
            .frame(width: size.width, height: size.height, alignment: .top)
            let host = WindowlessRender.Host(view, size: size, appearance: appearance)
            defer { host.close() }
            host.settle(passes: 6)
            try WindowlessRender.writePNG(try host.capture().bitmap,
                                          to: directory.appending(path: "merged-nested-archive-\(appearance.suffix).png"))
            guard appearance == .light else { continue }
            let labels = host.accessibilityElements().map(\.label)
            XCTAssertTrue(labels.contains(title), "\(labels)")
            XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: title))
            XCTAssertEqual(asked, [[sessions[1].id, sessions[3].id]], "The merged ones, in the list's order")
        }

        let single = L10n.string("Archive 1 task with a merged pull request…")
        let others = try family.children.map { try entry($0) { _ in } } + [try entry(family, archive: nil)]
        for other in others {
            let host = WindowlessRender.Host(VStack { other.menuContents }.environment(monitor),
                                             size: NSSize(width: 320, height: 400))
            host.settle()
            let labels = host.accessibilityElements().map(\.label)
            host.close()
            XCTAssertTrue(labels.contains(L10n.string("Archive")), "\(labels)")
            XCTAssertFalse(labels.contains { $0 == title || $0 == single }, "\(labels)")
        }
    }

    func testTheNewTaskWarningRendersBesideARunningTaskInTheChosenFolder() throws {
        let directory = try WindowlessRender.directory("pr-badge-qa")
        let root = FileManager.default.temporaryDirectory.appending(path: "pr-badge-qa-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = root.appending(path: "yardlet", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repository.appending(path: ".git"), withIntermediateDirectories: true)
        try Data("ref: refs/heads/main\n".utf8).write(to: repository.appending(path: ".git/HEAD"))
        let project = Project(name: "yardlet", primaryRoot: repository)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("TaskPullRequestRenderingTests")))
        let runtimes = RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false, loadsPersistedSelections: false)
        runtimes.select(URL(filePath: "/usr/bin/true"), for: .claudeCode)
        let running = Self.session(status: .running, title: "Fix the parser", in: repository)
        let warning = L10n.string("Another session is running here")

        func host(worktree: Bool, sessions: [SessionRecord], scheme: ColorScheme) -> (WindowlessRender.Host<some View>, NewTaskDraft) {
            let draft = NewTaskDraft()
            draft.harness = .claudeCode
            draft.workspaceURL = repository
            draft.projectID = project.id
            draft.text = "Add the PR badge"
            draft.setStartsInNewWorktree(worktree, projectID: project.id)
            let view = NewTaskHome(recentSessions: [], projects: [project], draft: draft, runtimeSelections: runtimes,
                                   onSelectSession: { _ in }, onShowHarnesses: {},
                                   onCreate: { _ in nil }, activity: NewTaskHomeActivity(sessions: sessions),
                                   readFolderGit: { _ in NewTaskFolderGitState(isRepository: true, branch: "main",
                                                                               isDefaultBranch: true) })
                .frame(width: 720, height: 300)
                .background(ParityTheme.canvas)
                .environment(\.colorScheme, scheme)
            let host = WindowlessRender.Host(view, size: NSSize(width: 720, height: 300),
                                             appearance: WindowlessRender.Appearance(scheme))
            host.settle(passes: 1, interval: 0.15)
            return (host, draft)
        }
        func showsWarning(_ host: WindowlessRender.Host<some View>) -> Bool {
            host.accessibilityElements().contains { $0.label.contains(warning) || $0.value.contains(warning) }
        }

        for scheme in [ColorScheme.light, .dark] {
            let (shown, _) = host(worktree: false, sessions: [running], scheme: scheme)
            defer { shown.close() }
            try WindowlessRender.writePNG(try shown.capture().bitmap, to: directory.appending(
                path: "new-task-warning-\(WindowlessRender.Appearance(scheme).suffix).png"))
            XCTAssertTrue(showsWarning(shown), "\(shown.accessibilityElements())")
        }
        let (worktree, _) = host(worktree: true, sessions: [running], scheme: .light)
        defer { worktree.close() }
        XCTAssertFalse(showsWarning(worktree))
        var finished = running
        finished.status = .completed
        let (idle, _) = host(worktree: false, sessions: [finished], scheme: .light)
        defer { idle.close() }
        XCTAssertFalse(showsWarning(idle))
    }
}

extension TaskPullRequestRenderingTests {
    func testTheTitleBarShowsTheTasksServersAndAClickOpensOneInTheTasksBrowser() throws {
        let directory = try WindowlessRender.directory("task-servers-qa")
        let width: CGFloat = 1_000
        let session = Self.session(title: "Fix the dashboard chart")
        let one = [TaskServerPort(port: 3_000, processID: 4_123, processName: "node")]
        let two = one + [TaskServerPort(port: 6_006, processID: 4_200, processName: "storybook")]
        let rows: [(TaskPullRequest?, [TaskServerPort])] = [(nil, one), (Self.states[2].pullRequest, two), (nil, [])]
        let size = NSSize(width: width, height: ParityTheme.titleBarHeight * CGFloat(rows.count + 3)
                              + SplitPaneHeader<EmptyView, EmptyView>.height)
        for appearance in WindowlessRender.Appearance.allCases {
            let sheet = VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    TitleBarShowcase(session: session, pullRequest: row.0, servers: row.1).frame(width: width)
                }
                TitleBarShowcase(session: session, pullRequest: Self.states[2].pullRequest, servers: two).frame(width: 880)
                TitleBarShowcase(session: session, pullRequest: Self.states[2].pullRequest, servers: two).frame(width: 780)
                TitleBarShowcase(session: Self.session(title: "Investigate why paid bookings were left pending after the refund webhook"),
                                 pullRequest: Self.states[2].pullRequest, servers: two).frame(width: width)
                SplitPaneHeader(isFocused: true, onFocus: {}, onClose: {}, identity: { _ in
                    TaskHeaderIdentity(session: session, actions: TaskHeaderActions(servers: { _ in two }), compact: true)
                }, controls: { _ in EmptyView() })
                .frame(width: 460)
            }
            .frame(width: width, height: size.height, alignment: .top)
            .background(ParityTheme.canvas)
            .environment(\.colorScheme, appearance.colorScheme)
            let capture = try WindowlessRender.hosted(sheet, size: size, appearance: appearance, passes: 4)
            try WindowlessRender.writePNG(capture.bitmap, to: directory.appending(path: "title-bar-\(appearance.suffix).png"))
        }

        let listener = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listener, 0)
        defer { Darwin.close(listener) }
        var address = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET),
                                  sin_port: 0, sin_addr: in_addr(s_addr: UInt32(0x7f00_0001).bigEndian),
                                  sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, length) == 0 && Darwin.listen(listener, 1) == 0
                && Darwin.getsockname(listener, $0, &length) == 0 }
        }
        XCTAssertTrue(bound)
        let server = TaskServerPort(port: Int(UInt16(bigEndian: address.sin_port)), processID: 4_123, processName: "node")

        let workspace = TaskWorkspaceState()
        var opened: [Int] = []
        let host = WindowlessRender.Host(
            TitleBarShowcase(session: session, pullRequest: nil, servers: [server]) { _, server in
                opened.append(server.port)
                _ = workspace.showServer(server)
            }
            .frame(width: width),
            size: NSSize(width: width, height: ParityTheme.titleBarHeight), appearance: .light)
        defer { host.close() }
        host.window.alphaValue = 0
        host.window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        host.window.orderFrontRegardless()
        XCTAssertFalse(NSApplication.shared.isActive)
        host.settle(passes: 6)
        let link = try XCTUnwrap(frame(of: L10n.format("Open %@ in this task's browser", server.address), in: host),
                                 "\(host.accessibilityElements())")
        try click(link, in: host)
        XCTAssertEqual(opened, [server.port])
        let keys = TaskSurfaceNavigationProjection.browserKeys(in: workspace.panels)
        XCTAssertEqual(keys.count, 1)
        XCTAssertEqual(workspace.panels.trailingSurfaceID, keys.first.map(TaskSurfaceNavigationProjection.browserTabID))
        XCTAssertTrue(TaskWorkspaceState.address(workspace.browserTabAddress(keys[0]), isLocalhostPort: server.port))

        workspace.setPanels(TaskSurfaceNavigationProjection.hidingTrailing(workspace.panels))
        try click(link, in: host)
        XCTAssertEqual(opened, [server.port, server.port])
        XCTAssertEqual(TaskSurfaceNavigationProjection.browserKeys(in: workspace.panels), keys)
        XCTAssertEqual(workspace.panels.trailingSurfaceID, keys.first.map(TaskSurfaceNavigationProjection.browserTabID))

        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("TaskServersOff")))
        defaults.set(false, forKey: TaskServersPreference.key)
        let off = WindowlessRender.Host(
            TitleBarShowcase(session: session, pullRequest: nil, servers: one).frame(width: width)
                .defaultAppStorage(defaults),
            size: NSSize(width: width, height: ParityTheme.titleBarHeight), appearance: .light)
        defer { off.close() }
        off.settle(passes: 4)
        XCTAssertFalse(off.accessibilityElements().contains { $0.label.contains("localhost") })
        XCTAssertFalse(TaskServersPreference.isOn(in: defaults))
    }

    private func frame(of label: String, in host: WindowlessRender.Host<some View>) -> NSRect? {
        host.hosting.layoutSubtreeIfNeeded()
        return WindowlessRender.withAccessibilityTree {
            let window = host.window.frame
            func visit(_ node: AnyObject) -> NSRect? {
                for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                    if (child.accessibilityLabel?() ?? nil) == label, let screen = child.accessibilityFrame?() {
                        return NSRect(x: screen.minX - window.minX, y: window.maxY - screen.maxY,
                                      width: screen.width, height: screen.height)
                    }
                    if let found = visit(child) { return found }
                }
                return nil
            }
            return visit(host.hosting)
        }
    }

    private func click(_ frame: NSRect, in host: WindowlessRender.Host<some View>) throws {
        let point = NSPoint(x: frame.midX, y: host.window.frame.height - frame.midY)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: host.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseUp ? 0 : 1))
            host.window.sendEvent(event)
            host.settle(passes: 3, interval: 0.02)
        }
        host.settle(passes: 4)
    }
}

private struct TitleBarShowcase: View {
    let session: SessionRecord
    let pullRequest: TaskPullRequest?
    var others: [TaskPullRequest] = []
    var servers: [TaskServerPort] = []
    var onOpenServer: (SessionRecord, TaskServerPort) -> Void = { _, _ in }
    @State private var panels = TaskSurfaceNavigationProjection.PanelState()
    @FocusState private var focusedSurface: TaskSurface?

    var body: some View {
        HStack(spacing: 0) {
            TitleBarSidebarPart(isSidebarVisible: true, width: ParityTheme.sidebarWidth, onToggleSidebar: {},
                                onNewTask: {})
            Rectangle().fill(ParityTheme.separator).frame(width: 1)
            IntegratedTitleBar(
                session: session, isSidebarVisible: true, isAttached: true, showsSessionRail: false,
                onToggleSessionRail: {}, panelState: $panels, focusedSurface: $focusedSurface,
                onToggleSidebar: {}, onNewTask: {}, onResume: { _ in }, onRename: { _ in },
                onTogglePinned: { _ in }, onArchive: { _ in }, onBackToConversation: { _ in },
                pullRequest: pullRequest, otherPullRequests: others, onOpenPullRequest: { _ in },
                servers: { [servers] _ in servers }, onOpenServer: onOpenServer
            )
        }
    }
}
