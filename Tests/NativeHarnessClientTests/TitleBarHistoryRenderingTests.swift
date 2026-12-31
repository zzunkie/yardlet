import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class TitleBarHistoryRenderingTests: XCTestCase {
    private let now = Date()
    private var designWasOn = false

    override func setUp() async throws {
        designWasOn = NewDesign.isOn
        NewDesign.isOn = false
    }

    override func tearDown() async throws {
        NewDesign.isOn = designWasOn
    }

    func testBackAndForwardLeadTheWindowsTopRowOnceForOneTaskTabsAndASplitView() async throws {
        let directory = try WindowlessRender.directory("title-bar-history-qa")
        let (model, sessions) = try makeModel()
        model.splits.activate(.session(sessions[0].id))
        model.splits.activate(.session(sessions[1].id))

        try await render("single", model: model, in: directory, size: NSSize(width: 1180, height: 640)) { host in
            try assertButtons(in: host, backEnabled: true, forwardEnabled: false)
        }
        try await render("single-sidebar-hidden", model: model, in: directory, size: NSSize(width: 1180, height: 640),
                         hidesSidebar: true) { _ in }
        try await render("single-narrow", model: model, in: directory, size: NSSize(width: 760, height: 640)) { _ in }

        model.splits.openInOwnTab(sessions[2].id, before: nil)
        model.splits.openInOwnTab(sessions[3].id, before: nil)
        try await render("tabs", model: model, in: directory, size: NSSize(width: 1180, height: 640)) { host in
            try assertButtons(in: host, backEnabled: false, forwardEnabled: false)
        }

        let (splitModel, splitSessions) = try makeModel()
        splitModel.splits.activate(.session(splitSessions[2].id))
        splitModel.splits.activate(.session(splitSessions[0].id))
        splitModel.splits.split(.right, placing: splitSessions[1].id)
        try await render("split", model: splitModel, in: directory, size: NSSize(width: 1280, height: 640)) { host in
            try assertButtons(in: host, backEnabled: true, forwardEnabled: false)
            XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Back")))
            await host.settle(until: { splitModel.splits.selection == .session(splitSessions[2].id) })
            splitModel.splits.goForward()
        }
        try await render("split-sidebar-hidden", model: splitModel, in: directory, size: NSSize(width: 1280, height: 640),
                         hidesSidebar: true) { _ in }
        if let split = splitModel.splits.activeSplit, let left = split.panes.first {
            splitModel.splits.focusPane(left.id)
        }
        try await render("split-left-focused", model: splitModel, in: directory, size: NSSize(width: 1280, height: 640)) { _ in }
    }

    func testBackThenForwardFromTheTitleBar() async throws {
        let (model, sessions) = try makeModel()
        model.splits.activate(.session(sessions[0].id))
        model.splits.activate(.session(sessions[1].id))
        let host = makeHost(model, size: NSSize(width: 1180, height: 640))
        defer { host.close() }
        host.settle(passes: 12)
        XCTAssertEqual(isEnabled(L10n.string("Forward"), in: host.hosting), false)

        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Back")))
        await host.settle(until: { model.splits.selection == .session(sessions[0].id) })
        await host.settle(until: { isEnabled(L10n.string("Forward"), in: host.hosting) == true })

        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Forward")))
        await host.settle(until: { model.splits.selection == .session(sessions[1].id) })
        await host.settle(until: { isEnabled(L10n.string("Forward"), in: host.hosting) == false })
        XCTAssertEqual(isEnabled(L10n.string("Back"), in: host.hosting), true)
    }

    func testTheHistoryChromeWidthFollowsTheInterfaceSize() {
        XCTAssertEqual(SplitPaneHeader<EmptyView, EmptyView>.historyWidth(scale: 1.25), 75, "the switch off keeps fixed buttons")
        NewDesign.isOn = true
        for (scale, width) in [(0.85, 79.0), (1.0, 88.0), (1.25, 103.0)] {
            XCTAssertEqual(SplitPaneHeader<EmptyView, EmptyView>.historyWidth(scale: scale), width, accuracy: 0.001, "\(scale)")
        }
    }

    func testInTheNextDesignBackFromANewTabGoesToTheTabBefore() async throws {
        NewDesign.isOn = true
        let (model, sessions) = try makeModel()
        model.splits.activate(.session(sessions[0].id))
        model.splits.openInNewTab(.session(sessions[1].id))
        let host = makeHost(model, size: NSSize(width: 1180, height: 640))
        defer { host.close() }
        host.settle(passes: 12)
        try assertButtons(in: host, backEnabled: true, forwardEnabled: false)

        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Back")))
        await host.settle(until: { model.splits.selection == .session(sessions[0].id) })
        XCTAssertEqual(model.splits.tabs, [.session(sessions[0].id), .session(sessions[1].id)])
        await host.settle(until: { isEnabled(L10n.string("Forward"), in: host.hosting) == true })
        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Forward")))
        await host.settle(until: { model.splits.selection == .session(sessions[1].id) })
    }

    func testInTheNextDesignOneBackLeavesNotesAndBackFromANewNoteClosesIt() async throws {
        NewDesign.isOn = true
        let notes = FileManager.default.temporaryDirectory.appending(path: "yardlet-history-notes-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: notes) }
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try "# Meeting notes\n".write(to: notes.appending(path: "meeting.md"), atomically: true, encoding: .utf8)
        let size = NSSize(width: 1180, height: 640)
        for remembers in [true, false] {
            let (model, sessions) = try makeModel()
            model.splits.activate(.session(sessions[0].id))
            let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("HistoryNotes-\(UUID().uuidString)")))
            NoteFolder.remember(notes, in: defaults)
            if remembers { defaults.set("meeting.md", forKey: NoteBook.shownKey) }
            let book = NoteBook(defaults: defaults)
            let host = WindowlessRender.Host(AnyView(MainWindow(model: model, noteBook: book)
                .frame(width: size.width, height: size.height).defaultAppStorage(defaults)), size: size, alpha: 0)
            defer { host.close() }
            host.settle(passes: 12)
            XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Notes")))
            if remembers {
                await host.settle(until: { book.selection == "meeting.md" })
                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Back")))
                await host.settle(until: { isEnabled(L10n.string("Back"), in: host.hosting) == false })
                XCTAssertEqual(isEnabled(L10n.string("Forward"), in: host.hosting), true, "One Back left the notes tab")
            } else {
                await host.settle(until: { host.accessibilityElements().contains { $0.label == L10n.string("New note") } })
                XCTAssertNil(book.selection)
                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("New note")))
                await host.settle(until: { book.selection != nil })
                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Back")))
                await host.settle(until: { book.selection == nil })
            }
        }
    }

    func testInTheNextDesignTheComposerHasTheFocusOnceTheTasksAreRestored() async throws {
        NewDesign.isOn = true
        let (model, sessions) = try makeModel(restoresIndex: true)
        model.splits.activate(.session(sessions[0].id))
        let workspace = model.taskWorkspaces.state(for: sessions[0].id, initialSurface: model.initialTaskSurface)
        var panels = workspace.panels
        panels.trailingSurfaceID = TaskSurfaceNavigationProjection.launcherID
        workspace.setPanels(panels)
        let size = NSSize(width: 1280, height: 640)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("HistoryRestore-\(UUID().uuidString)")))
        let host = WindowlessRender.Host(AnyView(MainWindow(model: model).frame(width: size.width, height: size.height)
            .defaultAppStorage(defaults)), size: size, alpha: 0, isKey: true)
        defer { host.close() }
        host.settle(passes: 12)
        XCTAssertTrue(model.isRestoringIndex)
        await model.restoreIndex()
        await host.settle(until: { host.window.firstResponder is ComposerMarkdownTextView })
        XCTAssertNotNil(model.taskWorkspaces.state(for: sessions[0].id, initialSurface: model.initialTaskSurface)
            .panels.trailingSurfaceID, "The side panel stayed open")
    }

    func testPressingBackOrForwardInAnUnfocusedPaneLeavesTheFocusWhereItWas() async throws {
        let (model, sessions) = try makeModel()
        model.splits.activate(.session(sessions[2].id))
        model.splits.activate(.session(sessions[0].id))
        model.splits.split(.right, placing: sessions[1].id)
        let split = try XCTUnwrap(model.splits.activeSplit)
        let right = try XCTUnwrap(split.panes.first { $0.sessionID == sessions[1].id }).id
        XCTAssertEqual(split.focusedPaneID, right, "The new pane has the focus")
        let host = makeHost(model, size: NSSize(width: 1280, height: 640))
        defer { host.close() }
        host.window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        host.window.orderFrontRegardless()
        host.settle(passes: 12)

        func press(_ label: String) throws {
            let frame = try XCTUnwrap(accessibilityFrame(label, in: host.hosting), label)
            let point = host.window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: host.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                    pressure: type == .leftMouseDown ? 1 : 0)))
            }
        }
        try press(L10n.string("Forward"))
        host.settle(passes: 6)
        XCTAssertEqual(model.splits.activeSplit?.focusedPaneID, right, "A press on Forward focused the pane under it")

        try press(L10n.string("Back"))
        await host.settle(until: { model.splits.selection == .session(sessions[2].id) })
        host.settle(passes: 4)
        XCTAssertEqual(model.splits.split(containing: sessions[1].id)?.focusedPaneID, right,
                       "A press on Back focused the pane under it before going back")
        model.splits.goForward()
        XCTAssertEqual(model.splits.activeSplit?.focusedPaneID, right, "Forward comes back to the pane that had the focus")
    }

    func testScreensOtherThanTasksShowNoBackOrForward() async throws {
        let (model, sessions) = try makeModel()
        model.splits.activate(.session(sessions[0].id))
        model.splits.activate(.session(sessions[1].id))
        model.mailbox.setEnabled(true)
        model.calendar.setEnabled(true)
        let host = makeHost(model, size: NSSize(width: 1180, height: 640))
        defer { host.close() }
        host.settle(passes: 12)
        for section in ["Mail", "Calendar"] {
            XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string(section)), section)
            await host.settle(until: { accessibilityFrame(L10n.string("Back"), in: host.hosting) == nil })
            XCTAssertNil(accessibilityFrame(L10n.string("Forward"), in: host.hosting), section)
        }
    }

    private func makeHost(_ model: AppModel, size: NSSize,
                          appearance: WindowlessRender.Appearance = .light) -> WindowlessRender.Host<AnyView> {
        WindowlessRender.Host(AnyView(MainWindow(model: model).frame(width: size.width, height: size.height)
            .environment(\.colorScheme, appearance.colorScheme)), size: size, appearance: appearance,
            alpha: 0)
    }

    private func accessibilityFrame(_ label: String, in root: NSView) -> NSRect? {
        WindowlessRender.withAccessibilityTree {
            func visit(_ node: AnyObject) -> NSRect? {
                for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                    if (child.accessibilityLabel?() ?? nil) == label { return child.accessibilityFrame?() }
                    if let found = visit(child) { return found }
                }
                return nil
            }
            return visit(root)
        }
    }

    private func assertButtons(in host: WindowlessRender.Host<AnyView>, backEnabled: Bool, forwardEnabled: Bool,
                               file: StaticString = #filePath, line: UInt = #line) throws {
        let labels = host.accessibilityElements().map(\.label)
        XCTAssertEqual(labels.filter { $0 == L10n.string("Back") }.count, 1, "\(labels)", file: file, line: line)
        XCTAssertEqual(labels.filter { $0 == L10n.string("Forward") }.count, 1, "\(labels)", file: file, line: line)
        XCTAssertEqual(isEnabled(L10n.string("Back"), in: host.hosting), backEnabled, file: file, line: line)
        XCTAssertEqual(isEnabled(L10n.string("Forward"), in: host.hosting), forwardEnabled, file: file, line: line)
    }

    private func isEnabled(_ label: String, in root: NSView) -> Bool? {
        WindowlessRender.withAccessibilityTree {
            func visit(_ node: AnyObject) -> Bool? {
                for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                    if (child.accessibilityLabel?() ?? nil) == label { return child.isAccessibilityEnabled?() }
                    if let found = visit(child) { return found }
                }
                return nil
            }
            return visit(root)
        }
    }

    private func render(_ name: String, model: AppModel, in directory: URL, size: NSSize, hidesSidebar: Bool = false,
                        check: (WindowlessRender.Host<AnyView>) async throws -> Void) async throws {
        for appearance in WindowlessRender.Appearance.allCases {
            let host = WindowlessRender.Host(AnyView(MainWindow(model: model).frame(width: size.width, height: size.height)
                .environment(\.colorScheme, appearance.colorScheme)), size: size, appearance: appearance)
            defer { host.close() }
            host.settle(passes: 12)
            if hidesSidebar {
                XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Hide sidebar")))
                await host.settle(until: { !host.accessibilityElements().contains { $0.label == L10n.string("Hide sidebar") } })
                host.settle(passes: 6)
            }
            try WindowlessRender.writePNG(host.capture().bitmap,
                                          to: directory.appending(path: "\(name)-\(appearance.suffix).png"))
            if appearance == .light { try await check(host) }
        }
    }

    private func makeModel(restoresIndex: Bool = false) throws -> (AppModel, [SessionRecord]) {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-history-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "yardlet", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("TitleBarHistory-\(UUID().uuidString)")))
        let titles = ["Accept trailing commas in the parser", "Fix the sidebar search", "Release checklist",
                      "Title Codex threads by request"]
        let sessions = titles.enumerated().map { index, title in
            SessionRecord(harness: index.isMultiple(of: 2) ? .claudeCode : .codex, workspaceURL: folder,
                          runtimeExecutableURL: URL(filePath: "/tmp/agent"), title: title, titleOrigin: .provider,
                          status: .ready, updatedAt: now.addingTimeInterval(-Double(index) * 60))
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
            restoresIndexOnLaunch: restoresIndex)
        addTeardownBlock { await model.shutdown() }
        _ = model.projects.ensureProject(forRoot: folder)
        model.splits.restore(knownSessionIDs: Set(sessions.map(\.id)), fallbackSessionID: nil)
        return (model, sessions)
    }
}
