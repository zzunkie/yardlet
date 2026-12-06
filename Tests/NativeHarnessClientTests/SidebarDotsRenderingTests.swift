import AppKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import NativeHarnessClient

@MainActor
final class SidebarDotsRenderingTests: XCTestCase {
    private let now = Date()
    private var minutes = 0.0
    private let monitor = TaskResourceMonitor(table: FakeProcessTable())
    private let pullRequests = TaskPullRequestMonitor()

    private func task(_ title: String, _ harness: HarnessKind, in folder: URL, status: SessionStatus = .ready,
                      completion: SessionCompletionState = .none, unread: Bool = false, pinned: Bool = false,
                      parent: SessionRecord? = nil) -> SessionRecord {
        minutes += 1
        return SessionRecord(harness: harness, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/agent"),
                             title: title, titleOrigin: .provider, status: status,
                             updatedAt: now.addingTimeInterval(-minutes * 60), hasUnreadUpdate: unread,
                             completionState: completion, isPinned: pinned, parentTaskID: parent?.id)
    }

    private func sidebar(projects: ProjectStore, sessions: [SessionRecord], chats: [SessionRecord] = [],
                         details: [UUID: TaskAttentionDetail], splits: [SplitGroup] = [], collapsed: Set<String> = [],
                         selected: SessionRecord?, waiting: Set<UUID> = [],
                         archivedParents: [UUID: UUID] = [:], rowLimit: Int? = nil,
                         onNest: @escaping (UUID, UUID?) -> Void = { _, _ in },
                         onNewNestedTask: ((SessionRecord) -> Void)? = nil,
                         disclosure givenDisclosure: SidebarDisclosureStore? = nil,
                         onActivate: @escaping (WindowItem) -> Void = { _ in }) -> some View {
        let groups = projects.visibleGroups(sessions: sessions)
        let selection = selected.map { WindowItem.session($0.id) } ?? .home
        let disclosure = givenDisclosure
            ?? SidebarDisclosureStore(defaults: UserDefaults(suiteName: testDefaultsSuite("SidebarDots"))!)
        for key in collapsed { disclosure.collapse(key) }
        let layout = SidebarProjection.layout(
            visibleGroups: groups, allGroups: groups, chats: chats, splits: splits, isFiltering: false,
            disclosure: SidebarDisclosure(collapsedKeys: collapsed, rowLimit: rowLimit), selection: selection,
            waiting: waiting, archivedParents: archivedParents)
        return TaskSidebar(layout: layout, allGroups: groups, isRestoring: false, selection: selection,
            searchText: .constant(""), onNewTask: {}, onActivate: onActivate, onNewTaskInProject: { _ in },
            projects: projects, onEditProject: { _ in },
            onArchiveProjectChats: { _ in }, onRemoveProject: { _ in }, onTogglePinned: { _ in },
            onArchive: { _ in }, onDelete: { _ in }, onRename: { _ in }, onMarkRead: { _ in },
            onNest: onNest, onNewNestedTask: onNewNestedTask, disclosure: disclosure)
            .environment(monitor)
            .environment(pullRequests)
            .environment(\.taskAttentionDetails, details)
            .tint(Color.primary)
    }

    private func render(_ name: String, height: CGFloat, _ view: some View) throws -> [WindowlessRender.AccessibilityElement] {
        let directory = try WindowlessRender.directory("sidebar-dots-qa")
        let size = NSSize(width: ParityTheme.sidebarWidth, height: height)
        let captures = try WindowlessRender.hostedInBothAppearances(name, in: directory, size: size) { appearance in
            view
                .environment(\.colorScheme, appearance.colorScheme)
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(ParityTheme.sidebar)
        }
        for capture in captures {
            XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 6))
        }
        let host = WindowlessRender.Host(view.frame(width: size.width, height: size.height, alignment: .top), size: size)
        defer { host.close() }
        host.settle()
        return host.accessibilityElements()
    }

    func testEveryStateIsADotOrAMarkAcrossHarnesses() throws {
        let yardlet = URL(filePath: "/tmp/sidebar-dots-qa/yardlet", directoryHint: .isDirectory)
        let website = URL(filePath: "/tmp/sidebar-dots-qa/website", directoryHint: .isDirectory)
        let docs = URL(filePath: "/tmp/sidebar-dots-qa/docs", directoryHint: .isDirectory)
        let projects = ProjectStore()
        _ = projects.ensureProject(forRoot: yardlet)
        let websiteProject = projects.ensureProject(forRoot: website, name: "Website")
        let docsProject = projects.ensureProject(forRoot: docs, name: "Docs")
        let approval = task("Approve the index migration", .claudeCode, in: yardlet, status: .waitingForApproval)
        let question = task("Pick the icon set for the toolbar", .codex, in: yardlet, status: .running)
        let askedAgain = task("Choose the first settings fix", .claudeCode, in: yardlet, unread: true)
        let failed = task("Fix the flaky sampler test", .openCode, in: yardlet, status: .failed, completion: .failed)
        let offline = task("Push the release notes", .claudeCode, in: yardlet, status: .failed, completion: .failed)
        let limited = task("Run the full test suite", .claudeCode, in: yardlet, status: .completed, completion: .completed)
        let running = task("Build the release bundle", .cursorAgent, in: yardlet, status: .running)
        let unread = task("Summarize the crash reports", .pi, in: yardlet, status: .completed, completion: .completed,
                          unread: true)
        let withPR = task("Polish the onboarding copy", .codex, in: yardlet, status: .completed, completion: .completed)
        let idle = task("Tidy the README", .kimiCode, in: yardlet)
        let headless = task("Translate the release notes", .antigravityCLI, in: yardlet, status: .running)
        let splitLeft = task("Compare the parsers", .claudeCode, in: yardlet, status: .failed, completion: .failed)
        let splitRight = task("Benchmark the parsers", .codex, in: yardlet, status: .running)
        let websiteWaiting = task("Regenerate the screenshots", .claudeCode, in: website, status: .waitingForApproval)
        let websiteRunning = task("Fix the footer links", .codex, in: website, status: .running)
        let docsLimited = task("Translate the guide", .claudeCode, in: docs, status: .completed, completion: .completed)
        let sessions = [approval, question, askedAgain, failed, offline, limited, running, unread, withPR, idle, headless, splitLeft,
                        splitRight, websiteWaiting, websiteRunning, docsLimited]
        let limit = HarnessRateLimit(status: .rejected, window: .session,
                                     resetsAt: Calendar.current.date(byAdding: .hour, value: 3, to: now))
        let details: [UUID: TaskAttentionDetail] = [
            question.id: TaskAttentionDetail(pendingRequest: .input),
            askedAgain.id: TaskAttentionDetail(idleRequest: .input),
            approval.id: TaskAttentionDetail(pendingRequest: .approval),
            failed.id: TaskAttentionDetail(errorMessage: "Stream closed before the response finished"),
            offline.id: TaskAttentionDetail(errorMessage: "API Error: Connection dropped (ECONNRESET)", isReconnecting: true),
            limited.id: TaskAttentionDetail(usageLimit: limit),
            docsLimited.id: TaskAttentionDetail(usageLimit: limit),
        ]
        let rightPane = SplitPane(sessionID: splitRight.id)
        let split = SplitGroup(isPinned: false, anchorSessionID: splitLeft.id,
            root: .branch(axis: .horizontal, children: [.pane(SplitPane(sessionID: splitLeft.id)), .pane(rightPane)],
                          fractions: [1, 1]),
            focusedPaneID: rightPane.id)
        monitor.describe = { owner in sessions.first { $0.id == owner.taskID }.map { ($0.harness, $0.title) } }
        monitor.apply([(running, 142.0), (websiteRunning, 64.0)].map { session, cpu in
            TaskResourceUsage(owner: .task(session.id), locations: [.yardlet], processCount: 4,
                              memoryBytes: 300 << 20, cpuPercent: cpu, isBusy: true)
        })
        pullRequests.setPullRequest(.init(number: 131, url: URL(string: "https://github.com/example/yardlet/pull/131")!,
                                          repository: nil, state: .open, checks: .failing), for: withPR.id)
        let collapsed: Set<String> = [
            SidebarProjection.disclosureKey(for: WorkspaceGroup(workspaceURL: website, sessions: [], project: websiteProject)),
            SidebarProjection.disclosureKey(for: WorkspaceGroup(workspaceURL: docs, sessions: [], project: docsProject)),
        ]
        let elements = try render("states", height: 720, sidebar(
            projects: projects, sessions: sessions, details: details, splits: [split], collapsed: collapsed, selected: idle))
        let spoken = elements.map { "\($0.label) = \($0.value)" }
        func says(_ title: String, _ state: String) -> Bool { spoken.contains { $0.contains(title) && $0.contains(state) } }
        XCTAssertTrue(says("Approve the index migration", L10n.string("Needs approval")), spoken.description)
        XCTAssertTrue(says("Pick the icon set", L10n.string("Needs answer")), spoken.description)
        XCTAssertTrue(says("Push the release notes", L10n.string("Reconnecting")), spoken.description)
        XCTAssertTrue(says("Choose the first settings fix", L10n.string("Needs answer")), spoken.description)
        XCTAssertTrue(says("Fix the flaky sampler test", L10n.string("Task encountered a system error")), spoken.description)
        XCTAssertTrue(says("Run the full test suite", L10n.string("Session limit reached")), spoken.description)
        XCTAssertTrue(says("Build the release bundle", L10n.string("Running")), spoken.description)
        XCTAssertTrue(says("Build the release bundle", L10n.format("CPU %lld%%", 142)), spoken.description)
        XCTAssertTrue(says("Summarize the crash reports", L10n.string("Unread response")), spoken.description)
        XCTAssertTrue(says("Polish the onboarding copy", "131"), spoken.description)
        XCTAssertTrue(says("Translate the release notes", L10n.string("Running")), spoken.description)
        XCTAssertTrue(says("Website", L10n.string("Needs approval")), spoken.description)
        XCTAssertTrue(says("Docs", L10n.string("Session limit reached")), spoken.description)
        XCTAssertFalse(spoken.contains { $0.contains("Approve the index migration") && $0.contains(L10n.string("Running")) })
    }

    func testNestedSessionsDrawUnderTheTaskTheyWereStartedFrom() throws {
        let yardlet = URL(filePath: "/tmp/sidebar-dots-qa/yardlet", directoryHint: .isDirectory)
        let projects = ProjectStore()
        _ = projects.ensureProject(forRoot: yardlet)
        let pinnedParent = task("Release checklist", .claudeCode, in: yardlet, pinned: true)
        let pinnedChild = task("Draft the notes", .claudeCode, in: yardlet, status: .running, pinned: true,
                               parent: pinnedParent)
        let parent = task("Coordinate the migration", .claudeCode, in: yardlet, status: .running)
        let childA = task("Approve the schema", .claudeCode, in: yardlet, status: .waitingForApproval, parent: parent)
        let childB = task("Rebuild the index", .claudeCode, in: yardlet, status: .running, parent: parent)
        let grandchild = task("Check the index sizes", .claudeCode, in: yardlet, status: .completed,
                              completion: .completed, unread: true, parent: childB)
        let greatGrandchild = task("Compare the index sizes", .codex, in: yardlet, parent: grandchild)
        let archivedStep = task("Archived step", .claudeCode, in: yardlet, parent: childA)
        let afterArchivedStep = task("Verify the backfill", .codex, in: yardlet, status: .running, parent: archivedStep)
        let collapsedParent = task("Review the parser", .codex, in: yardlet, status: .completed, completion: .completed)
        let keptChild = task("Answer the API question", .codex, in: yardlet, status: .running, parent: collapsedParent)
        let hiddenFailed = task("Fuzz the lexer", .codex, in: yardlet, status: .failed, completion: .failed,
                                unread: true, parent: collapsedParent)
        let hiddenWorking = task("Profile the parser", .codex, in: yardlet, status: .running, parent: collapsedParent)
        let hiddenDone = task("Port the tests", .codex, in: yardlet, status: .completed, completion: .completed,
                              parent: collapsedParent)
        let quietParent = task("Plan the sprint", .openCode, in: yardlet)
        let quietChildren = (1...3).map { task("Sprint item \($0)", .openCode, in: yardlet, parent: quietParent) }
        let archivedParent = task("Archived parent", .claudeCode, in: yardlet)
        let orphan = task("Child of an archived task", .claudeCode, in: yardlet, status: .completed,
                          completion: .completed, parent: archivedParent)
        let chatRoot = ChatWorkspaces.yardletRoot(home: projects.chatWorkspaceHome).appending(path: "2026-10-15/new-chat")
        let chat = task("Ask about the release", .claudeCode, in: chatRoot)
        let chatChild = task("Look up the changelog", .claudeCode, in: chatRoot, status: .running, parent: chat)
        let sessions = [pinnedParent, pinnedChild, parent, childA, childB, grandchild, greatGrandchild,
                        afterArchivedStep, collapsedParent, keptChild, hiddenFailed, hiddenWorking, hiddenDone,
                        quietParent] + quietChildren + [orphan]
        let details: [UUID: TaskAttentionDetail] = [
            childA.id: TaskAttentionDetail(pendingRequest: .approval),
            keptChild.id: TaskAttentionDetail(pendingRequest: .input),
        ]
        let collapsed: Set<String> = [SidebarProjection.familyKey(for: collapsedParent.id),
                                      SidebarProjection.familyKey(for: quietParent.id)]
        let waiting: Set<UUID> = [childA.id, keptChild.id]

        let archivedParents = [archivedStep.id: childA.id]

        let groups = projects.visibleGroups(sessions: sessions)
        let layout = SidebarProjection.layout(visibleGroups: groups, allGroups: groups, chats: [chat, chatChild],
            splits: [], isFiltering: false, disclosure: SidebarDisclosure(collapsedKeys: collapsed),
            selection: .session(parent.id), waiting: waiting, archivedParents: archivedParents)
        XCTAssertEqual(layout.pinned.first?.children.map(\.title), ["Draft the notes"])
        let rows = layout.sections.flatMap(\.rows)
        let migration = try XCTUnwrap(rows.first { $0.title == "Coordinate the migration" })
        XCTAssertEqual(migration.children.map(\.title), ["Approve the schema", "Verify the backfill", "Rebuild the index",
                                                          "Check the index sizes", "Compare the index sizes"])
        XCTAssertEqual(migration.children.map { $0.familyPlace?.depth }, [1, 2, 1, 2, 2])
        XCTAssertEqual(rows.first { $0.title == "Review the parser" }?.children.map(\.title), ["Answer the API question"])
        XCTAssertEqual(rows.first { $0.title == "Review the parser" }?.hiddenChildren.count, 3)
        XCTAssertEqual(rows.first { $0.title == "Plan the sprint" }?.hiddenChildren.count, 3)
        XCTAssertTrue(rows.contains { $0.title == "Child of an archived task" && !$0.isNestedChild })
        XCTAssertEqual(layout.chats?.rows.first?.children.map(\.title), ["Look up the changelog"])

        let elements = try render("families", height: 780, sidebar(
            projects: projects, sessions: sessions, chats: [chat, chatChild], details: details, collapsed: collapsed,
            selected: parent, waiting: waiting, archivedParents: archivedParents))
        let spoken = elements.map { "\($0.label) = \($0.value)" }
        XCTAssertTrue(spoken.contains { $0.contains("Rebuild the index") && $0.contains(L10n.string("Nested session")) },
                      spoken.description)
        XCTAssertFalse(spoken.contains { $0.contains("Coordinate the migration") && $0.contains(L10n.string("Nested session")) })
        let more = SidebarFamilySummary.accessibilityLabel(
            .init(sessions: 3, failed: 1, new: 1, working: 1), more: true)
        XCTAssertTrue(spoken.contains { $0.contains(more) }, spoken.description)
        XCTAssertTrue(spoken.contains { $0.contains(L10n.format("Show %@", L10n.format("%lld nested sessions", 3))) },
                      spoken.description)
    }

    func testAFamilyCaretFollowsTheTitleAndAHoveredRowOffersANestedTask() throws {
        let yardlet = URL(filePath: "/tmp/sidebar-dots-qa/yardlet", directoryHint: .isDirectory)
        let projects = ProjectStore()
        _ = projects.ensureProject(forRoot: yardlet)
        let open = task("Replace the harness picker icons", .claudeCode, in: yardlet, unread: true)
        let child = task("Preview Markdown and CSV files", .claudeCode, in: yardlet, unread: true, parent: open)
        let folded = task("Coordinate", .claudeCode, in: yardlet, unread: true)
        let hidden = (1...2).map { task("Hidden step \($0)", .codex, in: yardlet, parent: folded) }
        let plain = task("Align the sidebar dots", .codex, in: yardlet, unread: true)
        let sessions = [open, child, folded] + hidden + [plain]
        let foldedKey = SidebarProjection.familyKey(for: folded.id), openKey = SidebarProjection.familyKey(for: open.id)
        let size = NSSize(width: SidebarWidth.minimum, height: 330)
        let directory = try WindowlessRender.directory("sidebar-dots-qa")
        defer { HoverRevealedActionsCapture.hoveredSidebarTaskIDs = [] }

        func host(_ appearance: WindowlessRender.Appearance, hovering: [SessionRecord] = [],
                  onNewNestedTask: ((SessionRecord) -> Void)?, onActivate: @escaping (WindowItem) -> Void = { _ in })
            throws -> (WindowlessRender.Host<some View>, SidebarDisclosureStore) {
            HoverRevealedActionsCapture.hoveredSidebarTaskIDs = Set(hovering.map(\.id))
            let store = SidebarDisclosureStore(defaults: try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("FamilyCaret"))))
            let view = sidebar(projects: projects, sessions: sessions, details: [:], collapsed: [foldedKey],
                               selected: nil, onNewNestedTask: onNewNestedTask, disclosure: store, onActivate: onActivate)
                .environment(\.colorScheme, appearance.colorScheme)
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(ParityTheme.sidebar)
            let host = WindowlessRender.Host(view, size: size, appearance: appearance)
            host.window.setFrameOrigin(NSPoint(x: 20_000, y: 20_000))
            host.window.orderFrontRegardless()
            host.settle(passes: 10)
            return (host, store)
        }
        func labels(in host: WindowlessRender.Host<some View>) -> [String] {
            WindowlessRender.withAccessibilityTree {
                var names: [String] = []
                func visit(_ node: AnyObject) {
                    for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                        names.append(WindowlessRender.name(of: child))
                        visit(child)
                    }
                }
                visit(host.hosting)
                return names.filter { !$0.isEmpty }
            }
        }

        for appearance in WindowlessRender.Appearance.allCases {
            var activated: [WindowItem] = []
            let (host, store) = try host(appearance, onNewNestedTask: { _ in }, onActivate: { activated.append($0) })
            defer { host.close() }
            let rows = try rowFrames([open.title, child.title, folded.title, plain.title], in: host)
            let capture = try host.capture()
            try WindowlessRender.writePNG(capture.bitmap,
                                          to: directory.appending(path: "family-caret-rest-\(appearance.suffix).png"))
            let ends = rows.map { inkEnd(in: capture, row: $0) }
            XCTAssertEqual(Set(ends.map { $0.map { Int($0.rounded()) } }).count, 1, "Dots end at \(ends)")
            XCTAssertFalse(ends.contains(nil), "Dots end at \(ends)")
            guard appearance == .light else { continue }

            let titleWidth = (folded.title as NSString).size(withAttributes: [
                .font: NSFont.systemFont(ofSize: ParityType.control.size, weight: .semibold)]).width
            let titleStart = rows[2].minX + SidebarRowLeading<EmptyView>.titleLeading()
            press(at: NSPoint(x: titleStart + titleWidth + 9, y: size.height - rows[2].midY), in: host)
            XCTAssertFalse(store.isCollapsed(foldedKey), "The caret did not show the nested tasks")
            XCTAssertEqual(activated, [], "The caret selected the row")
            press(at: NSPoint(x: titleStart + titleWidth / 2, y: size.height - rows[2].midY), in: host)
            XCTAssertEqual(activated, [.session(folded.id)])
            XCTAssertTrue(try performAction(L10n.string("Hide nested sessions"), onRowTitled: open.title, in: host))
            XCTAssertTrue(store.isCollapsed(openKey))
        }

        for appearance in WindowlessRender.Appearance.allCases {
            var nested: [UUID] = []
            let (host, _) = try host(appearance, hovering: [open, child, folded],
                                     onNewNestedTask: { nested.append($0.id) })
            defer { host.close() }
            try WindowlessRender.writePNG(try host.capture().bitmap,
                                          to: directory.appending(path: "family-caret-hover-\(appearance.suffix).png"))
            let shown = labels(in: host)
            XCTAssertEqual(shown.filter { $0 == L10n.string("Task options") }.count, 3, shown.description)
            XCTAssertEqual(shown.filter { $0 == L10n.string("New nested task") }.count, 3, shown.description)
            XCTAssertFalse(shown.contains(L10n.string("Pin")) || shown.contains(L10n.string("Archive")), shown.description)
            guard appearance == .light else { continue }
            XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("New nested task")))
            XCTAssertEqual(nested.count, 1)
        }

        let (host, _) = try host(.light, hovering: [plain], onNewNestedTask: nil)
        defer { host.close() }
        let shown = labels(in: host)
        XCTAssertTrue(shown.contains(L10n.string("Task options")), shown.description)
        XCTAssertFalse(shown.contains(L10n.string("New nested task")), shown.description)
    }

    private func inkEnd(in capture: WindowlessRender.Capture, row: CGRect) -> CGFloat? {
        let scale = capture.backingScaleFactor, bitmap = capture.bitmap
        let y = Int(row.midY * scale)
        guard let background = bitmap.colorAt(x: bitmap.pixelsWide - 2, y: y)?.usingColorSpace(.sRGB) else { return nil }
        for x in stride(from: Int(row.maxX * scale) - 1, through: Int(row.minX * scale), by: -1) {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            let difference = max(abs(color.redComponent - background.redComponent),
                                 abs(color.greenComponent - background.greenComponent),
                                 abs(color.blueComponent - background.blueComponent))
            if difference > 0.15 { return CGFloat(x) / scale }
        }
        return nil
    }

    private func performAction(_ name: String, onRowTitled title: String,
                               in host: WindowlessRender.Host<some View>) throws -> Bool {
        try WindowlessRender.withAccessibilityTree {
            func visit(_ node: AnyObject) -> NSAccessibilityCustomAction? {
                for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                    if ((child.accessibilityLabel?() ?? nil) ?? "").hasPrefix(title),
                       let action = ((child.accessibilityCustomActions?() ?? nil) ?? []).first(where: { $0.name == name }) {
                        return action
                    }
                    if let found = visit(child) { return found }
                }
                return nil
            }
            let action = try XCTUnwrap(visit(host.hosting), "No \(name) on \(title)")
            if let handler = action.handler { return handler() }
            guard let target = action.target as? NSObject, let selector = action.selector else { return false }
            _ = target.perform(selector, with: action)
            return true
        }
    }

    func testADraggedTaskShowsWhereItGoesAndADropOrTheMenuMovesItThere() async throws {
        let yardlet = URL(filePath: "/tmp/sidebar-dots-qa/yardlet", directoryHint: .isDirectory)
        let projects = ProjectStore()
        _ = projects.ensureProject(forRoot: yardlet, name: "Yardlet")
        let plan = task("Plan the release", .claudeCode, in: yardlet, status: .running)
        let tag = task("Tag the build", .codex, in: yardlet, parent: plan)
        let check = task("Check the tag", .claudeCode, in: yardlet, parent: tag)
        let notes = task("Write the notes", .claudeCode, in: yardlet, status: .completed, completion: .completed)
        let docs = task("Update the docs", .codex, in: yardlet)
        let store = SessionStore(sessions: [plan, tag, check, notes, docs])
        var moves: [String] = []
        var shown: [WindowItem] = []
        let names = Dictionary(store.sessions.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        func view(_ scheme: ColorScheme) -> some View {
            sidebar(projects: projects, sessions: store.sessions, details: [:], selected: plan, onNest: { task, parent in
                moves.append("\(names[task] ?? "") → \(parent.flatMap { names[$0] } ?? "top level")")
                Task { try? await store.nest(id: task, under: parent) }
            }, onActivate: { shown.append($0) })
            .environment(\.colorScheme, scheme)
            .frame(width: ParityTheme.sidebarWidth, height: 360, alignment: .top)
            .background(ParityTheme.sidebar)
        }
        let size = NSSize(width: ParityTheme.sidebarWidth, height: 360)
        let directory = try WindowlessRender.directory("sidebar-dots-qa")
        let titles = [plan, tag, check, notes, docs].map(\.title)

        for appearance in WindowlessRender.Appearance.allCases {
            let host = WindowlessRender.Host(view(appearance.colorScheme), size: size, appearance: appearance)
            defer { host.close() }
            host.settle()
            let rows = Dictionary(uniqueKeysWithValues: zip(titles, try rowFrames(titles, in: host)))
            func point(_ title: String, _ fromTop: CGFloat) -> NSPoint {
                let row = rows[title]!
                return NSPoint(x: row.midX, y: size.height - row.minY - fromTop)
            }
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
            XCTAssertEqual(try over(notes, point(tag.title, 15), capture: "nest-drag-under"), .move)
            XCTAssertEqual(try over(check, point(tag.title, 28), capture: "nest-drag-beside"), .move)
            XCTAssertEqual(try over(plan, point(check.title, 15)), [], "Not under a task under it")
            XCTAssertEqual(try over(check, point(tag.title, 15)), [], "Already under it")
            XCTAssertTrue(moves.isEmpty, "Passing over a row moves nothing")
        }

        let sessions = try RecordedDragSessions()
        defer { sessions.restore() }
        do {
            let pressed = WindowlessRender.Host(view(.light), size: size, appearance: .light)
            defer { pressed.close() }
            pressed.window.alphaValue = 0
            pressed.window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
            pressed.window.orderFrontRegardless()
            pressed.settle()
            let row = try rowFrames([notes.title], in: pressed)[0]
            let start = NSPoint(x: row.minX + 60, y: size.height - row.midY)
            press(at: start, in: pressed)
            XCTAssertEqual(shown, [.session(notes.id)], "a click shows the task")
            XCTAssertTrue(sessions.items.isEmpty, "a click starts no drag")
            press(at: start, movingBy: CGSize(width: 32, height: 0), in: pressed)
            XCTAssertEqual(shown, [.session(notes.id)], "a drag shows nothing")
            XCTAssertEqual(sessions.items.count, 1, "the row's drag starts")
            sessions.endAll()
            pressed.settle(passes: 2)
            let item = try XCTUnwrap(sessions.items.first?.first?.item as? NSPasteboardWriting)
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("yardlet-test-drag-\(UUID().uuidString)"))
            defer { pasteboard.releaseGlobally() }
            pasteboard.clearContents()
            XCTAssertTrue(pasteboard.writeObjects([item]))
            let written = try XCTUnwrap(pasteboard.data(
                forType: NSPasteboard.PasteboardType(UTType.yardletTaskReference.identifier)))
            XCTAssertEqual(try JSONDecoder().decode(TaskDragItem.self, from: written).sessionID, notes.id,
                           "the drag carries the task")
        }
        XCTAssertEqual(SidebarNesting.draggedTaskID, notes.id, "a row passed over reads the task dragged")

        guard UTType.yardletTaskReference.conforms(to: .data) else {
            return XCTFail("No registered bundle declares \(UTType.yardletTaskReference.identifier), "
                           + "so a drop cannot read the task")
        }
        let host = WindowlessRender.Host(view(.light), size: size, appearance: .light)
        defer { host.close() }
        host.settle()
        let rows = Dictionary(uniqueKeysWithValues: zip(titles, try rowFrames(titles, in: host)))
        let onTag = NSPoint(x: rows[tag.title]!.midX, y: size.height - rows[tag.title]!.minY - 15)
        let drag = try TaskRowDrag(notes.id, at: onTag, in: host.window)
        defer { drag.close() }
        let destination = try XCTUnwrap(drag.destination(in: host.hosting))
        _ = destination.draggingEntered(drag)
        _ = destination.draggingUpdated(drag)
        XCTAssertTrue(destination.performDragOperation(drag))
        try await waitUntil { store.sessions.first { $0.id == notes.id }?.parentTaskID == tag.id }
        XCTAssertEqual(moves, ["Write the notes → Tag the build"])

        host.hosting.rootView = view(.light)
        host.settle()
        let checkRow = try rowFrames([check.title], in: host)[0]
        let click = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: NSPoint(x: checkRow.midX, y: size.height - checkRow.midY),
            modifierFlags: [], timestamp: 0, windowNumber: host.window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        var target = host.hosting.hitTest(click.locationInWindow)
        var menu: NSMenu?
        while let view = target, menu == nil { menu = view.menu(for: click); target = view.superview }
        let items = try XCTUnwrap(menu).items
        let under = try XCTUnwrap(items.first { $0.title == L10n.string("Move under task") }?.submenu)
        XCTAssertNotNil(items.first { $0.title == L10n.string("Detach to top level") })
        XCTAssertEqual(under.items.map(\.title), ["Plan the release", "Update the docs"],
                       "Not itself, the task it is under, a task under it, or one at the deepest level")
        let lines = MenuLine.lines(items), underLines = MenuLine.lines(under.items)
        let menuSize = NSSize(width: ParityTheme.sidebarWidth + 470, height: 400)
        try WindowlessRender.hostedInBothAppearances("nest-menu", in: directory, size: menuSize) { appearance in
            HStack(alignment: .top, spacing: 0) {
                view(appearance.colorScheme)
                MenuPanel(lines: lines, width: 230,
                          highlighted: lines.firstIndex { $0.title == L10n.string("Move under task") })
                    .padding(.top, checkRow.midY - 4)
                    .padding(.leading, -40)
                MenuPanel(lines: underLines, width: 180)
                    .padding(.top, checkRow.midY - 4 + CGFloat(lines.prefix { $0.title != L10n.string("Move under task") }
                        .reduce(0) { $0 + $1.height }))
                Spacer(minLength: 0)
            }
            .frame(width: menuSize.width, height: menuSize.height, alignment: .topLeading)
            .background(appearance == .dark ? Color(white: 0.1) : Color(white: 0.85))
            .environment(\.colorScheme, appearance.colorScheme)
        }

        let up = try XCTUnwrap(items.firstIndex { $0.title == L10n.string("Move up one level") })
        try XCTUnwrap(menu).performActionForItem(at: up)
        try await waitUntil { store.sessions.first { $0.id == check.id }?.parentTaskID == plan.id }
        try WindowlessRender.hostedInBothAppearances("nest-moved", in: directory, size: size) { appearance in
            view(appearance.colorScheme)
        }
        let placed = SidebarProjection.layout(
            visibleGroups: projects.visibleGroups(sessions: store.sessions),
            allGroups: projects.visibleGroups(sessions: store.sessions), splits: [], isFiltering: false)
            .sections[0].rows.flatMap(\.rowsWithChildren).map { "\($0.title)@\($0.familyPlace?.depth ?? 0)" }
        XCTAssertEqual(placed, ["Plan the release@0", "Tag the build@1", "Write the notes@2", "Check the tag@1",
                                "Update the docs@0"])
    }

    func testADragOverALongListDrawsOnlyTheRowItIsOver() throws {
        let yardlet = URL(filePath: "/tmp/sidebar-dots-qa/long", directoryHint: .isDirectory)
        let projects = ProjectStore()
        _ = projects.ensureProject(forRoot: yardlet, name: "Yardlet")
        let tasks = (1...80).map { task("Task \($0)", $0.isMultiple(of: 2) ? .codex : .claudeCode, in: yardlet) }
        let size = NSSize(width: ParityTheme.sidebarWidth, height: 2_600)
        let host = WindowlessRender.Host(sidebar(projects: projects, sessions: tasks, details: [:], selected: tasks[0])
            .frame(width: size.width, height: size.height, alignment: .top), size: size)
        defer { host.close() }
        host.settle()
        let titles = ["Task 10", "Task 11", "Task 12"]
        let rows = try rowFrames(titles, in: host)
        ViewBodyCensus.isEnabled = true
        defer {
            ViewBodyCensus.isEnabled = false
            ViewBodyCensus.reset()
        }
        ViewBodyCensus.reset()
        _ = SidebarNesting.dragging(tasks[40].id)
        var shown = 0
        for row in rows {
            for fromTop in stride(from: CGFloat(2), through: 28, by: 6) {
                let drag = try TaskRowDrag(tasks[40].id, at: NSPoint(x: row.midX, y: size.height - row.minY - fromTop),
                                           in: host.window)
                let destination = try XCTUnwrap(drag.destination(in: host.hosting))
                _ = destination.draggingEntered(drag)
                let under = TaskNesting.drop(at: fromTop, height: SidebarMetrics.rowHeight) == .under
                XCTAssertEqual(destination.draggingUpdated(drag), under ? .move : [])
                if under { shown += 1 }
                host.settle(passes: 1, interval: 0.01)
                destination.draggingExited(drag)
                host.settle(passes: 1, interval: 0.01)
                drag.close()
            }
        }
        XCTAssertEqual(shown, 9)
        XCTAssertLessThanOrEqual(ViewBodyCensus.counts[.sidebarRow] ?? 0, shown * 2)
    }

    func testAHoverCardShowsTheTaskBesideItsRow() async throws {
        let yardlet = URL(filePath: "/tmp/sidebar-dots-qa/yardlet", directoryHint: .isDirectory)
        let projects = ProjectStore()
        _ = projects.ensureProject(forRoot: yardlet, name: "Yardlet")
        let withPR = task("Polish the onboarding copy", .codex, in: yardlet, status: .completed, completion: .completed)
        let failed = task("Fix the flaky sampler test", .claudeCode, in: yardlet, status: .failed, completion: .failed)
        let plain = task("Tidy the README", .claudeCode, in: yardlet)
        let sessions = [withPR, failed, plain] + (1...30).map { task("Older task \($0)", .codex, in: yardlet) }
        let error = TaskAttentionDetail(errorMessage: "Stream closed before the response finished")
        let pullRequest = URL(string: "https://github.com/example/yardlet/pull/131")!
        pullRequests.setPullRequest(.init(number: 131, url: pullRequest, repository: nil, state: .open, checks: .failing),
                                    for: withPR.id)
        let limit = AccountUsageMetric(id: "claude:session:", label: L10n.format("%.0f hour limit", 5.0), usedFraction: 0.12,
                                       detail: "", resetsAt: Date().addingTimeInterval(3 * 3600), evidence: .exactQuota,
                                       windowMinutes: 300)
        let assignment = AccountAssignment(
            choice: AccountChoice(harness: .claudeCode, connection: nil, snapshot: HarnessAccountSnapshot(
                id: "claude-code", harness: .claudeCode, providerID: nil, state: .signedIn,
                accountLabel: "developer@example.test", detail: "", credentialOwner: "", checkedAt: Date(), usage: [limit],
                canLogin: false, canLogout: false)),
            origin: .automatic, headroom: AccountRouting.headroom(of: [limit], model: nil, now: Date()))
        let cards = [
            SidebarHoverCardContent(session: withPR, projectName: "Yardlet", status: nil, isScheduledRun: false,
                                    cpuPercent: nil, pullRequest: pullRequests.pullRequest(for: withPR.id)
                                        .flatMap(TaskPullRequestRowMark.init)),
            SidebarHoverCardContent(session: failed, projectName: "Yardlet",
                                    status: SidebarTaskIndicatorProjection.status(of: failed, detail: error),
                                    isScheduledRun: false, cpuPercent: nil, pullRequest: nil),
            SidebarHoverCardContent(session: plain, projectName: "Yardlet", status: nil, isScheduledRun: false,
                                    cpuPercent: nil, pullRequest: nil, accountAssignment: assignment)
        ]
        var opened: [URL] = []
        var pointer = NSPoint.zero
        let state = SidebarHoverCardState(pointerLocation: { pointer })
        let size = NSSize(width: ParityTheme.sidebarWidth + 420, height: 420)
        func window(_ scheme: ColorScheme) -> some View {
            HStack(spacing: 0) {
                sidebar(projects: projects, sessions: sessions, details: [failed.id: error], selected: plain)
                    .frame(width: ParityTheme.sidebarWidth)
                    .background(ParityTheme.sidebar)
                ParityTheme.canvas
            }
            .coordinateSpace(.named(SidebarHoverCardMetrics.space))
            .overlay(alignment: .topLeading) {
                SidebarHoverCardLayer(state: state, onOpenPullRequest: { opened.append($0) })
            }
            .environment(\.sidebarHoverCard, state)
            .environment(\.colorScheme, scheme)
            .frame(width: size.width, height: size.height)
        }
        let directory = try WindowlessRender.directory("sidebar-dots-qa")
        for appearance in WindowlessRender.Appearance.allCases {
            let host = WindowlessRender.Host(window(appearance.colorScheme), size: size, appearance: appearance)
            defer { host.close() }
            host.window.setFrameOrigin(NSPoint(x: 20_000, y: 20_000))
            host.window.orderFrontRegardless()
            host.settle(passes: 10)
            let rows = try rowFrames(cards.map(\.title), in: host)
            func hover(_ index: Int, atEnd: Bool = false) {
                pointer = NSPoint(x: rows[index].midX, y: rows[index].midY + (atEnd ? 1 : 0))
                state.rowHovered(cards[index], frame: rows[index], atEnd: atEnd)
            }
            func wait(_ duration: Duration) async {
                try? await Task.sleep(for: duration)
                host.settle(passes: 2, interval: 0.01)
            }
            let shown = { state.card?.content.title }
            await wait(.milliseconds(300))
            for card in cards { state.rowLeft(card.taskID) }

            hover(0)
            XCTAssertNil(shown(), "Opened before the pointer rested")
            await wait(SidebarHoverCardTiming.openDelay + .milliseconds(150))
            XCTAssertEqual(shown(), "Polish the onboarding copy")
            try WindowlessRender.writePNG(host.capture().bitmap,
                                          to: directory.appending(path: "hover-card-pr-\(appearance.suffix).png"))
            state.rowLeft(withPR.id)
            hover(1)
            XCTAssertEqual(shown(), "Fix the flaky sampler test")
            await wait(.milliseconds(50))
            try WindowlessRender.writePNG(host.capture().bitmap,
                                          to: directory.appending(path: "hover-card-error-\(appearance.suffix).png"))
            state.rowLeft(failed.id)
            state.cardHovered(true)
            await wait(SidebarHoverCardTiming.closeGrace + .milliseconds(100))
            XCTAssertEqual(shown(), "Fix the flaky sampler test")
            state.cardHovered(false)
            await wait(SidebarHoverCardTiming.closeGrace + .milliseconds(100))
            XCTAssertNil(shown())
            await wait(SidebarHoverCardTiming.warmInterval)
            hover(2, atEnd: true)
            XCTAssertEqual(shown(), "Tidy the README")
            await wait(.milliseconds(50))
            try WindowlessRender.writePNG(host.capture().bitmap,
                                          to: directory.appending(path: "hover-card-plain-\(appearance.suffix).png"))
            let scroll = try XCTUnwrap(scrollView(in: host.hosting))
            await scrollList(scroll, to: 120, in: host)
            XCTAssertNil(shown(), "A scroll left the card open")
            state.rowHovered(cards[0], frame: rows[0], atEnd: true)
            XCTAssertNil(shown(), "A row under the resting pointer opened a card")
            await scrollList(scroll, to: 0, in: host)
            await wait(SidebarHoverCardTiming.warmInterval)
            hover(0, atEnd: true)
            XCTAssertEqual(shown(), "Polish the onboarding copy")
            await wait(.milliseconds(50))
            try WindowlessRender.withAccessibilityTree {
                let line = try XCTUnwrap(pullRequestLine(in: host.hosting), "No pull request line in the card")
                XCTAssertEqual(line.accessibilityPerformPress?(), true)
            }
            host.settle(passes: 2)
            XCTAssertEqual(opened.last, pullRequest)
            XCTAssertNil(shown())
            state.rowLeft(withPR.id)
        }
        XCTAssertEqual(opened.count, 2)
    }

    private func rowFrames(_ titles: [String], in host: WindowlessRender.Host<some View>) throws -> [CGRect] {
        host.hosting.layoutSubtreeIfNeeded()
        let root = host.hosting, window = host.window, height = host.hosting.bounds.height
        return try WindowlessRender.withAccessibilityTree {
            var found: [String: CGRect] = [:]
            func visit(_ node: AnyObject) {
                for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                    let label = (child.accessibilityLabel?() ?? nil) ?? ""
                    if let title = titles.first(where: { label.hasPrefix($0) }), found[title] == nil,
                       let screen = child.accessibilityFrame?(), screen.height > 0 {
                        let frame = window.convertFromScreen(screen)
                        found[title] = CGRect(x: frame.minX, y: height - frame.maxY,
                                              width: frame.width, height: frame.height)
                    }
                    visit(child)
                }
            }
            visit(root)
            return try titles.map { try XCTUnwrap(found[$0], "No row \($0)") }
        }
    }

    private func press(at start: NSPoint, movingBy distance: CGSize = .zero,
                       in host: WindowlessRender.Host<some View>) {
        func event(_ type: NSEvent.EventType, _ fraction: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(
                with: type,
                location: NSPoint(x: start.x + distance.width * fraction, y: start.y + distance.height * fraction),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: host.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseUp ? 0 : 1)!
        }
        if distance != .zero {
            for step in 1...8 { NSApp.postEvent(event(.leftMouseDragged, CGFloat(step) / 8), atStart: false) }
        }
        NSApp.postEvent(event(.leftMouseUp, 1), atStart: false)
        host.window.sendEvent(event(.leftMouseDown, 0))
        while let next = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: Date(), inMode: .default,
                                         dequeue: true) {
            host.window.sendEvent(next)
            host.settle(passes: 1, interval: 0.02)
        }
        host.settle()
    }

    func testCloudTasksListAfterTheTasksInTheWindow() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-cloud-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("SidebarCloudTasks")))
        var sessions: [SessionRecord] = []
        let harnesses: [HarnessKind] = [.claudeCode, .codex]
        for (index, name) in ["yardlet", "website", "docs"].enumerated() {
            let folder = root.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for row in 0..<12 {
                sessions.append(task("\(name.capitalized) task \(row + 1)", harnesses[(index + row) % 2], in: folder,
                                     status: row == 0 ? .running : .ready))
            }
        }
        let model = AppModel(
            store: SessionStore(sessions: sessions, repository: InMemorySessionRepository(sessions: sessions)),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
            codexQueueRepository: UserDefaultsCodexQueueRepository(defaults: defaults, keyPrefix: "queue."),
            preferences: defaults,
            codexPendingRequestRepository: UserDefaultsCodexPendingServerRequestRepository(defaults: defaults),
            codexTimelineItemRepository: UserDefaultsCodexTimelineItemRepository(defaults: defaults),
            codexHistorySelectionRepository: UserDefaultsCodexHistorySelectionRepository(defaults: defaults,
                                                                                         keyPrefix: "history."),
            transcriptRepository: FileTranscriptRepository(directoryURL: root.appending(path: "transcripts")),
            sessionTitleResolver: { _ in nil },
            sessionTitleRetryCount: 0,
            restoresIndexOnLaunch: false)
        addTeardownBlock { await model.shutdown() }
        for name in ["yardlet", "website", "docs"] {
            _ = model.projects.ensureProject(forRoot: root.appending(path: name, directoryHint: .isDirectory))
        }
        let titles = ["Add dark mode to the settings page", "Fix the flaky parser test",
                      "Write release notes for 0.12", "Translate the onboarding guide into Korean",
                      "Review the cache eviction change", "Bump the Swift toolchain", "Audit the network calls"]
        let statuses: [CodexCloudTask.Status] = [.pending, .error, .ready, .ready, .applied, .ready, .ready]
        model.codexCloudTasks = zip(titles, statuses).enumerated().map { index, pair in
            CodexCloudTask(id: "task_e_\(index)", title: pair.0, status: pair.1,
                           updatedAt: now.addingTimeInterval(-Double(index) * 3600), environment: "yardlet",
                           url: CodexCloudTasks.pageURL(nil, id: "task_e_\(index)"))
        }
        let dot = PersonalAgent(id: .init(accountID: "example", userID: "person", agentID: "dot", roomID: "room"),
                                name: "Atlas", rootThreadID: "root", isPaused: false, isPrimary: true)
        let spawned = [("spawn-1", "Run the release checks on the launch site", "active", -1_800.0),
                       ("spawn-2", "Compare the staging build", "idle", -5.5 * 3600)]
        model.personalAgentCloudTasks = try spawned.map { id, preview, status, age in
            let thread = try PersonalAgentActivityHistory.thread(.object(["thread": .object([
                "id": .string(id), "threadSource": .string("aeon_child"), "preview": .string(preview),
                "updatedAt": .integer(Int64(now.addingTimeInterval(age).timeIntervalSince1970)),
                "status": .object(["type": .string(status)])])]), id: id)
            return PersonalAgentCloudTask(agent: dot, accountChoiceID: "account", thread: PersonalAgentThread(
                binding: .init(id: id, parentID: "root", attachedAt: nil), currentRoot: "root", thread: thread))
        }
        model.splits.activate(.home)
        let size = NSSize(width: 1280, height: 820)
        let directory = try WindowlessRender.directory("sidebar-dots-qa")
        for appearance in WindowlessRender.Appearance.allCases {
            let host = WindowlessRender.Host(MainWindow(model: model).frame(width: size.width, height: size.height)
                .environment(\.colorScheme, appearance.colorScheme), size: size, appearance: appearance)
            host.settle(passes: 20, interval: 0.03)
            try WindowlessRender.writePNG(host.capture().bitmap,
                                          to: directory.appending(path: "cloud-top-\(appearance.suffix).png"))
            let scroll = try XCTUnwrap(scrollViews(in: host.hosting).first {
                $0.convert($0.bounds, to: nil).minX < 1 && $0.frame.width < 400
            }, "The sidebar's list")
            let end = (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height
            await scrollList(scroll, to: max(0, end), in: host)
            host.settle(passes: 10, interval: 0.03)
            try WindowlessRender.writePNG(host.capture().bitmap,
                                          to: directory.appending(path: "cloud-end-\(appearance.suffix).png"))
            let spoken = host.accessibilityElements().map { "\($0.label) = \($0.value)" }
            XCTAssertTrue(spoken.contains { $0.hasPrefix("\(titles[0]), Codex") && $0.contains(L10n.string("Running")) },
                          spoken.description)
            XCTAssertTrue(spoken.contains { $0.hasPrefix("\(titles[1]), Codex")
                && $0.contains(L10n.string("Task encountered a system error")) }, spoken.description)
            XCTAssertTrue(spoken.contains { $0.hasPrefix("\(titles[2]), Codex") && $0.contains(L10n.string("Codex Cloud")) },
                          spoken.description)
            XCTAssertTrue(spoken.contains { $0.hasPrefix("\(spawned[0].1), Codex") && $0.contains("Atlas")
                && $0.contains(L10n.string("Running")) }, "The dot's task among the cloud rows, by its time: \(spoken)")
            XCTAssertFalse(spoken.contains { $0.hasPrefix(titles[5]) || $0.hasPrefix(spawned[1].1) }, "Five until Show more")
            if appearance == .light {
                ViewBodyCensus.isEnabled = true
                ViewBodyCensus.reset()
                defer { ViewBodyCensus.isEnabled = false; ViewBodyCensus.reset() }
                for session in sessions.prefix(10) {
                    await model.store.markUnread(id: session.id)
                    host.settle(passes: 1, interval: 0.02)
                }
                XCTAssertGreaterThan(ViewBodyCensus[.sidebarRow], 0, "The changed tasks' rows were drawn")
                XCTAssertEqual(ViewBodyCensus[.sidebarCloudRow], 0, "Tasks changing drew cloud rows again")
                ViewBodyCensus.reset()
                let changed = model.codexCloudTasks[0]
                model.codexCloudTasks[0] = CodexCloudTask(id: changed.id, title: changed.title, status: .ready,
                                                          updatedAt: changed.updatedAt, environment: changed.environment,
                                                          url: changed.url)
                host.settle(passes: 5, interval: 0.02)
                XCTAssertEqual(ViewBodyCensus[.sidebarCloudRow], 1, "Only the changed cloud row is drawn again")
                model.codexCloudTasks[0] = changed
                host.settle(passes: 5, interval: 0.02)
            }
            host.close()
        }
    }

    private func scrollList(_ scroll: NSScrollView, to y: CGFloat, in host: WindowlessRender.Host<some View>) async {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        try? await Task.sleep(for: .milliseconds(50))
        host.settle(passes: 2, interval: 0.01)
    }

    private func scrollViews(in root: NSView) -> [NSScrollView] {
        ((root as? NSScrollView).map { [$0] } ?? []) + root.subviews.flatMap { scrollViews(in: $0) }
    }

    private func scrollView(in root: NSView) -> NSScrollView? {
        (root as? NSScrollView) ?? root.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }

    private func pullRequestLine(in root: NSView) -> AnyObject? {
        var found: AnyObject?
        func visit(_ node: AnyObject) {
            for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] where found == nil {
                if ((child.accessibilityLabel?() ?? nil) ?? "") == L10n.format("Open pull request #%@", "131") {
                    found = child
                }
                visit(child)
            }
        }
        visit(root)
        return found
    }
}

@MainActor
private final class RecordedDragSessions {
    private(set) var items: [[NSDraggingItem]] = []
    private var open: [(NSDraggingSession, NSDraggingSource)] = []
    private var restores: [() -> Void] = []

    init() throws {
        let methods = ["beginDraggingSessionWithItems:gesture:source:", "beginDraggingSessionWithItems:event:source:"]
            .compactMap { class_getInstanceMethod(NSView.self, NSSelectorFromString($0)) }
        _ = try XCTUnwrap(methods.first, "AppKit has no drag session to record")
        for method in methods {
            let original = method_getImplementation(method)
            let record: @convention(block) (NSView, [NSDraggingItem], AnyObject, AnyObject) -> NSDraggingSession = {
                [weak self] _, items, _, source in
                let session = (NSDraggingSession.self as NSObject.Type).init() as! NSDraggingSession
                self?.items.append(items)
                if let source = source as? NSDraggingSource { self?.open.append((session, source)) }
                return session
            }
            method_setImplementation(method, imp_implementationWithBlock(record))
            restores.append { method_setImplementation(method, original) }
        }
    }

    func endAll() {
        for (session, source) in open { source.draggingSession?(session, endedAt: .zero, operation: []) }
        open = []
    }

    func restore() {
        endAll()
        restores.forEach { $0() }
        restores = []
    }
}

@MainActor
final class TaskRowDrag: NSObject, @MainActor NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingLocation: NSPoint
    let draggingPasteboard: NSPasteboard
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1

    init(_ taskID: UUID, at location: NSPoint, in window: NSWindow) throws {
        draggingDestinationWindow = window
        draggingLocation = location
        draggingPasteboard = NSPasteboard(name: NSPasteboard.Name("yardlet-test-drag-\(UUID().uuidString)"))
        draggingPasteboard.clearContents()
        draggingPasteboard.setData(try JSONEncoder().encode(TaskDragItem(sessionID: taskID)),
                                   forType: NSPasteboard.PasteboardType(UTType.yardletTaskReference.identifier))
    }

    func close() { draggingPasteboard.releaseGlobally() }

    func destination(in root: NSView) -> NSView? {
        for view in root.subviews.reversed() {
            if let found = destination(in: view) { return found }
        }
        return !root.registeredDraggedTypes.isEmpty && root.bounds.contains(root.convert(draggingLocation, from: nil))
            ? root : nil
    }

    @objc(_lastDragDestinationOperation) var lastDragDestinationOperation: NSDragOperation = []
    @objc(_setLastDragDestinationOperation:) func setLastDragDestinationOperation(_ operation: NSDragOperation) {
        lastDragDestinationOperation = operation
    }

    var draggingSourceOperationMask: NSDragOperation { .every }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
