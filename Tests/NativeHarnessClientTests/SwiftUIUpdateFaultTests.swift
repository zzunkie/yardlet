import AppKit
import SwiftUI
import Synchronization
import XCTest
@testable import NativeHarnessClient

@MainActor
final class SwiftUIUpdateFaultTests: XCTestCase {
    func testChoosingTasksInALongSidebarSettlesEveryRowOnce() throws {
        let width = SettlingWidth()
        let control = WindowlessRender.Host(Bouncing(width: width), size: NSSize(width: 200, height: 200), alpha: 0)
        let controlStart = Date()
        putBehindEverything(control)
        runFrames(until: {
            width.first += 1
            return (try? SwiftUIUpdateFaults.messages(since: controlStart).isEmpty) == false
        })
        control.close()
        XCTAssertFalse(try SwiftUIUpdateFaults.messages(since: controlStart).isEmpty,
                       "the log shows a view whose size goes back and forth")

        let model = try makeModel(projects: 9, tasksInEach: 8)
        let tasks = model.store.sessions.map(\.id)
        let host = WindowlessRender.Host(
            MainWindow(model: model).frame(width: 1280, height: 760), size: NSSize(width: 1280, height: 760),
            appearance: .light, titled: true, alpha: 0)
        defer { host.close() }
        let start = Date()
        putBehindEverything(host)
        runFrames()
        model.splits.activate(.session(tasks[0]))
        runFrames()
        for index in [70, 3, 40, 12, 65, 1] {
            model.splits.activate(.session(tasks[index]))
            runFrames()
        }
        for index in [10, 20, 30, 50, 71] {
            model.splits.openInNewTab(.session(tasks[index]))
            runFrames()
        }
        for index in [10, 71, 1] {
            model.splits.selectTab(.session(tasks[index]))
            runFrames()
        }
        XCTAssertEqual(try SwiftUIUpdateFaults.messages(since: start), [])
    }

    func testTheTabStripTakesDropsWhereItCameToRest() throws {
        let drag = WindowDragState()
        let tabs = [WindowTab(id: .session(UUID()), title: "One", kind: .task(.codex), status: nil, hasUnreadUpdate: false),
                    WindowTab(id: .session(UUID()), title: "Two", kind: .task(.claudeCode), status: nil, hasUnreadUpdate: false)]
        let width = SettlingWidth()
        let host = WindowlessRender.Host(
            SettlingRow(width: width) {
                WindowTabStrip(tabs: tabs, selection: tabs[0].id, onSelect: { _ in }, onClose: { _ in },
                               onCloseOthers: { _ in }, onNewTab: {}, selectedTitle: { Text("One") })
                    .frame(width: 500, height: 40)
            }
            .environment(\.windowDrag, drag),
            size: NSSize(width: 3_000, height: 300), alpha: 0)
        defer { host.close() }
        putBehindEverything(host)
        runFrames(until: { drag.geometry.windowTabs != nil })
        let before = try XCTUnwrap(drag.geometry.windowTabs)
        let start = Date()
        width.first = 340
        runFrames(until: { abs((drag.geometry.windowTabs?.frame.minX ?? 0) - before.frame.minX - 160) < 0.5 })
        let after = try XCTUnwrap(drag.geometry.windowTabs)
        XCTAssertEqual(after.frame.minX - before.frame.minX, 160, accuracy: 0.5)
        XCTAssertEqual(after.tabs.count, before.tabs.count)
        for (now, then) in zip(after.tabs, before.tabs) {
            XCTAssertEqual(now.minX - then.minX, 160, accuracy: 0.5)
        }
        XCTAssertEqual(after.ids, tabs.map { AnyHashable($0.id) })
        XCTAssertEqual(try SwiftUIUpdateFaults.messages(since: start), [])
    }

    func testNestingReadsTheLastListOfAnUpdateThatListsSeveralTimes() throws {
        let nesting = SidebarNesting()
        let width = SettlingWidth()
        func list(_ width: CGFloat) -> SidebarProjection.Layout {
            SidebarProjection.Layout(chats: SidebarChats(rows: [], allRows: []), sections: [
                SidebarSection(group: WorkspaceGroup(workspaceURL: URL(filePath: "/tmp/\(Int(width))"), sessions: []),
                               rows: [])
            ])
        }
        let host = WindowlessRender.Host(
            SettlingRow(width: width) { SidebarNestMenuItems(taskID: UUID(), nesting: nesting) } background: { settled in
                SidebarNestingFeed(nesting: nesting, layout: list(settled), nest: { _, _ in })
            },
            size: NSSize(width: 3_000, height: 300), alpha: 0)
        defer { host.close() }
        putBehindEverything(host)
        runFrames()
        let start = Date()
        width.first = 340
        runFrames(until: { nesting.layout == list(SettlingWidth.settled(from: 340)) })
        XCTAssertEqual(nesting.layout, list(SettlingWidth.settled(from: 340)))
        runFrames()
        XCTAssertEqual(try SwiftUIUpdateFaults.messages(since: start), [])

        let changes = Mutex(0)
        withObservationTracking { _ = nesting.layout } onChange: { changes.withLock { $0 += 1 } }
        nesting.list(list(1))
        nesting.list(list(2))
        XCTAssertEqual(nesting.layout, list(2), "a drop and a menu read the list at once")
        XCTAssertEqual(changes.withLock { $0 }, 0, "nothing a view observes changes while a view updates")
        runFrames(until: { changes.withLock { $0 } > 0 })
        XCTAssertEqual(changes.withLock { $0 }, 1)
    }

    func testARowsMenuOffersTheTasksListedWhenItOpens() async throws {
        let folder = URL(filePath: "/tmp/update-faults-nesting", directoryHint: .isDirectory)
        func task(_ title: String) -> SessionRecord {
            SessionRecord(harness: .codex, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/usr/bin/true"),
                          title: title)
        }
        let row = task("Row"), one = task("One"), two = task("Two")
        let nesting = SidebarNesting()
        func view(_ tasks: [SessionRecord]) -> some View {
            let groups = [WorkspaceGroup(workspaceURL: folder, sessions: tasks)]
            let layout = SidebarProjection.layout(visibleGroups: groups, allGroups: groups, splits: [], isFiltering: false)
            return Button("Row") {}.frame(width: 200, height: 30).contentShape(Rectangle())
                .contextMenu { SidebarNestMenuItems(taskID: row.id, nesting: nesting) }
                .background(SidebarNestingFeed(nesting: nesting, layout: layout, nest: { _, _ in }))
        }
        let host = WindowlessRender.Host(view([row, one]), size: NSSize(width: 200, height: 30), alpha: 0)
        defer { host.close() }
        putBehindEverything(host)
        func offered() throws -> [String] {
            let items = try host.contextMenu(forAccessibilityLabel: "Row").items
            return items.first { $0.title == L10n.string("Move under task") }?.submenu?.items.map(\.title).sorted() ?? []
        }
        let start = Date()
        host.settle()
        XCTAssertEqual(try offered(), ["One"], "a menu that opens before the main queue runs")
        host.hosting.rootView = view([row, one, two])
        host.settle()
        try await Task.sleep(for: .milliseconds(50))
        host.settle()
        XCTAssertEqual(try offered(), ["One", "Two"], "a menu that was open before")
        host.hosting.rootView = view([row, two])
        host.settle()
        XCTAssertEqual(try offered(), ["Two"], "the list changed and the main queue has not run")
        XCTAssertEqual(try SwiftUIUpdateFaults.messages(since: start), [])
    }

    func testOnlyThePointedSidebarRowIsMeasured() throws {
        var pointed: [CGRect] = [], moved: [CGRect] = [], leaves = 0
        let width = SettlingWidth()
        let host = WindowlessRender.Host(
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(width: 1, height: 20)
                PushedRow(width: width) {
                    Color.red.frame(width: 200, height: 30).contentShape(Rectangle())
                        .modifier(SidebarPointedRow(takesPointer: { true }, onPoint: { pointed.append($1) },
                                                    onMove: { moved.append($0) }, onLeave: { leaves += 1 }))
                }
                Spacer(minLength: 0)
            }
            .frame(width: 400, height: 200, alignment: .topLeading)
            .coordinateSpace(.named(SidebarListOrigin.contentSpace)),
            size: NSSize(width: 400, height: 200), alpha: 0)
        defer { host.close() }
        putBehindEverything(host)
        runFrames()
        width.first = 340
        runFrames()
        XCTAssertEqual(moved, [], "a row nobody points at says nothing when it moves")

        point(at: NSPoint(x: 100, y: 200 - 75), entering: true, in: host)
        runFrames(until: { !pointed.isEmpty }, limit: 3)
        try XCTSkipIf(pointed.isEmpty, "SwiftUI takes no hover while the system hides the pointer")
        XCTAssertEqual(pointed.first, CGRect(x: 0, y: 60, width: 200, height: 30),
                       "the first word of a pointed row already has its place")
        width.first = 345
        runFrames(until: { !moved.isEmpty })
        XCTAssertEqual(moved.last, CGRect(x: 0, y: 65, width: 200, height: 30), "a pointed row's card follows it")
        point(at: NSPoint(x: 390, y: 5), entering: false, in: host)
        runFrames(until: { leaves > 0 })
        XCTAssertEqual(leaves, 1)
        moved = []
        width.first = 300
        runFrames()
        XCTAssertEqual(moved, [])
    }

    func testACommandSetPublishesOnlyWhatTheMenusShow() {
        let window = UUID()
        func tasks(_ change: (inout YardletTaskCommandSet) -> Void = { _ in }) -> YardletTaskCommandSet {
            var commands = YardletTaskCommandSet(owner: window)
            commands.activate = { _ in _ = window }
            commands.stop = { _ = window }
            change(&commands)
            return commands
        }
        XCTAssertEqual(tasks(), tasks(), "new closures alone are no change")
        XCTAssertNotEqual(tasks(), tasks { $0.stop = nil }, "Stop turns off")
        XCTAssertNotEqual(tasks(), tasks { $0.goBack = {} }, "Back turns on")
        XCTAssertNotEqual(tasks(), tasks { $0.toggleTerminal = {} }, "a host that starts to offer terminals")
        XCTAssertNotEqual(tasks(), tasks { $0.shownTaskID = UUID() })
        XCTAssertNotEqual(tasks(), tasks { $0.isSidebarVisible = false })
        XCTAssertNotEqual(tasks(), tasks { $0.owner = UUID() }, "another window's commands act on that window")

        func splits(_ change: (inout YardletSplitCommandSet) -> Void = { _ in }) -> YardletSplitCommandSet {
            var commands = YardletSplitCommandSet(owner: window)
            commands.tabs.newTab = { _ = window }
            change(&commands)
            return commands
        }
        XCTAssertEqual(splits(), splits())
        XCTAssertNotEqual(splits(), splits { $0.tabs.canCloseTab = true })
        XCTAssertNotEqual(splits(), splits { $0.owner = UUID() })

        XCTAssertEqual(WindowCommand(owner: window) {}, WindowCommand(owner: window) { _ = window })
        XCTAssertNotEqual(WindowCommand(owner: window) {}, WindowCommand(owner: UUID()) {})
    }

    private func makeModel(projects: Int, tasksInEach: Int) throws -> AppModel {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-update-faults-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("SwiftUIUpdateFaults")))
        var sessions: [SessionRecord] = []
        for project in 0..<projects {
            let folder = root.appending(path: "project-\(project)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for task in 0..<tasksInEach {
                sessions.append(SessionRecord(
                    harness: task.isMultiple(of: 2) ? .claudeCode : .codex, workspaceURL: folder,
                    runtimeExecutableURL: URL(filePath: "/usr/bin/true"), title: "Task \(project)-\(task)",
                    hasUnreadUpdate: task.isMultiple(of: 3)))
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
            restoresIndexOnLaunch: false
        )
        addTeardownBlock { await model.shutdown() }
        return model
    }

    private func runFrames(until isDone: () -> Bool = { true }, limit: TimeInterval = testWaitLimitSeconds) {
        let deadline = Date().addingTimeInterval(limit)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        while !isDone(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    }

    private func putBehindEverything(_ host: WindowlessRender.Host<some View>) {
        host.window.ignoresMouseEvents = true
        host.window.setFrameOrigin(NSPoint(x: -9_000, y: -9_000))
        host.window.orderBack(nil)
    }

    private func point(at place: NSPoint, entering: Bool, in host: WindowlessRender.Host<some View>) {
        let hosting = host.hosting, number = host.window.windowNumber, now = ProcessInfo.processInfo.systemUptime
        if entering, let area = hosting.trackingAreas.first(where: { $0.options.contains(.mouseEnteredAndExited) }),
           let entered = NSEvent.enterExitEvent(
               with: .mouseEntered, location: place, modifierFlags: [], timestamp: now, windowNumber: number, context: nil,
               eventNumber: 0, trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil) {
            hosting.mouseEntered(with: entered)
        }
        if let moved = NSEvent.mouseEvent(with: .mouseMoved, location: place, modifierFlags: [], timestamp: now,
                                          windowNumber: number, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
            hosting.mouseMoved(with: moved)
        }
    }
}

private struct Bouncing: View {
    let width: SettlingWidth
    @State private var height: CGFloat = 0

    var body: some View {
        Color.blue.frame(width: width.first, height: width.first > 300 && height < 50 ? 100 : 20)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { height = $0.height }
    }
}

@MainActor
@Observable
private final class SettlingWidth {
    static let steps = 3
    static func settled(from first: CGFloat) -> CGFloat { first * CGFloat(steps + 1) }
    var first: CGFloat = 300
}

private struct PushedRow<Content: View>: View {
    let width: SettlingWidth
    @ViewBuilder let content: () -> Content

    var body: some View {
        Color.clear.frame(width: 1, height: width.first - 300)
        content()
    }
}

private struct SettlingRow<Content: View, Background: View>: View {
    let width: SettlingWidth
    @ViewBuilder let content: () -> Content
    @ViewBuilder let background: (CGFloat) -> Background
    @State private var measured: [Int: CGFloat] = [:]

    init(width: SettlingWidth, @ViewBuilder content: @escaping () -> Content,
         @ViewBuilder background: @escaping (CGFloat) -> Background = { _ in EmptyView() }) {
        self.width = width
        self.content = content
        self.background = background
    }

    var body: some View {
        let settled = (0..<SettlingWidth.steps).reduce(width.first) { $0 + (measured[$1] ?? 0) }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<SettlingWidth.steps, id: \.self) { step in
                Color.clear.frame(width: step == 0 ? width.first : measured[step - 1] ?? 0, height: 1)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measured[step] = $0 }
            }
            HStack(spacing: 0) {
                Color.clear.frame(width: settled, height: 1)
                content()
            }
        }
        .frame(width: 3_000, height: 300, alignment: .topLeading)
        .background(background(settled))
    }
}
