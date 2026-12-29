import UWP
import WinUI

@MainActor
enum ListKeys {
    static func move(in list: StackPanel, from search: TextBox? = nil) {
        list.xyFocusKeyboardNavigation = .enabled
        search?.keyDown.addHandler { _, args in
            guard let args, args.key == .down, let first = firstControl(in: list) else { return }
            args.handled = (try? first.focus(.keyboard)) == true
        }
    }

    static func moveToNearest(in view: UIElement) {
        view.xyFocusKeyboardNavigation = .enabled
        view.xyFocusUpNavigationStrategy = .rectilinearDistance
        view.xyFocusDownNavigationStrategy = .rectilinearDistance
        view.xyFocusLeftNavigationStrategy = .rectilinearDistance
        view.xyFocusRightNavigationStrategy = .rectilinearDistance
    }

    static func firstControl(in element: UIElement?) -> WinUI.Control? {
        guard let element, element.visibility == .visible, !(element is ProgressRing) else { return nil }
        if let control = element as? WinUI.Control { return control.isEnabled && control.isTabStop ? control : nil }
        if let frame = element as? Border { return firstControl(in: frame.child) }
        guard let panel = element as? WinUI.Panel else { return nil }
        for index in 0..<panel.children.size {
            if let control = firstControl(in: panel.children.getAt(index)) { return control }
        }
        return nil
    }
}

@MainActor
final class ListArrival {
    private let list: StackPanel
    private var isAwaited = false
    private var isOpen = false
    private var isLoaded = false
    private var place: UInt32?

    init(of list: StackPanel, in content: FrameworkElement) {
        self.list = list
        content.gotFocus.addHandler { [weak self] _, args in
            if (args?.originalSource as? WinUI.Control)?.focusState == .pointer { self?.isAwaited = false }
        }
        content.previewKeyDown.addHandler { [weak self] _, _ in self?.isAwaited = false }
        list.loaded.addHandler { [weak self] _, _ in self?.takeKeyboard() }
    }

    func start(in dialog: ContentDialog) {
        isAwaited = true
        isOpen = false
        isLoaded = false
        place = nil
        dialog.opened.addHandler { [weak self] _, _ in
            self?.isOpen = true
            self?.takeKeyboard()
        }
    }

    func startAgain() {
        if heldPlace != nil { isAwaited = true }
        isLoaded = false
        place = nil
    }

    func startInPlace() {
        place = heldPlace
        isAwaited = place != nil
        isLoaded = false
    }

    func finish() {
        isLoaded = true
        takeKeyboard()
    }

    private var heldPlace: UInt32? {
        (0..<list.children.size).first { index in
            guard let row = list.children.getAt(index) as? WinUI.Control else { return false }
            return row.focusState != .unfocused
        }
    }

    private func takeKeyboard() {
        guard isAwaited, isOpen, isLoaded,
              WindowKeyboard.mayMove(in: list, later: { [weak self] in self?.takeKeyboard() }) else { return }
        let held = place.flatMap { $0 < list.children.size ? ListKeys.firstControl(in: list.children.getAt($0)) : nil }
        guard let row = held ?? ListKeys.firstControl(in: list) else { return }
        try? list.updateLayout()
        guard (try? row.focus(.programmatic)) == true else { return }
        isAwaited = false
        try? row.startBringIntoView()
    }
}
