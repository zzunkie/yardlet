import AppKit
import Observation
import SwiftUI

struct BrowserPopOutStyle {
    var interfaceScale: CGFloat
    var colorTheme: MacColorTheme
    var codeFont: YardletCodeFont
    var dynamicTypeSize: DynamicTypeSize
    var openSettings: (@MainActor (SettingsDestination) -> Void)?
}

struct BrowserPopOutRequest {
    let session: UUID
    let workspace: TaskWorkspaceState
    let client: BrowserHostClient
    let workspaceURL: URL
    let title: String
    let onPickElement: ((BrowserComment) -> Void)?
}

@MainActor
final class BrowserPopOutWindows: NSObject, NSWindowDelegate {
    static let shared = BrowserPopOutWindows()
    static let defaultSize = CGSize(width: 1100, height: 780)
    static let minimumSize = CGSize(width: 480, height: 360)

    private struct Entry {
        let window: NSWindow
        weak var workspace: TaskWorkspaceState?
    }

    private var entries: [UUID: Entry] = [:]

    var sessions: Set<UUID> { Set(entries.keys) }

    func window(for session: UUID) -> NSWindow? { entries[session]?.window }

    func popOut(_ request: BrowserPopOutRequest, style: BrowserPopOutStyle, from source: NSWindow?) {
        if let window = entries[request.session]?.window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        guard let key = Self.shownKey(in: request.workspace) else { return }
        let session = request.session
        let pane = BrowserPopOutPane(request: request, key: key) { [weak self] in self?.dock(session) }
            .environment(\.yardletInterfaceScale, style.interfaceScale)
            .environment(\.yardletColorTheme, style.colorTheme)
            .environment(\.yardletCodeFont, style.codeFont)
            .environment(\.openSettings, style.openSettings)
            .modifier(MacThemeContent(theme: style.colorTheme))
            .dynamicTypeSize(style.dynamicTypeSize)
            .tint(Color.primary)
        let hosting = NSHostingView(rootView: AnyView(pane))
        hosting.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.defaultSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = request.title
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentMinSize = Self.minimumSize
        window.contentView = hosting
        window.delegate = self
        window.setFrame(Self.frame(for: Self.defaultSize, beside: source?.frame), display: false)
        entries[session] = Entry(window: window, workspace: request.workspace)
        request.workspace.isBrowserPoppedOut = true
        watch(session, request.workspace)
        if QABackground.isOn { QABackground.moveOffScreen(window) }
        window.makeKeyAndOrderFront(nil)
    }

    func show(_ session: UUID) {
        entries[session]?.window.makeKeyAndOrderFront(nil)
    }

    func dock(_ session: UUID) {
        entries[session]?.window.close()
    }

    func dockAll() {
        for entry in entries.values { entry.window.close() }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let (session, entry) = entries.first(where: { $0.value.window === window }) else { return }
        entries[session] = nil
        window.delegate = nil
        window.contentView = nil
        entry.workspace?.isBrowserPoppedOut = false
    }

    private func watch(_ session: UUID, _ workspace: TaskWorkspaceState) {
        let ends = withObservationTracking {
            !workspace.isBrowserPoppedOut || TaskSurfaceNavigationProjection.browserKeys(in: workspace.panels).isEmpty
        } onChange: { [weak self, weak workspace] in
            Task { @MainActor in
                guard let self, let workspace, self.entries[session]?.workspace === workspace else { return }
                self.watch(session, workspace)
            }
        }
        if ends { dock(session) }
    }

    static func shownKey(in workspace: TaskWorkspaceState) -> UUID? {
        TaskSurfaceNavigationProjection.browserKey(inTab: workspace.panels.trailingSurfaceID)
            ?? TaskSurfaceNavigationProjection.browserKey(inTab: TaskSurfaceNavigationProjection.latestBrowserTab(in: workspace.panels))
    }

    static func frame(for size: CGSize, beside source: CGRect?) -> CGRect {
        let screen = source.flatMap { frame in NSScreen.screens.first { $0.frame.intersects(frame) } } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return CGRect(origin: .zero, size: size) }
        return placement(for: size, beside: source, in: visible)
    }

    static func placement(for size: CGSize, beside source: CGRect?, in visible: CGRect) -> CGRect {
        let width = min(size.width, visible.width), height = min(size.height, visible.height)
        let anchor = source ?? visible
        var origin = CGPoint(x: anchor.midX - width / 2 + 40, y: anchor.midY - height / 2 - 40)
        origin.x = min(max(origin.x, visible.minX), visible.maxX - width)
        origin.y = min(max(origin.y, visible.minY), visible.maxY - height)
        return CGRect(origin: origin, size: CGSize(width: width, height: height))
    }
}

struct BrowserPopOutPane: View {
    let request: BrowserPopOutRequest
    let key: UUID
    let dock: @MainActor @Sendable () -> Void

    private var workspace: TaskWorkspaceState { request.workspace }

    var body: some View {
        BrowserHostPane(
            session: request.session, key: key, workspace: workspace, client: request.client,
            workspaceURL: request.workspaceURL,
            onNewTab: { [workspace] in if workspace.openBrowserTab() == nil { NSSound.beep() } },
            onCloseTab: { [workspace] key in workspace.closeSidePanelTabs([TaskSurfaceNavigationProjection.browserTabID(key)]) },
            onShowTab: { [workspace] key in Self.show(TaskSurfaceNavigationProjection.browserTabID(key), in: workspace) },
            onPickElement: request.onPickElement,
            onDock: dock
        )
        .environment(\.workSurfaceNavigation, navigation)
        .background(ParityTheme.canvas)
    }

    private var navigation: WorkSurfaceNavigation {
        let workspace = workspace
        let ids = workspace.panels.trailingTabs.filter { TaskSurfaceNavigationProjection.browserKey(inTab: $0) != nil }
        let active = BrowserPopOutWindows.shownKey(in: workspace).map(TaskSurfaceNavigationProjection.browserTabID)
        return WorkSurfaceNavigation(
            tabs: ids.compactMap { TaskSidePanelTabs.tab($0, browserTabs: workspace.browserTabs) },
            activeID: active,
            choices: [],
            select: { id in Self.show(id, in: workspace) },
            open: { id in Self.show(id, in: workspace) },
            closeTab: { id in workspace.closeSidePanelTabs([id]) },
            closeTabs: { ids in workspace.closeSidePanelTabs(ids) },
            closePanel: dock,
            kind: .sidePanel,
            browserMenu: .make(for: workspace),
            newTab: WorkSurfaceNewTab(help: L10n.string("New Tab")) {
                if workspace.openBrowserTab() == nil { NSSound.beep() }
            }
        )
    }

    @MainActor
    private static func show(_ id: String, in workspace: TaskWorkspaceState) {
        workspace.setPanels(TaskSurfaceNavigationProjection.showing(id, in: workspace.panels))
    }
}

struct BrowserPoppedOutPlaceholder: View {
    let session: UUID
    let workspace: TaskWorkspaceState
    let workspaceURL: URL
    let onClose: () -> Void

    private var title: String {
        guard let key = BrowserPopOutWindows.shownKey(in: workspace), let tab = workspace.browserTabs.tab(key) else {
            return L10n.string("Browser")
        }
        return BrowserTabTitle.make(pageTitle: tab.title, address: tab.address)
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkSurfaceHeader(title: title, systemName: "globe", workspaceURL: workspaceURL, onClose: onClose) {
                ParityIconButton(systemName: "rectangle.righthalf.inset.filled", help: L10n.string("Dock Back into Panel")) {
                    BrowserPopOutWindows.shared.dock(session)
                }
            }
            VStack(spacing: 12) {
                Image(systemName: "macwindow.on.rectangle")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(.secondaryText)
                    .accessibilityHidden(true)
                Text(L10n.string("This browser is open in a separate window."))
                    .font(.callout)
                    .foregroundStyle(.secondaryText)
                    .multilineTextAlignment(.center)
                HStack(spacing: 8) {
                    Button(L10n.string("Show Window")) { BrowserPopOutWindows.shared.show(session) }
                    Button(L10n.string("Dock Back into Panel")) { BrowserPopOutWindows.shared.dock(session) }
                }
                .controlSize(.regular)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
    }
}
