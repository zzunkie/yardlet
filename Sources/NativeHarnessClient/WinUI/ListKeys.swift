import Foundation
import UWP
import WindowsFoundation
import WinUI

@MainActor
enum ListKeys {
    static func move(in list: StackPanel, from search: TextBox? = nil) {
        moveRows(in: list)
        search?.keyDown.addHandler { _, args in
            guard let args, args.key == .down, let first = firstControl(in: list) else { return }
            args.handled = (try? first.focus(.keyboard)) == true
        }
    }

    static func moveRows(in list: StackPanel) {
        list.xyFocusKeyboardNavigation = .enabled
        list.keyDown.addHandler { sender, args in
            guard let args, !args.handled, args.key == .up || args.key == .down, let list = sender as? StackPanel,
                  let held = args.originalSource as? WinUI.Control, !(held is TextBox),
                  !ComposerKeys.isControlDown, !ComposerKeys.isShiftDown, !ComposerKeys.isAltDown else { return }
            args.handled = step(down: args.key == .down, in: list, from: held)
        }
    }

    private static func step(down: Bool, in list: StackPanel, from held: WinUI.Control) -> Bool {
        guard let start = place(of: held, in: list), let from = frame(of: held, in: list) else { return false }
        for index in down ? Array(start..<list.children.size) : Array((0...start).reversed()) {
            var found = controls(in: list.children.getAt(index)).compactMap { control in
                frame(of: control, in: list).map { (control: control, frame: $0) }
            }
            while let next = nearest(to: from, among: found.map(\.frame), down: down) {
                if (try? found.remove(at: next).control.focus(.keyboard)) == true { return true }
            }
        }
        return false
    }

    nonisolated static func nearest(to held: CGRect, among frames: [CGRect], down: Bool) -> Int? {
        func distance(_ frame: CGRect) -> Double { down ? frame.minY - held.maxY : held.minY - frame.maxY }
        let ahead = frames.indices.filter { frames[$0].height > 0 && distance(frames[$0]) > -1 }
        guard let closest = ahead.map({ distance(frames[$0]) }).min() else { return nil }
        return ahead.filter { distance(frames[$0]) < closest + held.height / 2 }
            .min { abs(frames[$0].midX - held.midX) < abs(frames[$1].midX - held.midX) }
    }

    private static func place(of held: WinUI.Control, in list: StackPanel) -> UInt32? {
        var element: FrameworkElement = held, index: UInt32 = 0
        while let parent = element.parent as? FrameworkElement {
            if parent == list { return list.children.indexOf(element, &index) ? index : nil }
            element = parent
        }
        return nil
    }

    private static func frame(of control: WinUI.Control, in list: StackPanel) -> CGRect? {
        guard let corner = try? control.transformToVisual(list)?.transformPoint(Point(x: 0, y: 0)) else { return nil }
        return CGRect(x: Double(corner.x), y: Double(corner.y), width: control.actualWidth, height: control.actualHeight)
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

    private static func controls(in element: UIElement?) -> [WinUI.Control] {
        guard let element, element.visibility == .visible, !(element is ProgressRing) else { return [] }
        if let control = element as? WinUI.Control { return control.isEnabled && control.isTabStop ? [control] : [] }
        if let frame = element as? Border { return controls(in: frame.child) }
        guard let panel = element as? WinUI.Panel else { return [] }
        return (0..<panel.children.size).flatMap { controls(in: panel.children.getAt($0)) }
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
