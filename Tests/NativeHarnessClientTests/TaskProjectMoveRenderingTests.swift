import AppKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import NativeHarnessClient

@MainActor
final class TaskProjectMoveRenderingTests: XCTestCase {
    func testTheSidebarShowsAMovedChatUnderItsNewProject() throws {
        let home = URL(filePath: "/tmp/move-project-qa/home", directoryHint: .isDirectory)
        let thirteen = URL(filePath: "/tmp/move-project-qa/13weeks", directoryHint: .isDirectory)
        let sandbox = URL(filePath: "/tmp/move-project-qa/yardlet-sandbox", directoryHint: .isDirectory)
        let projects = ProjectStore(chatWorkspaceHome: home)
        let thirteenProject = projects.ensureProject(forRoot: thirteen, name: "13 Weeks")
        _ = projects.ensureProject(forRoot: sandbox)
        let now = Date()
        func task(_ title: String, _ harness: HarnessKind, in folder: URL, minutesAgo: Double,
                  projectID: UUID? = nil, status: SessionStatus = .ready, unread: Bool = false) -> SessionRecord {
            SessionRecord(harness: harness, workspaceURL: folder,
                          runtimeExecutableURL: URL(filePath: "/tmp/\(harness.rawValue)"),
                          title: title, titleOrigin: .provider, status: status,
                          updatedAt: now.addingTimeInterval(-minutesAgo * 60), hasUnreadUpdate: unread,
                          completionState: unread ? .completed : .none, projectID: projectID)
        }
        let game = task("Finish the OpenAI Game 2026 web game", .codex,
                        in: home.appending(path: "Documents/Codex/2026-08-25/new-chat", directoryHint: .isDirectory),
                        minutesAgo: 2)
        let trip = task("Plan the weekend trip", .claudeCode,
                        in: home.appending(path: "Library/Application Support/Claude/scratch-workspaces/a/b/scratch-1",
                                           directoryHint: .isDirectory), minutesAgo: 4)
        let weekly = task("Organize the weekly study plan", .codex, in: thirteen, minutesAgo: 30, projectID: thirteenProject.id,
                          unread: true)
        let sandboxTask = task("Nest task rows under their project", .claudeCode, in: sandbox, minutesAgo: 8,
                               status: .running)
        let before = [game, trip, weekly, sandboxTask]
        let options = TaskProjectMove.options(
            for: game, visibleProjects: projects.visibleGroups(sessions: before).compactMap(\.project),
            projects: projects.projects)
        XCTAssertTrue(options.allows(thirteenProject))
        let moved = TaskProjectMove.moved(game, to: thirteenProject)
        let after = [moved, trip, weekly, sandboxTask]
        XCTAssertEqual(projects.chats(sessions: before).map(\.id), [game.id, trip.id])
        XCTAssertEqual(projects.chats(sessions: after).map(\.id), [trip.id])

        let suite = testDefaultsSuite("move-project-qa")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let disclosure = SidebarDisclosureStore(defaults: defaults)
        func sidebar(_ sessions: [SessionRecord]) -> TaskSidebar {
            let groups = projects.visibleGroups(sessions: sessions)
            let chats = projects.chats(sessions: sessions)
            let layout = SidebarProjection.layout(visibleGroups: groups, allGroups: groups, chats: chats, splits: [],
                                                  isFiltering: false, disclosure: disclosure.disclosure,
                                                  selection: .session(game.id))
            return TaskSidebar(layout: layout, allGroups: groups, isRestoring: false, selection: .session(game.id),
                searchText: .constant(""), onNewTask: {}, onActivate: { _ in }, onNewTaskInProject: { _ in },
                projects: projects, onEditProject: { _ in },
                onArchiveProjectChats: { _ in }, onRemoveProject: { _ in }, onTogglePinned: { _ in },
                onArchive: { _ in }, onDelete: { _ in }, onRename: { _ in }, onMarkRead: { _ in },
                disclosure: disclosure)
        }

        let size = NSSize(width: ParityTheme.sidebarWidth, height: 420)
        let directory = try WindowlessRender.directory("move-project-qa")
        for (name, sessions) in [("sidebar-before-move", before), ("sidebar-after-move", after)] {
            try WindowlessRender.hostedInBothAppearances(name, in: directory, size: size) {
                sidebar(sessions)
                    .environment(\.colorScheme, $0.colorScheme)
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .background(ParityTheme.sidebar)
            }
        }

        let host = WindowlessRender.Host(
            sidebar(after).frame(width: size.width, height: size.height, alignment: .top), size: size)
        defer { host.close() }
        host.settle()
        let elements = host.accessibilityElements()
        func index(where matches: (WindowlessRender.AccessibilityElement) -> Bool, _ what: String) throws -> Int {
            try XCTUnwrap(elements.firstIndex(where: matches), "\(what): \(elements)")
        }
        func index(of text: String) throws -> Int {
            try index(where: { $0.label == text || $0.value == text }, text)
        }
        let chatsTitle = try index(of: L10n.string("Chats"))
        let projectsTitle = try index(of: L10n.string("Projects"))
        let movedRow = try index(of: "Finish the OpenAI Game 2026 web game, Codex")
        XCTAssertTrue((chatsTitle..<projectsTitle).contains(try index(of: "Plan the weekend trip, Claude Code")))
        XCTAssertGreaterThan(movedRow, projectsTitle)
        XCTAssertGreaterThan(movedRow, try index(where: { $0.label.contains("13 Weeks") }, "13 Weeks"))
        XCTAssertLessThan(movedRow, try index(where: { $0.label.contains("yardlet-sandbox") }, "yardlet-sandbox"))
    }

    func testARowsMenuMovesATaskInItsProjectsFolderToChats() async throws {
        let home = URL(filePath: "/tmp/move-project-qa/home", directoryHint: .isDirectory)
        let yardlet = URL(filePath: "/tmp/move-project-qa/yardlet", directoryHint: .isDirectory)
        let website = URL(filePath: "/tmp/move-project-qa/website", directoryHint: .isDirectory)
        let projects = ProjectStore(chatWorkspaceHome: home)
        _ = projects.ensureProject(forRoot: yardlet, name: "Yardlet")
        _ = projects.ensureProject(forRoot: website, name: "Website")
        let now = Date()
        func task(_ title: String, _ harness: HarnessKind, in folder: URL, minutesAgo: Double,
                  status: SessionStatus = .ready) -> SessionRecord {
            SessionRecord(harness: harness, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/agent"),
                          title: title, titleOrigin: .provider, status: status,
                          updatedAt: now.addingTimeInterval(-minutesAgo * 60))
        }
        let post = task("Draft the launch post", .claudeCode, in: yardlet, minutesAgo: 3)
        let build = task("Fix the release build", .codex, in: yardlet, minutesAgo: 12, status: .running)
        let trip = task("Plan the weekend trip", .claudeCode,
                        in: home.appending(path: "Library/Application Support/Claude/scratch-workspaces/a/b/scratch-1",
                                           directoryHint: .isDirectory), minutesAgo: 5)
        let hero = task("Redesign the hero section", .codex, in: website, minutesAgo: 40)
        let store = SessionStore(sessions: [post, build, trip, hero])
        let disclosure = SidebarDisclosureStore(defaults: try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("move-to-chats-qa"))))
        var moves: [String] = []
        func view(_ scheme: ColorScheme) -> some View {
            let groups = projects.visibleGroups(sessions: store.sessions)
            let layout = SidebarProjection.layout(visibleGroups: groups, allGroups: groups,
                                                  chats: projects.chats(sessions: store.sessions), splits: [],
                                                  isFiltering: false, disclosure: disclosure.disclosure,
                                                  selection: .session(post.id))
            return TaskSidebar(layout: layout, allGroups: groups, isRestoring: false, selection: .session(post.id),
                searchText: .constant(""), onNewTask: {}, onActivate: { _ in }, onNewTaskInProject: { _ in },
                projects: projects, onEditProject: { _ in },
                onArchiveProjectChats: { _ in }, onRemoveProject: { _ in }, onTogglePinned: { _ in },
                onArchive: { _ in }, onDelete: { _ in }, onRename: { _ in }, onMarkRead: { _ in },
                onMoveToProject: { session, project in
                    moves.append("\(session.title) → \(project?.name ?? "Chats")")
                    let moved = TaskProjectMove.moved(session, to: project)
                    Task { try? await store.moveSession(id: session.id, toProject: moved.projectID,
                                                        additionalRoots: moved.additionalRoots) }
                },
                disclosure: disclosure)
                .tint(Color.primary)
                .environment(\.colorScheme, scheme)
                .frame(width: ParityTheme.sidebarWidth, height: 380, alignment: .top)
                .background(ParityTheme.sidebar)
        }
        let size = NSSize(width: ParityTheme.sidebarWidth, height: 380)
        let directory = try WindowlessRender.directory("move-project-qa")

        let host = WindowlessRender.Host(view(.light), size: size, appearance: .light)
        defer { host.close() }
        host.settle()
        let row = try rowFrame(post.title, in: host)
        let click = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: NSPoint(x: row.midX, y: size.height - row.midY),
            modifierFlags: [], timestamp: 0, windowNumber: host.window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        var target = host.hosting.hitTest(click.locationInWindow)
        var menu: NSMenu?
        while let view = target, menu == nil { menu = view.menu(for: click); target = view.superview }
        let items = try XCTUnwrap(menu).items
        let toProject = try XCTUnwrap(items.firstIndex { $0.title == L10n.string("Move to project") })
        let toChats = try XCTUnwrap(items.firstIndex { $0.title == L10n.string("Move to Chats") })
        XCTAssertEqual(toChats, toProject + 1, "Move to Chats follows Move to project")
        XCTAssertEqual(items[toProject].submenu?.items.map(\.title), ["Website"])

        let lines = MenuLine.lines(items)
        let menuSize = NSSize(width: ParityTheme.sidebarWidth + 260, height: 480)
        try WindowlessRender.hostedInBothAppearances("move-to-chats-menu", in: directory, size: menuSize) { appearance in
            HStack(alignment: .top, spacing: 0) {
                view(appearance.colorScheme)
                MenuPanel(lines: lines, width: 230, highlighted: toChats)
                    .padding(.top, row.midY - 4)
                    .padding(.leading, -40)
                Spacer(minLength: 0)
            }
            .frame(width: menuSize.width, height: menuSize.height, alignment: .topLeading)
            .background(appearance == .dark ? Color(white: 0.1) : Color(white: 0.85))
            .environment(\.colorScheme, appearance.colorScheme)
        }
        let keys = ["Open in New Tab", "Open in Split View", "Open in Side Panel", "Pin", "Unpin", "Rename…",
                    "Mark task as read", "Mark task as unread", "Move up one level", "Move under task",
                    "Detach to top level", "Move to project", "Move to Chats", "Archive", "Delete task"]
        for language in ["en", "ko"] {
            let translated = items.map { item in
                let copy = item.copy() as! NSMenuItem
                copy.title = keys.first { L10n.string($0) == item.title }.map { L10n.string($0, languageCode: language) }
                    ?? item.title
                return copy
            }
            let panelSize = NSSize(width: 250, height: MenuPanel.height(lines) + 20)
            try WindowlessRender.hostedInBothAppearances("move-to-chats-menu-\(language)", in: directory,
                                                         size: panelSize) { appearance in
                MenuPanel(lines: MenuLine.lines(translated), width: 230, highlighted: toChats)
                    .frame(width: panelSize.width, height: panelSize.height)
                    .background(appearance == .dark ? Color(white: 0.1) : Color(white: 0.85))
                    .environment(\.colorScheme, appearance.colorScheme)
            }
        }

        try XCTUnwrap(menu).performActionForItem(at: toChats)
        try await waitUntil { store.sessions.first { $0.id == post.id }?.isMovedToChats == true }
        XCTAssertEqual(moves, ["Draft the launch post → Chats"])
        let moved = try XCTUnwrap(store.sessions.first { $0.id == post.id })
        XCTAssertEqual(moved.workspaceURL, yardlet.standardizedFileURL)
        XCTAssertEqual(Set(projects.chats(sessions: store.sessions).map(\.id)), [post.id, trip.id])
        try WindowlessRender.hostedInBothAppearances("move-to-chats-moved", in: directory, size: size) { appearance in
            view(appearance.colorScheme)
        }
        host.hosting.rootView = view(.light)
        host.settle()
        let elements = host.accessibilityElements()
        func index(where matches: (WindowlessRender.AccessibilityElement) -> Bool, _ what: String) throws -> Int {
            try XCTUnwrap(elements.firstIndex(where: matches), "\(what): \(elements)")
        }
        let chatsTitle = try index(where: { $0.label == L10n.string("Chats") || $0.value == L10n.string("Chats") }, "Chats")
        let projectsTitle = try index(where: { $0.label == L10n.string("Projects") || $0.value == L10n.string("Projects") },
                                      "Projects")
        let movedRow = try index(where: { $0.label.hasPrefix(post.title) }, post.title)
        XCTAssertTrue((chatsTitle..<projectsTitle).contains(movedRow), "Listed under Chats, above the projects")
        XCTAssertGreaterThan(try index(where: { $0.label.hasPrefix(build.title) }, build.title), projectsTitle,
                             "The project's other task stays in it")
    }

    func testMakingAChatAProjectAsksWithTheNewProjectSheet() throws {
        let home = URL(filePath: "/tmp/move-project-qa/home", directoryHint: .isDirectory)
        let folder = home.appending(path: "Documents/Yardlet/2026-11-20/new-chat-2", directoryHint: .isDirectory)
        let projects = ProjectStore(chatWorkspaceHome: home)
        let chat = SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/agent"),
                                 title: "Plan the weekend trip", titleOrigin: .provider, status: .ready)
        XCTAssertTrue(TaskProjectMove.options(for: chat, visibleProjects: [], projects: projects.projects).canMakeProject)
        let request = NewProjectRequest(session: chat, name: TaskProjectMove.projectName(for: chat))
        let size = NSSize(width: 520, height: 300)
        func sheet(_ scheme: ColorScheme) -> some View {
            NewProjectSheet(request: request) { _, _ in XCTFail("Nothing is made before Create") }
                .environment(\.colorScheme, scheme)
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(ParityTheme.canvas)
        }

        let host = WindowlessRender.Host(sheet(.light), size: size, appearance: .light)
        defer { host.close() }
        host.settle()
        let editor = try XCTUnwrap(host.window.firstResponder as? NSTextView, "The name has the keyboard")
        XCTAssertEqual(editor.string, "Plan the weekend trip")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: editor.string.utf16.count),
                       "All of the name is selected")
        XCTAssertTrue(projects.projects.isEmpty)

        let directory = try WindowlessRender.directory("move-project-qa")
        try WindowlessRender.hostedInBothAppearances("new-project-sheet", in: directory, size: size) { appearance in
            sheet(appearance.colorScheme)
        }
    }

    func testProjectsIsListedWhileAChatIsDraggedWithNoProjects() async throws {
        guard UTType.yardletTaskReference.conforms(to: .data) else {
            return XCTFail("No registered bundle declares \(UTType.yardletTaskReference.identifier), "
                           + "so a drop cannot read the task")
        }
        let home = URL(filePath: "/tmp/move-project-qa/home", directoryHint: .isDirectory)
        let projects = ProjectStore(chatWorkspaceHome: home)
        let now = Date()
        func chat(_ title: String, in folder: String, minutesAgo: Double) -> SessionRecord {
            SessionRecord(harness: .claudeCode,
                          workspaceURL: home.appending(path: "Documents/Yardlet/2026-11-20/\(folder)", directoryHint: .isDirectory),
                          runtimeExecutableURL: URL(filePath: "/tmp/agent"), title: title, titleOrigin: .provider,
                          status: .ready, updatedAt: now.addingTimeInterval(-minutesAgo * 60))
        }
        let trip = chat("Plan the weekend trip", in: "new-chat", minutesAgo: 3)
        let desks = chat("Compare standing desks", in: "new-chat-2", minutesAgo: 20)
        let sessions = [trip, desks]
        let disclosure = SidebarDisclosureStore(
            defaults: try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("projects-drop-qa"))))
        let chatDrag = SidebarChatDrag()
        var made: [String] = []
        func sidebar(_ scheme: ColorScheme = .light, makesProjects: Bool = true) -> some View {
            let groups = projects.visibleGroups(sessions: sessions)
            let layout = SidebarProjection.layout(visibleGroups: groups, allGroups: groups,
                                                  chats: projects.chats(sessions: sessions), splits: [],
                                                  isFiltering: false, disclosure: disclosure.disclosure,
                                                  selection: .session(trip.id))
            return TaskSidebar(layout: layout, allGroups: groups, isRestoring: false, selection: .session(trip.id),
                searchText: .constant(""), onNewTask: {}, onActivate: { _ in }, onNewTaskInProject: { _ in },
                onAddProject: {}, projects: projects, onEditProject: { _ in },
                onArchiveProjectChats: { _ in }, onRemoveProject: { _ in }, onTogglePinned: { _ in },
                onArchive: { _ in }, onDelete: { _ in }, onRename: { _ in }, onMarkRead: { _ in },
                onMakeProject: makesProjects ? { made.append($0.title) } : nil, disclosure: disclosure)
                .environment(\.sidebarChatDrag, chatDrag)
                .tint(Color.primary)
                .environment(\.colorScheme, scheme)
                .frame(width: ParityTheme.sidebarWidth, height: 300, alignment: .top)
                .background(ParityTheme.sidebar)
        }
        let size = NSSize(width: ParityTheme.sidebarWidth, height: 300)
        func isTitle(_ text: String) -> (WindowlessRender.AccessibilityElement) -> Bool {
            { $0.label == text || $0.value == text }
        }
        func listsProjects(_ host: WindowlessRender.Host<some View>) -> Bool {
            host.accessibilityElements().contains(where: isTitle(L10n.string("Projects")))
        }
        func middle(_ frame: CGRect) -> NSPoint { NSPoint(x: frame.midX, y: size.height - frame.midY) }

        let host = WindowlessRender.Host(sidebar(), size: size, appearance: .light)
        defer { host.close() }
        host.settle()
        XCTAssertFalse(listsProjects(host), "With no projects and no drag, the sidebar is as it was")

        _ = SidebarNesting.dragging(desks.id)
        chatDrag.setDragging(true)
        host.settle()
        let shown = host.accessibilityElements()
        let chatsTitle = try XCTUnwrap(shown.firstIndex(where: isTitle(L10n.string("Chats"))), "\(shown)")
        let projectsTitle = try XCTUnwrap(shown.firstIndex(where: isTitle(L10n.string("Projects"))), "\(shown)")
        let lastChat = try XCTUnwrap(shown.lastIndex { $0.label.hasPrefix(desks.title) }, "\(shown)")
        XCTAssertTrue(chatsTitle < lastChat && lastChat < projectsTitle, "Under the chats: \(shown)")

        let directory = try WindowlessRender.directory("move-project-qa")
        for appearance in WindowlessRender.Appearance.allCases {
            let shot = WindowlessRender.Host(sidebar(appearance.colorScheme), size: size, appearance: appearance)
            defer { shot.close() }
            shot.settle()
            let drag = try TaskRowDrag(desks.id, at: middle(try textFrame(L10n.string("Projects"), in: shot)),
                                       in: shot.window)
            defer { drag.close() }
            let destination = try XCTUnwrap(drag.destination(in: shot.hosting))
            _ = destination.draggingEntered(drag)
            XCTAssertEqual(destination.draggingUpdated(drag), .move, "A chat can become a project")
            shot.settle(passes: 3)
            try WindowlessRender.writePNG(try shot.capture().bitmap,
                                          to: directory.appending(path: "projects-drop-target-\(appearance.suffix).png"))
            destination.draggingExited(drag)
        }

        let drag = try TaskRowDrag(desks.id, at: middle(try textFrame(L10n.string("Projects"), in: host)), in: host.window)
        defer { drag.close() }
        let destination = try XCTUnwrap(drag.destination(in: host.hosting))
        _ = destination.draggingEntered(drag)
        _ = destination.draggingUpdated(drag)
        XCTAssertTrue(destination.performDragOperation(drag))
        try await waitUntil { made == [desks.title] }

        let remote = WindowlessRender.Host(sidebar(makesProjects: false), size: size)
        defer { remote.close() }
        remote.settle()
        XCTAssertFalse(listsProjects(remote), "Another Mac's window makes no project here")

        chatDrag.setDragging(false)
        host.settle()
        XCTAssertFalse(listsProjects(host), "Gone once the drag ends")
    }

    func testATaskDroppedOnAProjectMovesThereAndAChatDroppedOnProjectsBecomesOne() async throws {
        guard UTType.yardletTaskReference.conforms(to: .data) else {
            return XCTFail("No registered bundle declares \(UTType.yardletTaskReference.identifier), "
                           + "so a drop cannot read the task")
        }
        let home = URL(filePath: "/tmp/move-project-qa/home", directoryHint: .isDirectory)
        let website = URL(filePath: "/tmp/move-project-qa/website", directoryHint: .isDirectory)
        let projects = ProjectStore(chatWorkspaceHome: home)
        _ = projects.ensureProject(forRoot: website, name: "Website")
        let now = Date()
        func task(_ title: String, in folder: URL, minutesAgo: Double) -> SessionRecord {
            SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/agent"),
                          title: title, titleOrigin: .provider, status: .ready,
                          updatedAt: now.addingTimeInterval(-minutesAgo * 60))
        }
        func chatFolder(_ name: String) -> URL {
            home.appending(path: "Documents/Yardlet/2026-11-20/\(name)", directoryHint: .isDirectory)
        }
        let trip = task("Plan the weekend trip", in: chatFolder("new-chat"), minutesAgo: 3)
        let desks = task("Compare standing desks", in: chatFolder("new-chat-2"), minutesAgo: 20)
        let hero = task("Redesign the hero section", in: website, minutesAgo: 40)
        let sessions = [trip, desks, hero]
        let disclosure = SidebarDisclosureStore(
            defaults: try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("project-drop-qa"))))
        var moves: [String] = []
        var made: [String] = []
        func view(_ scheme: ColorScheme) -> some View {
            let groups = projects.visibleGroups(sessions: sessions)
            let layout = SidebarProjection.layout(visibleGroups: groups, allGroups: groups,
                                                  chats: projects.chats(sessions: sessions), splits: [],
                                                  isFiltering: false, disclosure: disclosure.disclosure,
                                                  selection: .session(trip.id))
            return TaskSidebar(layout: layout, allGroups: groups, isRestoring: false, selection: .session(trip.id),
                searchText: .constant(""), onNewTask: {}, onActivate: { _ in }, onNewTaskInProject: { _ in },
                onAddProject: {}, projects: projects, onEditProject: { _ in },
                onArchiveProjectChats: { _ in }, onRemoveProject: { _ in }, onTogglePinned: { _ in },
                onArchive: { _ in }, onDelete: { _ in }, onRename: { _ in }, onMarkRead: { _ in },
                onMoveToProject: { session, project in moves.append("\(session.title) → \(project?.name ?? "Chats")") },
                onMakeProject: { made.append($0.title) },
                disclosure: disclosure)
                .tint(Color.primary)
                .environment(\.colorScheme, scheme)
                .frame(width: ParityTheme.sidebarWidth, height: 360, alignment: .top)
                .background(ParityTheme.sidebar)
        }
        let size = NSSize(width: ParityTheme.sidebarWidth, height: 360)
        let directory = try WindowlessRender.directory("move-project-qa")
        func middle(_ frame: CGRect) -> NSPoint { NSPoint(x: frame.midX, y: size.height - frame.midY) }

        for appearance in WindowlessRender.Appearance.allCases {
            let host = WindowlessRender.Host(view(appearance.colorScheme), size: size, appearance: appearance)
            defer { host.close() }
            host.settle()
            let onProject = middle(try rowFrame(L10n.format("Project %@", "Website"), in: host))
            let onProjects = middle(try textFrame(L10n.string("Projects"), in: host))
            func over(_ task: SessionRecord, _ location: NSPoint, capture name: String? = nil) throws -> NSDragOperation {
                _ = SidebarNesting.dragging(task.id)
                let drag = try TaskRowDrag(task.id, at: location, in: host.window)
                defer { drag.close() }
                let destination = try XCTUnwrap(drag.destination(in: host.hosting))
                _ = destination.draggingEntered(drag)
                let operation = destination.draggingUpdated(drag)
                host.settle(passes: 3)
                if let name {
                    try WindowlessRender.writePNG(try host.capture().bitmap,
                                                  to: directory.appending(path: "\(name)-\(appearance.suffix).png"))
                }
                destination.draggingExited(drag)
                host.settle(passes: 2)
                return operation
            }
            XCTAssertEqual(try over(trip, onProject, capture: "drop-on-project"), .move, "A chat can move to Website")
            XCTAssertEqual(try over(hero, onProject), [], "A task in Website stays where it is")
            XCTAssertEqual(try over(desks, onProjects, capture: "drop-on-projects"), .move, "A chat can become a project")
            XCTAssertEqual(try over(hero, onProjects), [], "A task in a project has its project")
        }

        let host = WindowlessRender.Host(view(.light), size: size, appearance: .light)
        defer { host.close() }
        host.settle()
        func drop(_ task: SessionRecord, at location: NSPoint) throws -> TaskRowDrag {
            _ = SidebarNesting.dragging(task.id)
            let drag = try TaskRowDrag(task.id, at: location, in: host.window)
            let destination = try XCTUnwrap(drag.destination(in: host.hosting))
            _ = destination.draggingEntered(drag)
            _ = destination.draggingUpdated(drag)
            XCTAssertTrue(destination.performDragOperation(drag))
            return drag
        }
        let onProject = try drop(trip, at: middle(try rowFrame(L10n.format("Project %@", "Website"), in: host)))
        defer { onProject.close() }
        try await waitUntil { moves == ["Plan the weekend trip → Website"] }
        let onProjects = try drop(desks, at: middle(try textFrame(L10n.string("Projects"), in: host)))
        defer { onProjects.close() }
        try await waitUntil { made == ["Compare standing desks"] }
        XCTAssertEqual(moves, ["Plan the weekend trip → Website"], "The drop on Projects moves nothing else")
    }

    private func textFrame(_ text: String, in host: WindowlessRender.Host<some View>) throws -> CGRect {
        host.hosting.layoutSubtreeIfNeeded()
        let window = host.window, height = host.hosting.bounds.height
        return try WindowlessRender.withAccessibilityTree {
            func find(_ node: AnyObject) -> CGRect? {
                for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                    let label = (child.accessibilityLabel?() ?? nil) ?? ""
                    let value = ((child.accessibilityValue?() as Any??) ?? nil) as? String ?? ""
                    if label == text || value == text, let screen = child.accessibilityFrame?(), screen.height > 0 {
                        let frame = window.convertFromScreen(screen)
                        return CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
                    }
                    if let found = find(child) { return found }
                }
                return nil
            }
            return try XCTUnwrap(find(host.hosting), "No \(text)")
        }
    }

    private func rowFrame(_ title: String, in host: WindowlessRender.Host<some View>) throws -> CGRect {
        host.hosting.layoutSubtreeIfNeeded()
        let window = host.window, height = host.hosting.bounds.height
        return try WindowlessRender.withAccessibilityTree {
            func find(_ node: AnyObject) -> CGRect? {
                for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                    if ((child.accessibilityLabel?() ?? nil) ?? "").hasPrefix(title),
                       let screen = child.accessibilityFrame?(), screen.height > 0 {
                        let frame = window.convertFromScreen(screen)
                        return CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
                    }
                    if let found = find(child) { return found }
                }
                return nil
            }
            return try XCTUnwrap(find(host.hosting), "No row \(title)")
        }
    }
}
