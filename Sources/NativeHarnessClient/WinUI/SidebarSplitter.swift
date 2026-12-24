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
    private var isDragging = false
    private(set) var isShown = true
    var isAvailable = true {
        didSet { apply() }
    }

    init(root: Grid, sidebar: FrameworkElement, content: FrameworkElement, chrome: WindowChrome) {
        self.root = root
        self.sidebar = sidebar
        self.chrome = chrome
        SidebarStyle.columns(root, [SidebarStyle.auto, SidebarStyle.star])
        sidebar.width = DesktopSidebarWidth.saved()
        root.children.append(sidebar)
        try? Grid.setColumn(content, 1)
        root.children.append(content)

        line.width = 1
        line.horizontalAlignment = .left
        line.background = SidebarStyle.clear
        grip.width = 6
        grip.margin = Thickness(left: 0, top: WindowChrome.titleBarHeight, right: 0, bottom: 0)
        grip.horizontalAlignment = .left
        grip.background = SidebarStyle.clear
        grip.child = line
        try? AutomationProperties.setName(grip, L10n.string("Resize sidebar"))
        try? Grid.setColumn(grip, 1)
        root.children.append(grip)
        handlePointer()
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
        let visible = isAvailable && isShown
        sidebar.visibility = visible ? .visible : .collapsed
        grip.visibility = visible ? .visible : .collapsed
        chrome.follow(sidebarWidth: sidebar.width, isShown: visible, isOffered: isAvailable)
    }

    private func handlePointer() {
        grip.pointerEntered.addHandler { [weak self] _, _ in
            self?.line.background = WindowsTheme.strongSeparator.brush
            Self.showResizeCursor(.horizontal)
        }
        grip.pointerExited.addHandler { [weak self] _, _ in
            guard let self, !self.isDragging else { return }
            self.line.background = SidebarStyle.clear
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
            self.sidebar.width = DesktopSidebarWidth.clamped(Double(point.position.x))
            self.chrome.follow(sidebarWidth: self.sidebar.width, isShown: true)
            args.handled = true
        }
        grip.pointerReleased.addHandler { [weak self] _, args in
            guard let self, let args, self.isDragging else { return }
            _ = try? self.grip.releasePointerCapture(args.pointer)
            self.finishDragging()
            args.handled = true
        }
        grip.pointerCaptureLost.addHandler { [weak self] _, _ in self?.finishDragging() }
    }

    private func finishDragging() {
        guard isDragging else { return }
        isDragging = false
        line.background = SidebarStyle.clear
        DesktopSidebarWidth.save(sidebar.width)
    }

    static func showResizeCursor(_ axis: SplitAxis) {
        _ = SetCursor(LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: axis == .horizontal ? 32644 : 32645)))
    }
}
