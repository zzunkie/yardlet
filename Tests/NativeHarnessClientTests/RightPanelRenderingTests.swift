import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

/// Renders a task's side panel offscreen into `.build/right-panel-qa`; the Review tab reads this
/// checkout's Git state.
@MainActor
final class RightPanelRenderingTests: XCTestCase {
    private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    private var directory: URL { root.appending(path: ".build/right-panel-qa") }

    func testSidePanelOpensToContentWithItsTabStripForEveryHarness() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let toggle = TaskSurfaceNavigationProjection.sidePanelToggleID
        for appearance in [ColorScheme.light, .dark] {
            let suffix = appearance == .dark ? "dark" : "light"

            // A task whose side panel was never used opens to the launcher, as the Codex app's does.
            let codex = session(.codex, title: "Fix the session index migration")
            let first = TaskWorkspaceState()
            first.setPanels(TaskSurfaceNavigationProjection.toggledPanelState(current: first.panels, targetID: toggle))
            XCTAssertEqual(first.panels.trailingSurfaceID, TaskSurfaceNavigationProjection.launcherID)
            try write(PanelHost(session: codex, workspace: first), appearance: appearance,
                      size: NSSize(width: 1180, height: 640), name: "first-open-codex-\(suffix).png")

            // The same for Claude Code, after Files and Browser were opened beside Review; the panel
            // was hidden and shown again, so it returns to the tab used last.
            let claude = session(.claudeCode, title: "Landing page copy")
            let tabs = TaskWorkspaceState()
            tabs.setPanels(TaskSurfaceNavigationProjection.showing("files", in: tabs.panels))
            let browserTab = TaskSurfaceNavigationProjection.browserTabID(UUID())
            tabs.setPanels(TaskSurfaceNavigationProjection.showing(browserTab, in: tabs.panels))
            tabs.setPanels(TaskSurfaceNavigationProjection.showing("diff", in: tabs.panels))
            tabs.setPanels(TaskSurfaceNavigationProjection.toggledPanelState(current: tabs.panels, targetID: toggle))
            tabs.setPanels(TaskSurfaceNavigationProjection.toggledPanelState(current: tabs.panels, targetID: toggle))
            XCTAssertEqual(tabs.panels.trailingSurfaceID, "diff")
            XCTAssertEqual(tabs.panels.trailingTabs, ["files", browserTab, "diff"])
            try write(PanelHost(session: claude, workspace: tabs), appearance: appearance,
                      size: NSSize(width: 1180, height: 640), name: "tabs-claude-\(suffix).png")

            // A narrow panel with every tab open, Files shown.
            let narrow = TaskWorkspaceState()
            for id in ["diff", TaskSurfaceNavigationProjection.browserTabID(UUID()), "sideChat", "files"] {
                narrow.setPanels(TaskSurfaceNavigationProjection.showing(id, in: narrow.panels))
            }
            narrow.layout.panelWidth = 360
            try write(PanelHost(session: codex, workspace: narrow), appearance: appearance,
                      size: NSSize(width: 980, height: 520), name: "narrow-codex-\(suffix).png")

            // The width dragged in one task is the width the next task's panel opens at, as the
            // Codex app keeps one right-panel width: the first task's panel was dragged to 560, and
            // a task opened afterwards shows its launcher at 560 rather than the 420 default.
            let store = TaskWorkspaceStore(repository: InMemoryTaskWorkspaceRepository())
            let dragged = store.state(for: UUID())
            dragged.setPanels(TaskSurfaceNavigationProjection.showing(TaskSurfaceNavigationProjection.browserTabID(UUID()),
                                                                      in: dragged.panels))
            dragged.layout.panelWidth = 560
            let next = store.state(for: UUID())
            next.setPanels(TaskSurfaceNavigationProjection.toggledPanelState(current: next.panels, targetID: toggle))
            XCTAssertEqual(next.layout.panelWidth, 560)
            try write(PanelHost(session: claude, workspace: next), appearance: appearance,
                      size: NSSize(width: 1180, height: 640), name: "shared-width-next-task-\(suffix).png")
        }
    }

    func testOpeningFilesInTheExplorerAndSwitchingAcrossACrowdedStrip() async throws {
        typealias Nav = TaskSurfaceNavigationProjection
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try WorkspaceFilePreviewRenderingTests.pdfData().write(to: folder.appending(path: "Report.pdf"))
        try "# Project notes\n\nReview the latest report.\n".write(
            to: folder.appending(path: "Notes.md"), atomically: true, encoding: .utf8)
        let task = SessionRecord(harness: .codex, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/usr/bin/false"),
                                 title: "Review the project files")
        let workspace = TaskWorkspaceState()
        workspace.layout.panelWidth = 420
        workspace.setPanels(Nav.showing("files", in: workspace.panels))
        let host = WindowlessRender.Host(PanelHost(session: task, workspace: workspace)
            .background(ParityTheme.canvas).environment(\.colorScheme, .light),
            size: NSSize(width: 1100, height: 580), appearance: .light)
        defer { host.close() }
        let output = try WindowlessRender.directory("file-tabs-qa")
        await host.settle { workspace.files.matches.contains("Report.pdf") }
        XCTAssertTrue(host.hosting.pressButton(labeled: "Report.pdf"))
        await host.settle { workspace.shownFileTab?.title == "Report.pdf" }
        XCTAssertTrue(host.hosting.pressButton(labeled: L10n.string("Files")))
        await host.settle { workspace.panels.trailingSurfaceID == "files" }
        XCTAssertTrue(host.hosting.pressButton(labeled: "Notes.md"))
        await host.settle { workspace.shownFileTab?.title == "Notes.md" }
        let notes = try XCTUnwrap(workspace.openFilePaths.last)
        let reader = workspace.fileTabs.reader(for: notes, in: task.workspaceURL)
        await host.settle { reader.document != nil }
        let viewKey = WorkspaceFilePreviewKind.markdown.preferenceKey
        let previousView = UserDefaults.standard.string(forKey: viewKey)
        defer { UserDefaults.standard.set(previousView, forKey: viewKey) }
        reader.selectFileView(.preview)
        await host.settle { host.accessibilityElements().contains { $0.description.contains("Project notes") } }
        try WindowlessRender.writePNG(host.capture().bitmap, to: output.appending(path: "markdown.png"))

        for index in 1...7 {
            let file = folder.appending(path: "Implementation notes \(index).txt")
            try "Notes".write(to: file, atomically: true, encoding: .utf8)
            XCTAssertTrue(workspace.openFileTab(file, in: task.workspaceURL))
        }
        XCTAssertNotNil(workspace.openBrowserTab())
        XCTAssertTrue(workspace.openFileTab(folder.appending(path: "Report.pdf"), in: task.workspaceURL))
        await host.settle {
            host.accessibilityElements(visibleOnly: true).contains { $0.label == L10n.format("Close tab %@", "Report.pdf") }
        }
        // Wait for the PDF's asynchronously drawn text in the middle of the page.
        try await waitUntil {
            let bitmap = try host.capture().bitmap
            for y in stride(from: bitmap.pixelsHigh / 3, to: bitmap.pixelsHigh * 2 / 3, by: 7) {
                for x in stride(from: bitmap.pixelsWide * 2 / 3, to: bitmap.pixelsWide * 4 / 5, by: 7) {
                    if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.redComponent < 0.2 {
                        return true
                    }
                }
            }
            return false
        }
        try WindowlessRender.writePNG(host.capture().bitmap, to: output.appending(path: "crowded-pdf.png"))
        XCTAssertTrue(host.hosting.pressButton(labeled: L10n.format("Close tab %@", "Report.pdf")))
        XCTAssertEqual(workspace.panels.trailingSurfaceID, Nav.fileTabID(notes))
        await host.settle { host.accessibilityElements().contains { $0.description.contains("Project notes") } }
        try WindowlessRender.writePNG(host.capture().bitmap, to: output.appending(path: "crowded-markdown.png"))
    }

    func testCloseCommandFollowsFileFocusIncludingNativeEditorsAndPreviews() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try WorkspaceFilePreviewRenderingTests.pdfData().write(to: folder.appending(path: "Report.pdf"))
        try WorkspaceFilePreviewRenderingTests.pngData().write(to: folder.appending(path: "Preview.png"))
        try WorkspaceFilePreviewRenderingTests.writeSilentAudio(to: folder.appending(path: "Silence.wav"))
        try "let value = 2".write(to: folder.appending(path: "Example.swift"), atomically: true, encoding: .utf8)
        try "# Heading".write(to: folder.appending(path: "Notes.md"), atomically: true, encoding: .utf8)
        try "Name,Qty\nPears,2".write(to: folder.appending(path: "Prices.csv"), atomically: true, encoding: .utf8)
        let workspace = TaskWorkspaceState()
        let outside = NSTextView()
        let probe = CloseCommandProbe()
        let host = WindowlessRender.Host(CloseCommandFixture(workspace: workspace, folder: folder,
                                                             outside: outside, probe: probe),
                                         size: NSSize(width: 680, height: 350), titled: true, alpha: 0)
        defer { host.close() }
        host.window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        host.window.orderBack(nil)
        host.window.makeKey()
        // A menu action keeps the tested first responder in place while Command-W is dispatched.
        let menu = NSMenu()
        menu.autoenablesItems = false
        let item = ActionMenuItem("Close") {
            let tabs = YardletTabCommandSet(canCloseTab: probe.multipleWindowTabs, closeTab: { probe.fallback = .windowTab })
            (tabs.closeAction(focusedFile: probe.fileAction) ?? { probe.fallback = .window })()
        }
        item.keyEquivalent = "w"
        item.keyEquivalentModifierMask = .command
        menu.addItem(item)
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.window.windowNumber, context: nil,
            characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13))

        for name in ["Example.swift", "Report.pdf", "Notes.md", "Prices.csv", "Preview.png", "Silence.wav", "Missing.txt"] {
            XCTAssertTrue(workspace.openFileTab(folder.appending(path: name), in: folder))
            await host.settle { probe.ownsFocus }
            if name == "Example.swift" { XCTAssertTrue(host.window.firstResponder is WorkspaceFileTextView) }
            XCTAssertTrue(host.window.makeFirstResponder(outside))
            await host.settle { !probe.ownsFocus }
            for multiple in [true, false] {
                probe.multipleWindowTabs = multiple
                probe.fallback = nil
                guard menu.performKeyEquivalent(with: key) else { return XCTFail("Command-W did not reach the menu") }
                await host.settle { probe.fallback != nil }
                XCTAssertEqual(probe.fallback, multiple ? .windowTab : .window)
            }
            XCTAssertEqual(workspace.shownFileTab?.title, name)
            workspace.keyboardFocus.move(to: .files)
            await host.settle { probe.ownsFocus }
            guard menu.performKeyEquivalent(with: key) else { return XCTFail("Command-W did not reach the menu") }
            await host.settle { workspace.shownFileTab == nil }
            await host.settle { !probe.ownsFocus }
        }
    }

    /// A side panel below the area's header leaves its toggle to the header's, right above it; beside the
    /// conversation, and for the terminal or a panel no header toggles, it keeps its own close button.
    func testAPanelBelowTheAreaHeaderLeavesItsToggleToTheHeader() {
        func buttons(_ kind: WorkSurfacePanelKind?, belowHeader: Bool) -> [String] {
            let host = WindowlessRender.Host(
                WorkSurfacePanelControls(kind: kind, onClose: {})
                    .environment(\.workSurfaceBelowAreaHeader, belowHeader),
                size: NSSize(width: 200, height: 40))
            defer { host.close() }
            host.settle(passes: 2)
            return host.accessibilityElements().filter { $0.role == "AXButton" }.map(\.label)
        }
        XCTAssertEqual(buttons(.taskSidePanel, belowHeader: true), [])
        XCTAssertEqual(buttons(.taskSidePanel, belowHeader: false), [WorkSurfacePanelKind.taskSidePanel.title])
        XCTAssertEqual(buttons(.terminal, belowHeader: true), [WorkSurfacePanelKind.terminal.title])
        XCTAssertEqual(buttons(.sidePanel, belowHeader: true), [WorkSurfacePanelKind.sidePanel.title])
        XCTAssertEqual(buttons(nil, belowHeader: true), [L10n.string("Close panel")])
    }

    private func session(_ harness: HarnessKind, title: String) -> SessionRecord {
        SessionRecord(harness: harness, workspaceURL: root, runtimeExecutableURL: URL(filePath: "/usr/bin/false"),
                      title: title)
    }

    private func write<Content: View>(_ view: Content, appearance: ColorScheme, size: NSSize, name: String) throws {
        let host = WindowlessRender.Host(view
            .frame(width: size.width, height: size.height)
            .background(ParityTheme.canvas)
            .environment(\.colorScheme, appearance), size: size, appearance: WindowlessRender.Appearance(appearance))
        defer { host.close() }
        // The Review tab reads Git in the background before it draws its diff.
        host.settle(passes: 40, interval: 0.05)
        try WindowlessRender.writePNG(host.capture().bitmap, to: directory.appending(path: name))
    }
}

@MainActor
private final class CloseCommandProbe {
    enum Fallback { case windowTab, window }
    var multipleWindowTabs = true
    var fallback: Fallback?
    var fileAction: (() -> Void)?
    var ownsFocus: Bool { fileAction != nil }
}

private struct CloseCommandFixture: View {
    let workspace: TaskWorkspaceState
    let folder: URL
    let outside: NSTextView
    let probe: CloseCommandProbe
    @FocusedValue(\.yardletCloseFileTab) private var closeFileTab

    var body: some View {
        HStack {
            OutsideEditor(editor: outside)
            if let tab = workspace.shownFileTab {
                TaskFilesPane(workspaceURL: folder, workspace: workspace, tab: tab,
                              onClose: { workspace.closeSidePanelTabs([tab.id]) }, openInBrowser: { _ in })
            }
        }
        .environment(\.taskKeyboardFocus, workspace.keyboardFocus)
        .onChange(of: closeFileTab != nil, initial: true) { _, _ in probe.fileAction = closeFileTab }
    }

    private struct OutsideEditor: NSViewRepresentable {
        let editor: NSTextView
        func makeNSView(context: Context) -> NSTextView { editor }
        func updateNSView(_ view: NSTextView, context: Context) {}
    }
}

private struct PanelHost: View {
    let session: SessionRecord
    let workspace: TaskWorkspaceState
    @FocusState private var focused: TaskSurface?

    var body: some View {
        TaskDetail(
            sideChat: AnyView(SideChatPanel(
                workspaceURL: session.workspaceURL, harness: session.harness, childID: nil, isLoading: false,
                errorMessage: nil, parentFocus: workspace.keyboardFocus, childFocus: nil, onCreate: {}, onClose: {},
                content: nil)),
            onOpenSideChat: {},
            session: session, composerDraft: TaskComposerDraft(), workspaceState: workspace,
            panelState: Binding(get: { workspace.panels }, set: { workspace.setPanels($0) }),
            focusedSurface: $focused, transcript: TaskTranscriptReader([]), errorMessage: nil, codexTaskState: nil,
            codexHistorySelection: nil, codexQueue: [], codexCapabilities: .empty, providerCapabilities: nil,
            providerUsage: nil, isProviderAttached: false, onShowCodexCapabilities: {},
            conversationActions: ConversationActions(retryTurn: { _ in }, showHarnessSettings: {}),
            composerActions: ComposerActions(
                submitCodex: { _, _ in }, removeQueued: { _ in }, retryQueued: { _ in }, moveQueued: { _, _ in },
                sendQueuedNow: { _ in }, editQueued: { _ in nil }, resumeQueue: {}
            )
        )
        .environment(\.taskKeyboardFocus, workspace.keyboardFocus)
    }
}
