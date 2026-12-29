import Foundation
import UWP
import WinSDK
import WinUI

@MainActor
final class SidebarSplitter {
    private let root: Grid
    private let sidebar: FrameworkElement
    private let chrome: WindowChrome
    private let grip = Border()
    private let line = Border()
    private let slider = DividerSlider(.horizontal, name: L10n.string("Resize sidebar"), growsForward: true)
    private var hasKeyboard = false
    private var isDragging = false
    private var width = DesktopSidebarWidth.saved()
    private var sidebarHasKeyboard = false
    private(set) var isShown = true
    var onLeave: @MainActor () -> Void = {}
    var onApply: @MainActor () -> Void = {}
    var isAvailable = true {
        didSet { apply() }
    }

    init(root: Grid, sidebar: FrameworkElement, content: FrameworkElement, chrome: WindowChrome) {
        self.root = root
        self.sidebar = sidebar
        self.chrome = chrome
        SidebarStyle.columns(root, [SidebarStyle.auto, SidebarStyle.star])
        sidebar.width = width
        root.children.append(sidebar)
        sidebar.gotFocus.addHandler { [weak self] _, _ in self?.sidebarHasKeyboard = true }
        sidebar.lostFocus.addHandler { [weak self] _, _ in self?.sidebarHasKeyboard = false }
        try? Grid.setColumn(content, 1)
        root.children.append(content)

        line.width = 1
        line.horizontalAlignment = .left
        line.background = SidebarStyle.clear
        grip.width = 6
        grip.horizontalAlignment = .left
        grip.background = SidebarStyle.clear
        let parts = Grid()
        for part in [line, slider.view] as [FrameworkElement] { parts.children.append(part) }
        grip.child = parts
        slider.onMove = { [weak self] in self?.step(to: $0) }
        slider.onFocus = { [weak self] in
            self?.hasKeyboard = $0
            self?.drawLine()
        }
        followWidth()
        try? Grid.setColumn(grip, 1)
        root.children.append(grip)
        chrome.followHeight { [weak self] in self?.grip.margin = Thickness(left: 0, top: $0, right: 0, bottom: 0) }
        handlePointer()
        root.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
    }

    func toggle() {
        isShown.toggle()
        apply()
    }

    func show() {
        guard !isShown else { return }
        isShown = true
        apply()
    }

    private func apply() {
        let visible = isAvailable && isShown, leaves = !visible && (sidebarHasKeyboard || hasKeyboard)
        sidebar.visibility = visible ? .visible : .collapsed
        grip.visibility = visible ? .visible : .collapsed
        chrome.follow(sidebarWidth: sidebar.width, isShown: visible, isOffered: isAvailable)
        onApply()
        if leaves { onLeave() }
    }

    private func drawLine() {
        line.background = hasKeyboard ? WindowsTheme.accent.brush : SidebarStyle.clear
    }

    private func followWidth() {
        slider.follow(sidebar.width, in: DesktopSidebarWidth.minimum...DesktopSidebarWidth.maximum)
    }

    private func fit() {
        let next = DesktopSidebarWidth.fitting(width, windowWidth: root.actualWidth)
        guard next != sidebar.width else { return }
        sidebar.width = next
        apply()
        followWidth()
    }

    private func choose(_ next: Double) {
        width = DesktopSidebarWidth.clamped(next)
        fit()
    }

    private func step(to next: Double) {
        choose(next)
        DesktopSidebarWidth.save(width)
    }

    private func handlePointer() {
        grip.pointerEntered.addHandler { [weak self] _, _ in
            self?.line.background = WindowsTheme.strongSeparator.brush
            Self.showResizeCursor(.horizontal)
        }
        grip.pointerExited.addHandler { [weak self] _, _ in
            guard let self, !self.isDragging else { return }
            self.drawLine()
        }
        grip.pointerPressed.addHandler { [weak self] _, args in
            guard let self, let args, let point = try? args.getCurrentPoint(self.grip),
                  point.properties.isLeftButtonPressed else { return }
            self.isDragging = (try? self.grip.capturePointer(args.pointer)) ?? false
            args.handled = true
        }
        grip.pointerMoved.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            Self.showResizeCursor(.horizontal)
            guard self.isDragging, let point = try? args.getCurrentPoint(self.root) else { return }
            self.choose(Double(point.position.x))
            args.handled = true
        }
        grip.pointerReleased.addHandler { [weak self] _, args in
            guard let self, let args, self.isDragging else { return }
            _ = try? self.grip.releasePointerCapture(args.pointer)
            self.finishDragging()
            args.handled = true
        }
        grip.pointerCaptureLost.addHandler { [weak self] _, _ in self?.finishDragging() }
        grip.doubleTapped.addHandler { [weak self] _, args in
            guard let self else { return }
            args?.handled = true
            self.finishDragging()
            self.step(to: DesktopSidebarWidth.standard)
        }
    }

    private func finishDragging() {
        guard isDragging else { return }
        isDragging = false
        drawLine()
        DesktopSidebarWidth.save(width)
    }

    static func showResizeCursor(_ axis: SplitAxis) {
        _ = SetCursor(LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: axis == .horizontal ? 32644 : 32645)))
    }
}
