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
    let attach: (@MainActor (BrowserComment) -> Void)?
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

    func close() {
        for window in Array(windows.values) { window.close() }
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
        window.systemBackdrop = WindowsTheme.backdrop()
        let panel = BrowserPanel(session: request.session, workspace: request.workspace, client: request.client,
                                 log: request.log, place: .window, attach: request.attach) { [weak self] in self?.dock() }
        self.panel = panel
        panel.moveOut = { [weak self] in self?.dock() }
        let handle = window.appWindow.id.value
        panel.windowHandle = { handle }
        root.children.append(panel.view)
        root.previewKeyDown.addHandler { _, args in
            guard let args, let press = TaskKeys.terminalPress(args.key.rawValue),
                  WebPageKeys.takeInPanel(press, isHeld: args.keyStatus.wasKeyDown) else { return }
            args.handled = true
        }
        let scaled = ScaledWindowRoot(root: root) { _ in }
        self.scaled = scaled
        window.content = scaled.view
        WindowsTheme.follow(scaled.view)
        window.followTitleBarTheme(of: root)
        if let appWindow = window.appWindow {
            appWindow.closing.addHandler { [weak self] _, args in
                guard let self, !isEnded else { return }
                args?.cancel = true
                Task { @MainActor in self.dock() }
            }
        }
        window.activated.addHandler { _, args in _ = WindowKeyboard.comesTo(handle, by: args?.windowActivationState) }
        window.closed.addHandler { [weak self] _, _ in
            WindowKeyboard.forget(handle)
            guard let self else { return }
            self.end()
            Task { @MainActor in withExtendedLifetime(self) {} }
        }
        WindowPlacement.place(window, size: Self.size, minimum: Self.minimumSize, over: request.source)
        WindowsHeldTitleBar.follow(handle)
        QABackground.open(window)
        panel.start()
        panel.takeNewAddress()
        followTabs()
        request.log.write("browser: in a window of its own")
    }

    func show() {
        QABackground.open(window)
        WindowsForeground.bring(window.appWindow.id.value)
    }

    func dock() {
        end()
        try? window.close()
    }

    func close() {
        end(returnsTabs: false)
        try? window.close()
    }

    private func end(returnsTabs: Bool = true) {
        guard !isEnded else { return }
        isEnded = true
        if let handle = window.appWindow?.id.value { WindowsDialogThread.cancel(over: handle) }
        panel?.stop()
        panel = nil
        if returnsTabs {
            request.workspace.isBrowserPoppedOut = false
            request.log.write("browser: back in the panel")
        }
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
}

@MainActor
final class BrowserElsewherePane {
    let view = Grid()

    init(show: @escaping @MainActor () -> Void, dock: @escaping @MainActor () -> Void) {
        let words = ConversationStyle.prose(L10n.string("This browser is open in a separate window."),
                                            size: ConversationStyle.calloutSize, tone: .secondary)
        words.textAlignment = .center
        let buttons = ConversationStyle.row([
            ConversationStyle.grayButton(L10n.string("Show Window"), action: show),
            ConversationStyle.grayButton(L10n.string("Dock Back into Panel"), action: dock)
        ], spacing: 8)
        buttons.horizontalAlignment = .center
        let icon = ConversationStyle.icon("\u{E7C4}", size: 28)
        icon.horizontalAlignment = .center
        let stack = StackPanel()
        stack.spacing = 12
        stack.margin = Thickness(left: 24, top: 24, right: 24, bottom: 24)
        stack.verticalAlignment = .center
        for element in [icon, words, buttons] as [UIElement] { stack.children.append(element) }
        view.children.append(stack)
        try? AutomationProperties.setName(view, L10n.string("Browser"))
    }
}
