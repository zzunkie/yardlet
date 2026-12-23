import Foundation
import Observation
import UWP
import WinAppSDK
import WinUI

struct BrowserWindowRequest {
    let session: UUID
    let title: String
    let workspace: TaskWorkspaceState
    let client: BrowserHostClient
    let log: QAEventLog
    let attach: @MainActor (BrowserComment) -> Void
    let source: UInt64
}

@MainActor
final class BrowserWindows {
    static let shared = BrowserWindows()
    private var windows: [UUID: BrowserWindow] = [:]

    func open(_ request: BrowserWindowRequest) {
        if let window = windows[request.session] { return window.show() }
        guard !TaskSurfaceNavigationProjection.browserKeys(in: request.workspace.panels).isEmpty else { return }
        request.workspace.isBrowserPoppedOut = true
        let window = BrowserWindow(request) { [weak self] in self?.windows[request.session] = nil }
        windows[request.session] = window
        window.open()
    }

    func show(_ session: UUID) {
        windows[session]?.show()
    }

    func dock(_ session: UUID) {
        windows[session]?.dock()
    }
}

@MainActor
final class BrowserWindow {
    static let size = (width: 1100.0, height: 780.0)
    static let minimumSize = (width: 480.0, height: 360.0)

    private let request: BrowserWindowRequest
    private let onEnd: @MainActor () -> Void
    private let window = Window()
    private let root = Grid()
    private var scaled: ScaledWindowRoot?
    private var panel: BrowserPanel?
    private var isEnded = false

    init(_ request: BrowserWindowRequest, onEnd: @escaping @MainActor () -> Void) {
        self.request = request
        self.onEnd = onEnd
    }

    func open() {
        window.title = request.title
        window.systemBackdrop = MicaBackdrop()
        let panel = BrowserPanel(session: request.session, workspace: request.workspace, client: request.client,
                                 log: request.log, place: .window, attach: request.attach) { [weak self] in self?.dock() }
        self.panel = panel
        panel.moveOut = { [weak self] in self?.dock() }
        panel.windowHandle = { [weak self] in self?.window.appWindow.id.value ?? 0 }
        root.children.append(panel.view)
        root.previewKeyDown.addHandler { _, args in
            guard let args, let press = TaskKeys.terminalPress(args.key.rawValue), WebPageKeys.takeInPanel(press) else { return }
            args.handled = true
        }
        let scaled = ScaledWindowRoot(root: root) { _ in }
        self.scaled = scaled
        window.content = scaled.view
        WindowsTheme.follow(root)
        followTheme()
        window.appWindow.closing.addHandler { [weak self] _, args in
            guard let self, !isEnded else { return }
            args?.cancel = true
            Task { @MainActor in self.dock() }
        }
        window.closed.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.end()
            Task { @MainActor in withExtendedLifetime(self) {} }
        }
        WindowPlacement.place(window, size: Self.size, minimum: Self.minimumSize, over: request.source)
        QABackground.open(window)
        panel.start()
        followTabs()
        request.log.write("browser: in a window of its own")
    }

    func show() {
        QABackground.open(window)
    }

    func dock() {
        end()
        try? window.close()
    }

    private func end() {
        guard !isEnded else { return }
        isEnded = true
        panel?.stop()
        panel = nil
        request.workspace.isBrowserPoppedOut = false
        request.log.write("browser: back in the panel")
        onEnd()
    }

    private func followTabs() {
        guard !isEnded else { return }
        let ends = withObservationTracking {
            !request.workspace.isBrowserPoppedOut
                || TaskSurfaceNavigationProjection.browserKeys(in: request.workspace.panels).isEmpty
        } onChange: { [weak self] in
            Task { @MainActor in self?.followTabs() }
        }
        if ends { dock() }
    }

    private func followTheme() {
        let draw: @MainActor (Bool) -> Void = { [weak self] dark in
            self?.window.appWindow.titleBar.preferredTheme = dark ? .dark : .light
        }
        draw(root.actualTheme == .dark)
        root.actualThemeChanged.addHandler { sender, _ in
            guard let sender, sender.isLoaded else { return }
            draw(sender.actualTheme == .dark)
        }
    }
}

@MainActor
final class BrowserElsewherePane {
    let view = Grid()

    init(show: @escaping @MainActor () -> Void, dock: @escaping @MainActor () -> Void, onClose: @escaping @MainActor () -> Void) {
        let close = ComposerParts.iconButton("\u{E711}", name: L10n.string("Close panel"), size: 11,
                                             foreground: WindowsTheme.secondaryText, fill: nil, radius: 7)
        close.horizontalAlignment = .right
        close.verticalAlignment = .top
        close.margin = Thickness(left: 0, top: 8, right: 8, bottom: 0)
        close.click.addHandler { _, _ in onClose() }
        let words = ConversationStyle.text(L10n.string("This browser is open in a separate window."),
                                           size: ConversationStyle.calloutSize, tone: .secondary)
        words.textAlignment = .center
        let showButton = Button(), dockButton = Button()
        showButton.content = L10n.string("Show Window")
        showButton.click.addHandler { _, _ in show() }
        dockButton.content = L10n.string("Dock Back into Panel")
        dockButton.click.addHandler { _, _ in dock() }
        let buttons = ConversationStyle.row([showButton, dockButton], spacing: 8)
        buttons.horizontalAlignment = .center
        let icon = ConversationStyle.icon("\u{E8A7}", size: 26)
        icon.horizontalAlignment = .center
        let stack = StackPanel()
        stack.spacing = 12
        stack.margin = Thickness(left: 24, top: 24, right: 24, bottom: 24)
        stack.verticalAlignment = .center
        for element in [icon, words, buttons] as [UIElement] { stack.children.append(element) }
        view.children.append(stack)
        view.children.append(close)
        try? AutomationProperties.setName(view, L10n.string("Browser"))
    }
}
