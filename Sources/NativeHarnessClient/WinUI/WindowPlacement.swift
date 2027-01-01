import Foundation
import UWP
import WinAppSDK
import WinSDK
import WinUI

extension AppWindowTitleBar {
    @MainActor
    func paintButtons(dark: Bool) {
        preferredTheme = dark ? .dark : .light
        guard NewDesign.shows(.colors) else { return }
        let skin = WindowsTheme.windowButtonSkin(dark: dark)
        let text = skin.map { UWP.Color($0.text) }
        buttonForegroundColor = text
        buttonHoverForegroundColor = text
        buttonPressedForegroundColor = text
        buttonInactiveForegroundColor = skin.map { UWP.Color($0.text2) }
        buttonHoverBackgroundColor = skin.map { UWP.Color(DesignColor($0.fill.over($0.side.rgb))) }
        buttonPressedBackgroundColor = skin.map { UWP.Color(DesignColor($0.fillHover.over($0.side.rgb))) }
    }
}

extension Window {
    @MainActor
    func followTitleBarTheme(of root: FrameworkElement) {
        let draw: @MainActor (Bool) -> Void = { [weak self] dark in
            guard let titleBar = self?.appWindow?.titleBar else { return }
            titleBar.paintButtons(dark: dark)
        }
        draw(root.actualTheme == .dark)
        if NewDesign.shows(.colors) { WindowsTheme.followColors(self) { draw(WindowsTheme.isDark) } }
        root.actualThemeChanged.addHandler { sender, _ in
            guard let sender, sender.isLoaded else { return }
            draw(sender.actualTheme == .dark)
        }
        root.loaded.addHandler { sender, _ in
            guard let root = sender as? FrameworkElement else { return }
            draw(root.actualTheme == .dark)
        }
    }
}

@MainActor
final class WindowPlacement {
    static let minimumWidth: Double = 760
    static let minimumHeight: Double = 520
    static let standardWidth: Double = 1000
    static let standardHeight: Double = 680
    private static let settlingTime = Duration.seconds(1)

    private let window: Window
    var key: String
    private let keepsPosition: Bool
    private let handle: HWND?
    private let presenter: OverlappedPresenter?
    private var opensMaximized = false
    private var followsScale = false
    private var followsMoves = false
    private var movedAt = ContinuousClock.now
    private var settling: Task<Void, Never>?

    init(window: Window, key: String, keepsPosition: Bool) {
        self.window = window
        self.key = key
        self.keepsPosition = keepsPosition
        handle = HWND(bitPattern: UInt(window.appWindow.id.value))
        presenter = try? OverlappedPresenter.create()
    }

    var stepBeside: Int { Int((32 * scale).rounded()) }

    private var scale: Double { WindowsDisplayScale.of(handle) }

    func restore() {
        if let presenter { try? window.appWindow.setPresenter(presenter) }
        var current = RECT()
        if let handle { _ = GetWindowRect(handle, &current) }
        let saved = DesktopWindowPlacement.saved(key)?.inPixels(scale: scale)
        let standard = DesktopWindowPlacement.Frame(
            x: Int(current.left), y: Int(current.top),
            width: Int((Self.standardWidth * scale).rounded()), height: Int((Self.standardHeight * scale).rounded()))
        var frame = saved?.frame ?? standard
        if !keepsPosition || saved == nil {
            frame.x = standard.x
            frame.y = standard.y
        }
        let monitor = keepsPosition ? Self.monitor(near: frame) : MonitorFromWindow(handle, DWORD(MONITOR_DEFAULTTONEAREST))
        guard let area = Self.workArea(of: monitor) else { return }
        let kept = DesktopWindowPlacement(frame: frame, isMaximized: saved?.isMaximized ?? false, scale: saved?.scale)
        var placement = kept.fitted(into: area, minimumWidth: 0, minimumHeight: 0)
        Self.move(window, handle, to: placement.frame)
        let minimum = minimumSize(in: area)
        let fitted = kept.resized(for: scale).fitted(into: area, minimumWidth: minimum.width, minimumHeight: minimum.height)
        if fitted != placement {
            placement = fitted
            Self.move(window, handle, to: placement.frame)
        }
        applyMinimum()
        opensMaximized = placement.isMaximized
        let shown = placement.frame
        QAEventLog.shared.write("window placement: \(shown.width)x\(shown.height)\(opensMaximized ? ", maximized" : "")")
    }

    func finishOpening() {
        applyMinimum()
        followScale()
        followMoves()
        guard opensMaximized, !QABackground.isOn else { return }
        try? presenter?.maximize()
    }

    func show(behind above: UInt64) {
        guard let handle else { return }
        _ = SetWindowPos(handle, HWND(bitPattern: UInt(above)), 0, 0, 0, 0,
                         UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW))
    }

    private func minimumSize(in area: DesktopWindowPlacement.Frame) -> (width: Int, height: Int) {
        let scale = scale
        return (min(Int((Self.minimumWidth * scale).rounded()), area.width),
                min(Int((Self.minimumHeight * scale).rounded()), area.height))
    }

    private func applyMinimum() {
        guard let presenter else { return }
        Self.limit(presenter, of: handle, to: (Self.minimumWidth, Self.minimumHeight))
    }

    private static func limit(_ presenter: OverlappedPresenter, of handle: HWND?, to minimum: (width: Double, height: Double)) {
        guard let handle, IsWindow(handle),
              let area = workArea(of: MonitorFromWindow(handle, DWORD(MONITOR_DEFAULTTONEAREST))) else { return }
        let scale = WindowsDisplayScale.of(handle)
        presenter.preferredMinimumWidth = Int32(min(Int((minimum.width * scale).rounded()), area.width))
        presenter.preferredMinimumHeight = Int32(min(Int((minimum.height * scale).rounded()), area.height))
    }

    private func followScale() {
        guard !followsScale, let content = window.content as? FrameworkElement else { return }
        followsScale = true
        Self.followScale(of: content) { [weak self] in self?.applyMinimum() }
    }

    private func followMoves() {
        guard !followsMoves, let frame = WindowsHeldTitleBar.follow(window.appWindow.id.value) else { return }
        followsMoves = true
        frame.onMove = { [weak self] in self?.saveOnceSettled() }
    }

    private func saveOnceSettled() {
        movedAt = .now
        guard followsMoves, settling == nil else { return }
        settling = Task { [weak self] in
            while let left = self?.untilSettled {
                try? await Task.sleep(for: left)
                guard !Task.isCancelled else { return }
            }
            self?.settling = nil
            self?.save()
        }
    }

    private var untilSettled: Duration? {
        let left = movedAt + Self.settlingTime - .now
        return left > .zero ? left : nil
    }

    func end() {
        followsMoves = false
        settling?.cancel()
        settling = nil
    }

    private static func followScale(of content: FrameworkElement, _ apply: @escaping () -> Void) {
        let follow: (XamlRoot?) -> Void = { root in
            root?.changed.addHandler { _, _ in apply() }
        }
        if let root = content.xamlRoot {
            follow(root)
        } else {
            content.loaded.addHandler { sender, _ in follow((sender as? UIElement)?.xamlRoot) }
        }
    }

    func save() {
        guard let handle else { return }
        var placement = WINDOWPLACEMENT()
        placement.length = UINT(MemoryLayout<WINDOWPLACEMENT>.size)
        guard GetWindowPlacement(handle, &placement) else { return }
        let restoresMaximized = placement.flags & UINT(WPF_RESTORETOMAXIMIZED) != 0
        let isMaximized = placement.showCmd == UINT(SW_SHOWMAXIMIZED)
            || (placement.showCmd == UINT(SW_SHOWMINIMIZED) && restoresMaximized)
        var normal = placement.rcNormalPosition, offset = Self.workspaceOffset(), shown = RECT()
        if placement.showCmd == UINT(SW_SHOWNORMAL), GetWindowRect(handle, &shown),
           shown.right - shown.left == normal.right - normal.left, shown.bottom - shown.top == normal.bottom - normal.top {
            (normal, offset) = (shown, (0, 0))
        }
        let frame = DesktopWindowPlacement.Frame(
            x: Int(normal.left) + offset.x, y: Int(normal.top) + offset.y,
            width: Int(normal.right - normal.left), height: Int(normal.bottom - normal.top))
        let isOnItsScreen = Self.monitor(near: frame) == MonitorFromWindow(handle, DWORD(MONITOR_DEFAULTTONEAREST))
        let place = DesktopWindowPlacement(frame: frame, isMaximized: isMaximized, countsPixels: true,
                                           scale: isOnItsScreen ? scale : nil)
        let kept = keepsPosition ? place : place.inPoints(scale: scale)
        guard kept != DesktopWindowPlacement.saved(key) else { return }
        kept.save(key)
        QAEventLog.shared.write("window placement kept: \(place.frame.width)x\(place.frame.height)")
    }

    private static func monitor(near frame: DesktopWindowPlacement.Frame) -> HMONITOR? {
        var rect = RECT(left: LONG(frame.x), top: LONG(frame.y), right: LONG(frame.x + frame.width),
                        bottom: LONG(frame.y + frame.height))
        return MonitorFromRect(&rect, DWORD(MONITOR_DEFAULTTONEAREST))
    }

    static func place(_ window: Window, size: (width: Double, height: Double), minimum: (width: Double, height: Double),
                      over source: UInt64) {
        let handle = HWND(bitPattern: UInt(source)) ?? HWND(bitPattern: UInt(window.appWindow.id.value))
        guard let handle, let area = workArea(of: MonitorFromWindow(handle, DWORD(MONITOR_DEFAULTTONEAREST))) else { return }
        var rect = RECT()
        let isShown = source != 0 && GetWindowRect(handle, &rect)
        let anchor = isShown ? DesktopWindowPlacement.Frame(x: Int(rect.left), y: Int(rect.top), width: Int(rect.right - rect.left),
                                                            height: Int(rect.bottom - rect.top)) : nil
        let scale = WindowsDisplayScale.of(handle)
        func pixels(_ length: Double) -> Int { Int((length * scale).rounded()) }
        let frame = DesktopWindowPlacement.over(anchor, width: pixels(size.width), height: pixels(size.height),
                                                offset: pixels(40), in: area)
        let own = HWND(bitPattern: UInt(window.appWindow.id.value)), presenter = try? OverlappedPresenter.create()
        if let presenter { try? window.appWindow.setPresenter(presenter) }
        move(window, own, to: frame)
        guard let presenter else { return }
        limit(presenter, of: own, to: minimum)
        if let content = window.content as? FrameworkElement {
            followScale(of: content) { limit(presenter, of: own, to: minimum) }
        }
    }

    private static func move(_ window: Window, _ handle: HWND?, to frame: DesktopWindowPlacement.Frame) {
        let place = RectInt32(x: Int32(frame.x), y: Int32(frame.y), width: Int32(frame.width), height: Int32(frame.height))
        let scale = WindowsDisplayScale.of(handle)
        try? window.appWindow.moveAndResize(place)
        if WindowsDisplayScale.of(handle) != scale { try? window.appWindow.moveAndResize(place) }
    }

    private static func workArea(of monitor: HMONITOR?) -> DesktopWindowPlacement.Frame? {
        guard let work = monitorInfo(monitor)?.rcWork else { return nil }
        return .init(x: Int(work.left), y: Int(work.top), width: Int(work.right - work.left),
                     height: Int(work.bottom - work.top))
    }

    private static func workspaceOffset() -> (x: Int, y: Int) {
        let primary = MonitorFromPoint(POINT(x: 0, y: 0), DWORD(MONITOR_DEFAULTTOPRIMARY))
        guard let info = monitorInfo(primary) else { return (0, 0) }
        return (Int(info.rcWork.left - info.rcMonitor.left), Int(info.rcWork.top - info.rcMonitor.top))
    }

    private static func monitorInfo(_ monitor: HMONITOR?) -> MONITORINFO? {
        guard let monitor else { return nil }
        var info = MONITORINFO()
        info.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
        guard GetMonitorInfoW(monitor, &info) else { return nil }
        return info
    }
}
