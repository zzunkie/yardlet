import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

final class SidebarNestingTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_000)

    private func task(
        _ title: String, in folder: URL, minutesAgo: Double, harness: HarnessKind = .codex,
        titleOrigin: SessionTitleOrigin = .provider, isPinned: Bool = false, projectID: UUID? = nil,
        origin: URL? = nil, worktree: String? = nil, status: SessionStatus = .ready, unread: Bool = false,
        parent: SessionRecord? = nil
    ) -> SessionRecord {
        SessionRecord(
            harness: harness, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/\(harness.rawValue)"),
            title: title, titleOrigin: titleOrigin, status: status, updatedAt: base.addingTimeInterval(-minutesAgo * 60),
            hasUnreadUpdate: unread, isPinned: isPinned, projectID: projectID,
            originWorkspacePath: origin?.path(percentEncoded: false), worktreeName: worktree, parentTaskID: parent?.id
        )
    }

    private let alpha = URL(filePath: "/tmp/sidebar-nesting/alpha", directoryHint: .isDirectory)
    private let beta = URL(filePath: "/tmp/sidebar-nesting/beta", directoryHint: .isDirectory)
    private let empty = URL(filePath: "/tmp/sidebar-nesting/empty", directoryHint: .isDirectory)

    private func groups(_ sessions: [SessionRecord], projects: [Project]) -> [WorkspaceGroup] {
        ProjectProjection.visibleGroups(sessions: sessions, projects: projects)
    }

    func testProjectsNestTheirTasksAndAnEmptyProjectShowsNoChats() throws {
        let projects = [Project(name: "Alpha", primaryRoot: alpha), Project(name: "Empty", primaryRoot: empty),
                        Project(name: "Beta", primaryRoot: beta)]
        let a1 = task("Newest", in: alpha, minutesAgo: 1, harness: .claudeCode)
        let a2 = task("Older", in: alpha, minutesAgo: 5)
        let b1 = task("Beta task", in: beta, minutesAgo: 3)
        let all = groups([a1, a2, b1], projects: projects)
        let layout = SidebarProjection.layout(visibleGroups: all, allGroups: all, splits: [], isFiltering: false,
                                              disclosure: SidebarDisclosure(rowLimit: 5))

        XCTAssertEqual(layout.sections.map(\.group.displayName), ["Alpha", "Beta", "Empty"])
        XCTAssertEqual(layout.sections[0].rows.map(\.id), [.session(a1.id), .session(a2.id)])
        XCTAssertFalse(layout.sections[0].showsEmptyState)
        XCTAssertEqual(layout.sections[0].hiddenRowCount, 0)
        let emptySection = try XCTUnwrap(layout.sections.last)
        XCTAssertTrue(emptySection.rows.isEmpty)
        XCTAssertTrue(emptySection.showsEmptyState)
        XCTAssertEqual(emptySection.disclosureKey, "project:\(projects[1].id.uuidString)")
        XCTAssertEqual(layout.sections[1].disclosureKey, "project:\(projects[2].id.uuidString)")
        XCTAssertEqual(layout.rows.map(\.id), [.session(a1.id), .session(a2.id), .session(b1.id)])

        let pinnedOnly = groups([task("Pinned", in: empty, minutesAgo: 1, isPinned: true)], projects: projects)
        let pinnedLayout = SidebarProjection.layout(visibleGroups: pinnedOnly, allGroups: pinnedOnly, splits: [],
                                                    isFiltering: false, disclosure: SidebarDisclosure(rowLimit: 5))
        XCTAssertEqual(pinnedLayout.sections.map(\.group.displayName), ["Empty", "Alpha", "Beta"])
        XCTAssertFalse(pinnedLayout.sections[0].showsEmptyState)
        XCTAssertTrue(pinnedLayout.sections[1].showsEmptyState)
    }

    func testACollapsedProjectListsNoRowsAndKeyboardOrderSkipsThem() {
        let project = Project(name: "Alpha", primaryRoot: alpha)
        let a1 = task("A1", in: alpha, minutesAgo: 1)
        let a2 = task("A2", in: alpha, minutesAgo: 2)
        let b1 = task("B1", in: beta, minutesAgo: 3)
        let pinned = task("Pinned in alpha", in: alpha, minutesAgo: 4, isPinned: true)
        let all = groups([a1, a2, b1, pinned], projects: [project, Project(name: "Beta", primaryRoot: beta)])
        let key = "project:\(project.id.uuidString)"
        let disclosure = SidebarDisclosure(collapsedKeys: [key], rowLimit: 5)
        let layout = SidebarProjection.layout(visibleGroups: all, allGroups: all, splits: [], isFiltering: false,
                                              disclosure: disclosure)

        let alphaSection = layout.sections[0]
        XCTAssertTrue(alphaSection.isCollapsed)
        XCTAssertTrue(alphaSection.rows.isEmpty)
        XCTAssertEqual(alphaSection.allRows.map(\.id), [.session(a1.id), .session(a2.id)])
        XCTAssertFalse(alphaSection.showsEmptyState, "A collapsed project shows nothing under it")
        XCTAssertEqual(alphaSection.hiddenRowCount, 0)
        XCTAssertEqual(layout.pinned.map(\.id), [.session(pinned.id)])
        XCTAssertEqual(layout.rows.map(\.id), [.session(pinned.id), .session(b1.id)])
        XCTAssertEqual(
            SidebarProjection.adjacentRow(in: layout, selected: .session(pinned.id), offset: 1), .session(b1.id)
        )
        XCTAssertEqual(SidebarProjection.section(holding: .session(a2.id), in: layout)?.disclosureKey, key)
        XCTAssertNil(SidebarProjection.section(holding: .session(pinned.id), in: layout))

        let filtered = TaskNavigationProjection.filteredGroups(in: all, query: "A2")
        let searched = SidebarProjection.layout(visibleGroups: filtered, allGroups: all, splits: [], isFiltering: true,
                                                disclosure: disclosure)
        XCTAssertEqual(searched.rows.map(\.id), [.session(a2.id)])
        XCTAssertFalse(searched.sections[0].isCollapsed)
    }

    func testFiveRowsShowBeforeShowMoreAndEachShowMoreAddsTen() throws {
        let many = (0..<18).map { task("Task \($0)", in: alpha, minutesAgo: Double($0)) }
        let alphaProject = [Project(name: "Alpha", primaryRoot: alpha)]
        let all = groups(many, projects: alphaProject)
        let key = SidebarProjection.disclosureKey(for: all[0])

        func section(_ disclosure: SidebarDisclosure, selection: WindowItem? = nil) -> SidebarSection {
            SidebarProjection.layout(visibleGroups: all, allGroups: all, splits: [], isFiltering: false,
                                     disclosure: disclosure, selection: selection).sections[0]
        }
        let limited = section(SidebarDisclosure(rowLimit: SidebarDisclosure.codexRowLimit))
        XCTAssertEqual(limited.rows.map(\.title), (0..<5).map { "Task \($0)" })
        XCTAssertEqual(limited.hiddenRowCount, 13)

        let once = section(SidebarDisclosure(revealedPages: [key: 1], rowLimit: 5))
        XCTAssertEqual(once.rows.count, 15)
        XCTAssertEqual(once.hiddenRowCount, 3)
        let twice = section(SidebarDisclosure(revealedPages: [key: 2], rowLimit: 5))
        XCTAssertEqual(twice.rows.count, 18)
        XCTAssertEqual(twice.hiddenRowCount, 0)

        let selected = section(SidebarDisclosure(rowLimit: 5), selection: .session(many[12].id))
        XCTAssertEqual(selected.rows.map(\.title), (0..<5).map { "Task \($0)" } + ["Task 12"])
        XCTAssertEqual(selected.hiddenRowCount, 12)

        let six = groups(Array(many.prefix(6)), projects: alphaProject)
        let sixLayout = SidebarProjection.layout(visibleGroups: six, allGroups: six, splits: [], isFiltering: false,
                                                 disclosure: SidebarDisclosure(rowLimit: 5))
        XCTAssertEqual(sixLayout.sections[0].rows.count, 6)
        XCTAssertEqual(sixLayout.sections[0].hiddenRowCount, 0)
        let seven = groups(Array(many.prefix(7)), projects: alphaProject)
        let sevenSelected = SidebarProjection.layout(
            visibleGroups: seven, allGroups: seven, splits: [], isFiltering: false,
            disclosure: SidebarDisclosure(rowLimit: 5), selection: .session(many[6].id)
        )
        XCTAssertEqual(sevenSelected.sections[0].rows.map(\.title), (0..<7).map { "Task \($0)" })
    }

    func testWorktreeTasksNestUnderTheProjectTheyCameFrom() {
        let project = Project(name: "Alpha", primaryRoot: alpha)
        let worktreeFolder = URL(filePath: "/tmp/yardlet-worktrees/alpha/fix-sidebar", directoryHint: .isDirectory)
        let worktreeTask = task("Fix the sidebar", in: worktreeFolder, minutesAgo: 1, origin: alpha,
                                worktree: "fix-sidebar")
        let local = task("Local", in: alpha, minutesAgo: 2)
        let all = groups([worktreeTask, local], projects: [project])
        let layout = SidebarProjection.layout(visibleGroups: all, allGroups: all, splits: [], isFiltering: false,
                                              disclosure: SidebarDisclosure(rowLimit: 5))
        XCTAssertEqual(layout.sections.count, 1)
        XCTAssertEqual(layout.sections[0].group.displayName, "Alpha")
        XCTAssertEqual(layout.sections[0].rows.map(\.id), [.session(worktreeTask.id), .session(local.id)])
        XCTAssertEqual(SidebarWorktreeProjection.detail(for: worktreeTask), "fix-sidebar")
    }

    func testKeyboardOrderIsUnchangedWhileEveryProjectIsOpen() {
        let a1 = task("A1", in: alpha, minutesAgo: 1)
        let a2 = task("A2", in: alpha, minutesAgo: 4)
        let b1 = task("B1", in: beta, minutesAgo: 2, harness: .claudeCode)
        let b2 = task("B2", in: beta, minutesAgo: 6, harness: .claudeCode)
        let pinned = task("P", in: beta, minutesAgo: 3, isPinned: true)
        let all = TaskNavigationProjection.workspaceGroups(from: [a1, a2, b1, b2, pinned])
        let before = SidebarProjection.layout(visibleGroups: all, allGroups: all, splits: [], isFiltering: false)
        let nested = SidebarProjection.layout(
            visibleGroups: all, allGroups: all, splits: [], isFiltering: false,
            disclosure: SidebarDisclosure(rowLimit: SidebarDisclosure.codexRowLimit), selection: .session(a2.id)
        )
        let expected = TaskNavigationProjection.flattenedSessionIDs(in: all).map(WindowItem.session)
        XCTAssertEqual(before.rows.map(\.id), expected)
        XCTAssertEqual(nested.rows.map(\.id), expected)
        for item in expected {
            XCTAssertEqual(SidebarProjection.adjacentRow(in: nested, selected: item, offset: 1),
                           SidebarProjection.adjacentRow(in: before, selected: item, offset: 1))
            XCTAssertEqual(SidebarProjection.adjacentRow(in: nested, selected: item, offset: -1),
                           SidebarProjection.adjacentRow(in: before, selected: item, offset: -1))
        }
        let targets = TaskCommandTargets.make(layout: nested, selection: .session(pinned.id), shownSession: pinned,
                                              sidebarSessions: all.flatMap(\.sessions), splits: [])
        XCTAssertEqual(targets.nextRow, expected[1])
        XCTAssertNil(targets.previousRow)
    }

    func testGroupingByStateListsEachFamilyUnderItsMostUrgentTask() throws {
        let project = Project(name: "Alpha", primaryRoot: alpha)
        let parent = task("Parent", in: alpha, minutesAgo: 9)
        let asking = task("Asks", in: alpha, minutesAgo: 8, status: .waitingForApproval, parent: parent)
        let running = task("Runs", in: beta, minutesAgo: 7, status: .running)
        let unread = task("Finished", in: alpha, minutesAgo: 1, unread: true)
        let quiet = task("Quiet", in: beta, minutesAgo: 2)
        let pinned = task("Pinned", in: alpha, minutesAgo: 3, isPinned: true, status: .running)
        let chat = task("Chat", in: URL(filePath: "/tmp/sidebar-nesting/new-chat", directoryHint: .isDirectory),
                        minutesAgo: 5)
        let older = (0..<8).map { task("Older \($0)", in: beta, minutesAgo: Double(20 + $0)) }
        let all = groups([parent, asking, running, unread, quiet, pinned] + older,
                         projects: [project, Project(name: "beta", primaryRoot: beta)])
        func layout(_ disclosure: SidebarDisclosure = SidebarDisclosure(rowLimit: 5), selection: WindowItem? = nil,
                    filtering query: String? = nil) -> SidebarProjection.Layout {
            SidebarProjection.layout(
                visibleGroups: query.map { TaskNavigationProjection.filteredGroups(in: all, query: $0) } ?? all,
                allGroups: all, chats: query == nil ? [chat] : [], allChats: [chat], splits: [],
                isFiltering: query != nil, disclosure: disclosure, selection: selection,
                state: { TaskAttentionProjection.state(of: $0) })
        }
        func listed(from name: String) -> SidebarRowProject? {
            all.first { $0.displayName == name }.map { .project($0.workspaceURL.standardizedFileURL) }
        }

        let grouped = layout()
        XCTAssertNil(grouped.chats)
        XCTAssertTrue(grouped.sections.isEmpty)
        XCTAssertEqual(grouped.pinned.map(\.id), [.session(pinned.id)])
        XCTAssertNil(grouped.pinned[0].project)
        XCTAssertEqual(grouped.states.map(\.state), [.waiting, .active, .unread, .idle])
        XCTAssertEqual(grouped.states.map(\.title), ["Needs input", "Working", "Unread", "Idle"].map(L10n.string))
        XCTAssertEqual(grouped.states[0].rows.map(\.id), [.session(parent.id)], "A family goes with its waiting task")
        XCTAssertEqual(grouped.states[0].rows[0].children.map(\.id), [.session(asking.id)])
        XCTAssertEqual(grouped.states[0].rows[0].project, listed(from: "Alpha"))
        XCTAssertEqual(grouped.states[0].rows[0].children[0].project, listed(from: "Alpha"))
        XCTAssertEqual(grouped.states[1].rows.map(\.project), [listed(from: "beta")])
        XCTAssertEqual(grouped.states[3].allRows.map(\.id), ([quiet, chat] + older).map { .session($0.id) },
                       "The most recently active first, chats among the projects' tasks")
        XCTAssertEqual(grouped.states[3].allRows[1].project, .chats)
        XCTAssertEqual(grouped.states[3].rows.count, 5)
        XCTAssertEqual(grouped.states[3].hiddenRowCount, 5)
        XCTAssertEqual(grouped.rows.map(\.id), ([pinned, parent, asking, running, unread, quiet, chat]
                                                + older.prefix(3)).map { .session($0.id) })

        let shown = layout(selection: .session(older[6].id)).states[3]
        XCTAssertEqual(shown.rows.last?.id, .session(older[6].id))
        let key = SidebarStateSection.disclosureKey(for: .idle)
        let collapsed = layout(SidebarDisclosure(collapsedKeys: [key], rowLimit: 5))
        XCTAssertTrue(collapsed.states[3].isCollapsed)
        XCTAssertTrue(collapsed.states[3].rows.isEmpty)
        XCTAssertEqual(SidebarProjection.disclosureKey(holding: .session(chat.id), in: collapsed), key)
        XCTAssertNil(SidebarProjection.disclosureKey(holding: .session(pinned.id), in: collapsed))
        XCTAssertEqual(SidebarProjection.disclosureKey(holding: .session(quiet.id), in: SidebarProjection.layout(
            visibleGroups: all, allGroups: all, splits: [], isFiltering: false)),
                       SidebarProjection.disclosureKey(for: all.first { $0.displayName == "beta" }!))

        let searched = layout(SidebarDisclosure(collapsedKeys: [key], rowLimit: 5), filtering: "Older")
        XCTAssertEqual(searched.states.map(\.state), [.idle])
        XCTAssertFalse(searched.states[0].isCollapsed)
        XCTAssertEqual(searched.states[0].rows.count, older.count)
    }

    @MainActor
    func testCollapsingIsRememberedAndForgetsShowMore() throws {
        let suite = testDefaultsSuite("SidebarNestingTests")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))

        let store = SidebarDisclosureStore(defaults: defaults)
        XCTAssertFalse(store.isCollapsed("project:a"), "A project nobody collapsed is open")
        store.showMore("project:a")
        store.showMore("project:a")
        XCTAssertEqual(store.disclosure.limit(for: "project:a"), 25)
        store.toggle("project:a")
        XCTAssertTrue(store.isCollapsed("project:a"))
        XCTAssertNil(store.revealedPages["project:a"])
        store.collapse("folder:/tmp/b")

        let relaunched = SidebarDisclosureStore(defaults: defaults)
        XCTAssertEqual(relaunched.collapsedKeys, ["project:a", "folder:/tmp/b"])
        XCTAssertEqual(relaunched.disclosure.limit(for: "project:a"), 5, "Show more lasts only until quit")
        relaunched.toggle("project:a")
        XCTAssertEqual(SidebarDisclosureStore(defaults: defaults).collapsedKeys, ["folder:/tmp/b"])
    }

    func testFallbackTitlesDropTheProjectNameOnlyUnderTheProject() {
        let sandbox = URL(filePath: "/tmp/sidebar-nesting/yardlet-sandbox", directoryHint: .isDirectory)
        let request = "test_calc.py를 실행해서 결과를 알려줘"
        let fallback = SessionTitleProjection.fallbackTitle(firstUserMessage: request, workspaceURL: sandbox)
        XCTAssertEqual(fallback, "yardlet-sandbox · \(request)")
        let group = WorkspaceGroup(workspaceURL: sandbox, sessions: [], project: Project(name: "Sandbox", primaryRoot: sandbox))

        let automatic = task(fallback, in: sandbox, minutesAgo: 0, titleOrigin: .automatic)
        XCTAssertEqual(SidebarProjection.rowTitle(for: automatic, under: group), request)
        XCTAssertEqual(automatic.title, fallback, "The stored title keeps the project for the window title")

        let korean = SessionTitleProjection.fallbackTitle(firstUserMessage: "앱이 잘 작동하니?", workspaceURL: sandbox)
        XCTAssertEqual(korean, "yardlet-sandbox 작동 상태 확인")
        XCTAssertEqual(
            SidebarProjection.rowTitle(for: task(korean, in: sandbox, minutesAgo: 0, titleOrigin: .automatic),
                                       under: group),
            "작동 상태 확인"
        )
        XCTAssertEqual(
            SidebarProjection.rowTitle(for: task("Sandbox · Fix tests", in: sandbox, minutesAgo: 0,
                                                 titleOrigin: .provisional), under: group),
            "Fix tests"
        )
        let worktreeFolder = URL(filePath: "/tmp/yardlet-worktrees/sandbox/fix-tests", directoryHint: .isDirectory)
        let worktree = task("fix-tests · Fix tests", in: worktreeFolder, minutesAgo: 0, titleOrigin: .automatic,
                            origin: sandbox, worktree: "fix-tests")
        XCTAssertEqual(SidebarProjection.rowTitle(for: worktree, under: group), "Fix tests")

        for origin in [SessionTitleOrigin.provider, .manual, .legacy] {
            let other = task(fallback, in: sandbox, minutesAgo: 0, titleOrigin: origin)
            XCTAssertEqual(SidebarProjection.rowTitle(for: other, under: group), fallback)
        }
        XCTAssertEqual(SidebarProjection.rowTitle(
            for: task("website · Fix tests", in: sandbox, minutesAgo: 0, titleOrigin: .automatic), under: group),
            "website · Fix tests")
        XCTAssertEqual(SidebarProjection.rowTitle(
            for: task("Run yardlet-sandbox · now", in: sandbox, minutesAgo: 0, titleOrigin: .automatic), under: group),
            "Run yardlet-sandbox · now")
        XCTAssertEqual(SidebarProjection.rowTitle(
            for: task("yardlet-sandbox · ", in: sandbox, minutesAgo: 0, titleOrigin: .automatic), under: group),
            "yardlet-sandbox · ")
    }

    func testSplitTitlesUnderAProjectDropItsName() {
        let first = task("alpha · Fix parser", in: alpha, minutesAgo: 1, titleOrigin: .automatic)
        let second = task("Provider title", in: alpha, minutesAgo: 2)
        var split = SplitGroup(root: .pane(SplitPane(sessionID: first.id)))
        split.split(.right, placing: second.id)
        let row = SidebarRow(content: .split(split, members: [first, second]))
        let group = WorkspaceGroup(workspaceURL: alpha, sessions: [first, second])
        XCTAssertEqual(SidebarProjection.rowTitle(for: row, under: group), "Fix parser + Provider title")
        XCTAssertEqual(row.title, "alpha · Fix parser + Provider title")
    }

    func testNewStringsAreLocalized() {
        for key in ["No chats", "Expand folder", "Collapse folder", "Show more", "Expanded", "Collapsed",
                    "Group by", "State", "Idle", "New nested task", "Nested under %@",
                    "Clear parent task", "Switch to chat"] {
            XCTAssertEqual(L10n.string(key, languageCode: "en"), key)
            XCTAssertNotEqual(L10n.string(key, languageCode: "ko"), key, key)
        }
        XCTAssertEqual(L10n.string("No chats", languageCode: "ko"), "채팅 없음")
        XCTAssertEqual(L10n.string("Show more", languageCode: "ko"), "더 보기")
    }
}

@MainActor
final class SidebarNestingRenderingTests: XCTestCase {
    func testNestedSidebarRendersWithoutAWindow() throws {
        let yardlet = URL(filePath: "/tmp/sidebar-qa/yardlet-sandbox", directoryHint: .isDirectory)
        let website = URL(filePath: "/tmp/sidebar-qa/website", directoryHint: .isDirectory)
        let notes = URL(filePath: "/tmp/sidebar-qa/notes", directoryHint: .isDirectory)
        let worktreeFolder = URL(filePath: "/tmp/sidebar-qa/worktrees/fix-sidebar", directoryHint: .isDirectory)
        let projects = ProjectStore()
        let yardletProject = projects.ensureProject(forRoot: yardlet)
        let websiteProject = projects.ensureProject(forRoot: website, name: "Website")
        _ = projects.ensureProject(forRoot: notes)
        let now = Date()
        func task(_ title: String, _ harness: HarnessKind, in folder: URL, minutesAgo: Double,
                  status: SessionStatus = .ready, origin: SessionTitleOrigin = .provider, unread: Bool = false,
                  pinned: Bool = false, worktreeOf: URL? = nil) -> SessionRecord {
            SessionRecord(
                harness: harness, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/\(harness.rawValue)"),
                title: title, titleOrigin: origin, status: status, updatedAt: now.addingTimeInterval(-minutesAgo * 60),
                hasUnreadUpdate: unread, completionState: unread ? .completed : .none, isPinned: pinned,
                originWorkspacePath: worktreeOf?.path(percentEncoded: false),
                worktreeName: worktreeOf == nil ? nil : "fix-sidebar"
            )
        }
        let running = task("Nest task rows under their project", .codex, in: yardlet, minutesAgo: 1, status: .running)
        let unread = task("yardlet-sandbox · Run test_calc.py and report the result", .claudeCode, in: yardlet,
                          minutesAgo: 2, status: .completed, origin: .automatic, unread: true)
        let shellBusy = task("Run the release checklist", .claudeCode, in: yardlet, minutesAgo: 3)
        let selected = task("Review the session index migration", .codex, in: yardlet, minutesAgo: 4)
        let worktree = task("fix-sidebar · Fix the sidebar spacing", .codex, in: worktreeFolder, minutesAgo: 5,
                            origin: .automatic, worktreeOf: yardlet)
        let older = (0..<3).map { task("Older task \($0 + 1)", $0 == 1 ? .claudeCode : .codex, in: yardlet,
                                       minutesAgo: Double(10 + $0)) }
        let pinned = task("yardlet-sandbox · Draft the release notes", .claudeCode, in: yardlet, minutesAgo: 6,
                          origin: .automatic, pinned: true)
        let websiteRunning = task("Landing page copy", .claudeCode, in: website, minutesAgo: 7, status: .running)
        let websiteIdle = task("Fix the footer links", .codex, in: website, minutesAgo: 8)
        let sessions = [running, unread, shellBusy, selected, worktree, pinned, websiteRunning, websiteIdle] + older

        let disclosure = SidebarDisclosureStore(defaults: try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("sidebar-qa"))))
        disclosure.collapse(SidebarProjection.disclosureKey(
            for: WorkspaceGroup(workspaceURL: website, sessions: [], project: websiteProject)))
        let groups = projects.visibleGroups(sessions: sessions)
        let layout = SidebarProjection.layout(visibleGroups: groups, allGroups: groups, splits: [], isFiltering: false,
                                              disclosure: disclosure.disclosure, selection: .session(selected.id))
        XCTAssertEqual(layout.sections.map(\.group.displayName), ["yardlet-sandbox", "Website", "notes"])
        XCTAssertEqual(layout.sections[0].rows.count, 5)
        XCTAssertEqual(layout.sections[0].hiddenRowCount, 3)
        XCTAssertTrue(layout.sections[1].isCollapsed)
        XCTAssertTrue(layout.sections[2].showsEmptyState)
        XCTAssertEqual(yardletProject.name, "yardlet-sandbox")

        try render(name: "sidebar-nested", size: NSSize(width: ParityTheme.sidebarWidth, height: 620)) {
            TaskSidebar(layout: layout, allGroups: groups, isRestoring: false, selection: .session(selected.id),
                searchText: .constant(""), onNewTask: {}, onActivate: { _ in }, onNewTaskInProject: { _ in },
                projects: projects, onEditProject: { _ in },
                onArchiveProjectChats: { _ in }, onRemoveProject: { _ in }, onTogglePinned: { _ in },
                onArchive: { _ in }, onDelete: { _ in }, onRename: { _ in }, onMarkRead: { _ in },
                disclosure: disclosure)
                .environment(\.shellBusyTaskIDs, [shellBusy.id])
                .environment(\.scheduledTaskIDs, [unread.id, selected.id, shellBusy.id])
        }

        disclosure.showMore(layout.sections[0].disclosureKey)
        disclosure.expand(layout.sections[1].disclosureKey)
        let opened = SidebarProjection.layout(visibleGroups: groups, allGroups: groups, splits: [], isFiltering: false,
                                              disclosure: disclosure.disclosure, selection: .session(selected.id))
        XCTAssertEqual(opened.sections[0].rows.count, 8)
        try render(name: "sidebar-nested-expanded", size: NSSize(width: ParityTheme.sidebarWidth, height: 720)) {
            TaskSidebar(layout: opened, allGroups: groups, isRestoring: false, selection: .session(selected.id),
                searchText: .constant(""), onNewTask: {}, onActivate: { _ in }, onNewTaskInProject: { _ in },
                projects: projects, onEditProject: { _ in },
                onArchiveProjectChats: { _ in }, onRemoveProject: { _ in }, onTogglePinned: { _ in },
                onArchive: { _ in }, onDelete: { _ in }, onRename: { _ in }, onMarkRead: { _ in },
                disclosure: disclosure)
                .environment(\.shellBusyTaskIDs, [shellBusy.id])
        }
    }

    func testCollapsedParentTaskOffersShowingNestedTasksAsAnAction() throws {
        let alpha = URL(filePath: "/tmp/sidebar-qa/family-alpha", directoryHint: .isDirectory)
        let projects = ProjectStore()
        _ = projects.ensureProject(forRoot: alpha)
        let now = Date()
        let parent = SessionRecord(harness: .claudeCode, workspaceURL: alpha,
                                   runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                   title: "Coordinate release", titleOrigin: .provider, updatedAt: now)
        let child1 = SessionRecord(harness: .codex, workspaceURL: alpha,
                                   runtimeExecutableURL: URL(filePath: "/tmp/codex"),
                                   title: "Run tests", titleOrigin: .provider,
                                   updatedAt: now.addingTimeInterval(-60), parentTaskID: parent.id)
        let child2 = SessionRecord(harness: .codex, workspaceURL: alpha,
                                   runtimeExecutableURL: URL(filePath: "/tmp/codex"),
                                   title: "Update changelog", titleOrigin: .provider,
                                   updatedAt: now.addingTimeInterval(-120), parentTaskID: parent.id)
        let groups = projects.visibleGroups(sessions: [parent, child1, child2])
        let disclosure = SidebarDisclosureStore(defaults: try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("sidebar-family-qa"))))
        let familyKey = SidebarProjection.familyKey(for: parent.id)
        disclosure.collapse(familyKey)

        let size = NSSize(width: ParityTheme.sidebarWidth, height: 340)
        let collapsedLayout = SidebarProjection.layout(visibleGroups: groups, allGroups: groups, splits: [],
                                                       isFiltering: false, disclosure: disclosure.disclosure,
                                                       selection: .session(parent.id))
        try render(name: "sidebar-family-collapsed", size: size) {
            TaskSidebar(layout: collapsedLayout, allGroups: groups, isRestoring: false, selection: .session(parent.id),
                searchText: .constant(""), onNewTask: {}, onActivate: { _ in }, onNewTaskInProject: { _ in },
                projects: projects, onEditProject: { _ in },
                onArchiveProjectChats: { _ in }, onRemoveProject: { _ in }, onTogglePinned: { _ in },
                onArchive: { _ in }, onDelete: { _ in }, onRename: { _ in }, onMarkRead: { _ in },
                disclosure: disclosure)
        }

        let host = WindowlessRender.Host(
            SidebarHost(shown: ShownItem(.session(parent.id)), groups: groups, projects: projects, disclosure: disclosure)
                .frame(width: size.width, height: size.height),
            size: size, appearance: .light)
        defer { host.close() }
        host.settle(passes: 8)
        let show = try WindowlessRender.withAccessibilityTree { () throws -> NSAccessibilityCustomAction in
            func visit(_ node: AnyObject) -> NSAccessibilityCustomAction? {
                for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                    if ((child.accessibilityLabel?() ?? nil) ?? "").hasPrefix(parent.title),
                       let action = ((child.accessibilityCustomActions?() ?? nil) ?? [])
                        .first(where: { $0.name == L10n.string("Show nested sessions") }) {
                        return action
                    }
                    if let found = visit(child) { return found }
                }
                return nil
            }
            return try XCTUnwrap(visit(host.hosting), "The collapsed parent row offers no action to show its nested tasks")
        }
        if let handler = show.handler {
            XCTAssertTrue(handler())
        } else if let target = show.target as? NSObject, let selector = show.selector {
            _ = target.perform(selector, with: show)
        }
        XCTAssertFalse(disclosure.isCollapsed(familyKey), "The row's action did not show the nested tasks")

        let expandedLayout = SidebarProjection.layout(visibleGroups: groups, allGroups: groups, splits: [],
                                                      isFiltering: false, disclosure: disclosure.disclosure,
                                                      selection: .session(parent.id))
        try render(name: "sidebar-family-expanded", size: size) {
            TaskSidebar(layout: expandedLayout, allGroups: groups, isRestoring: false, selection: .session(parent.id),
                searchText: .constant(""), onNewTask: {}, onActivate: { _ in }, onNewTaskInProject: { _ in },
                projects: projects, onEditProject: { _ in },
                onArchiveProjectChats: { _ in }, onRemoveProject: { _ in }, onTogglePinned: { _ in },
                onArchive: { _ in }, onDelete: { _ in }, onRename: { _ in }, onMarkRead: { _ in },
                disclosure: disclosure)
        }
    }

    func testGoingToATaskInACollapsedProjectOpensIt() throws {
        let alpha = URL(filePath: "/tmp/sidebar-qa/alpha", directoryHint: .isDirectory)
        let beta = URL(filePath: "/tmp/sidebar-qa/beta", directoryHint: .isDirectory)
        let projects = ProjectStore()
        _ = projects.ensureProject(forRoot: alpha)
        _ = projects.ensureProject(forRoot: beta)
        let first = SessionRecord(harness: .codex, workspaceURL: alpha, runtimeExecutableURL: URL(filePath: "/tmp/codex"),
                                  title: "First", titleOrigin: .provider)
        let second = SessionRecord(harness: .claudeCode, workspaceURL: alpha,
                                   runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Second")
        let other = SessionRecord(harness: .codex, workspaceURL: beta, runtimeExecutableURL: URL(filePath: "/tmp/codex"),
                                  title: "Other")
        let groups = projects.visibleGroups(sessions: [first, second, other])
        let suite = testDefaultsSuite("sidebar-qa")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let disclosure = SidebarDisclosureStore(defaults: defaults)
        let alphaKey: String? = SidebarProjection.disclosureKey(for: try XCTUnwrap(groups.first {
            $0.displayName == "alpha"
        }))
        XCTAssertEqual(alphaKey?.hasPrefix("project:"), true)
        disclosure.collapse(try XCTUnwrap(alphaKey))
        let shown = ShownItem(.session(first.id))

        let hosting = NSHostingView(rootView: SidebarHost(shown: shown, groups: groups, projects: projects,
                                                          disclosure: disclosure)
            .frame(width: ParityTheme.sidebarWidth, height: 400))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: ParityTheme.sidebarWidth, height: 400),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.contentView = nil; window.close() }
        settle(hosting)
        XCTAssertFalse(disclosure.isCollapsed(try XCTUnwrap(alphaKey)), "The shown task's project opens")

        disclosure.collapse(try XCTUnwrap(alphaKey))
        settle(hosting)
        XCTAssertTrue(disclosure.isCollapsed(try XCTUnwrap(alphaKey)), "Collapsing around the shown task holds")

        shown.item = .session(other.id)
        settle(hosting)
        XCTAssertTrue(disclosure.isCollapsed(try XCTUnwrap(alphaKey)))

        shown.item = .session(second.id)
        settle(hosting)
        XCTAssertFalse(disclosure.isCollapsed(try XCTUnwrap(alphaKey)))
    }

    func testClickingAProjectRowCollapsesAndExpandsIt() throws {
        let alpha = URL(filePath: "/tmp/sidebar-qa/click-alpha", directoryHint: .isDirectory)
        let projects = ProjectStore()
        _ = projects.ensureProject(forRoot: alpha)
        let first = SessionRecord(harness: .codex, workspaceURL: alpha, runtimeExecutableURL: URL(filePath: "/tmp/codex"),
                                  title: "First", titleOrigin: .provider)
        let groups = projects.visibleGroups(sessions: [first])
        let key = SidebarProjection.disclosureKey(for: try XCTUnwrap(groups.first))
        let suite = testDefaultsSuite("sidebar-qa")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let disclosure = SidebarDisclosureStore(defaults: defaults)
        let hosting = NSHostingView(rootView: SidebarHost(shown: ShownItem(.home), groups: groups, projects: projects,
                                                          disclosure: disclosure)
            .frame(width: ParityTheme.sidebarWidth, height: 400))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: ParityTheme.sidebarWidth, height: 400),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.contentView = nil; window.close() }
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        hosting.display()
        settle(hosting)

        let row = NSPoint(x: ParityTheme.sidebarWidth / 2, y: 400 - 127)
        click(at: row, in: window)
        settle(hosting)
        XCTAssertTrue(disclosure.isCollapsed(key))
        click(at: row, in: window)
        settle(hosting)
        XCTAssertFalse(disclosure.isCollapsed(key))
    }

    private func click(at point: NSPoint, in window: NSWindow) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ) else { continue }
            window.sendEvent(event)
        }
    }

    private func settle(_ hosting: NSView) {
        for _ in 0..<6 {
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
    }

    private func render<Content: View>(name: String, size: NSSize, @ViewBuilder content: () -> Content) throws {
        try WindowlessRender.hostedInBothAppearances(name, in: WindowlessRender.directory("sidebar-qa"), size: size) {
            content()
                .environment(\.colorScheme, $0.colorScheme)
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(ParityTheme.sidebar)
        }
    }
}

@MainActor
@Observable
private final class ShownItem {
    var item: WindowItem
    init(_ item: WindowItem) { self.item = item }
}

@MainActor
private struct SidebarHost: View {
    let shown: ShownItem
    let groups: [WorkspaceGroup]
    let projects: ProjectStore
    let disclosure: SidebarDisclosureStore

    var body: some View {
        let layout = SidebarProjection.layout(visibleGroups: groups, allGroups: groups, splits: [], isFiltering: false,
                                              disclosure: disclosure.disclosure, selection: shown.item)
        TaskSidebar(layout: layout, allGroups: groups, isRestoring: false, selection: shown.item,
            searchText: .constant(""), onNewTask: {}, onActivate: { shown.item = $0 }, onNewTaskInProject: { _ in },
            projects: projects, onEditProject: { _ in },
            onArchiveProjectChats: { _ in }, onRemoveProject: { _ in }, onTogglePinned: { _ in },
            onArchive: { _ in }, onDelete: { _ in }, onRename: { _ in }, onMarkRead: { _ in },
            disclosure: disclosure)
    }
}
