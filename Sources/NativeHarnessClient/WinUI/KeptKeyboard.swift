import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
struct KeptKeyboard {
    private let control: WinUI.Control
    private let key: String?
    private let earlier: [String]
    private let state: FocusState
    private let wasInSight: Bool

    init?(in part: UIElement?) {
        let controls = Self.controls(in: part)
        guard let index = controls.firstIndex(where: { $0.focusState != .unfocused }) else { return nil }
        let keys = controls.map(Self.key)
        let single = Self.single(keys)
        control = controls[index]
        key = single.contains(keys[index]) ? keys[index] : nil
        earlier = keys[..<index].reversed().filter(single.contains)
        state = controls[index].focusState
        wasInSight = Self.isInSight(controls[index])
    }

    static func keep(in part: UIElement?, or fallback: @autoclosure () -> WinUI.Control? = nil, _ change: () -> Void) {
        let kept = KeptKeyboard(in: part)
        change()
        guard let kept, !kept.stays(in: part) else { return }
        kept.restore(in: part, or: fallback())
    }

    static func show(_ part: UIElement, when isShown: Bool, or next: WinUI.Control?) {
        if !isShown { handOn(from: part, to: next) }
        let visibility: Visibility = isShown ? .visible : .collapsed
        if part.visibility != visibility { part.visibility = visibility }
    }

    var isByPointer: Bool { state == .pointer }

    func stays(in part: UIElement?) -> Bool {
        Self.controls(in: part).first { $0.focusState != .unfocused }.map { $0 == control } ?? false
    }

    @discardableResult
    func restore(in part: UIElement?, or fallback: WinUI.Control? = nil) -> Bool {
        guard !returns(to: part) else { return true }
        let next = fallback ?? earlier.lazy.compactMap(Self.enabled(in: part)).first
        guard let next else { return false }
        try? next.updateLayout()
        guard !wasInSight else { return WindowKeyboard.give(state, to: next) }
        var isGiven = false
        next.holdStill { isGiven = WindowKeyboard.give(state, to: next) }
        return isGiven
    }

    func returns(to part: UIElement?) -> Bool {
        guard let control = key.flatMap(Self.enabled(in: part)) else { return false }
        try? control.updateLayout()
        if WindowKeyboard.waits(for: control, { _ = returns(to: part) }) { return true }
        guard !wasInSight else { return (try? control.focus(state)) == true }
        var isGiven = false
        control.holdStill { isGiven = (try? control.focus(state)) == true }
        return isGiven
    }

    private static func isInSight(_ control: WinUI.Control) -> Bool {
        var above = try? VisualTreeHelper.getParent(control)
        while let part = above {
            if let scroller = part as? ScrollViewer {
                guard let top = try? control.transformToVisual(scroller)?.transformPoint(Point(x: 0, y: 0)).y else { return true }
                return Double(top) + control.actualHeight > 0 && Double(top) < scroller.actualHeight
            }
            above = try? VisualTreeHelper.getParent(part)
        }
        return true
    }

    private static func enabled(in part: UIElement?) -> (String) -> WinUI.Control? {
        let controls = Self.controls(in: part).filter(\.isEnabled), keys = controls.map(Self.key)
        let single = Self.single(keys)
        return { key in single.contains(key) ? keys.firstIndex(of: key).map { controls[$0] } : nil }
    }

    static func id(_ control: WinUI.Control) -> String {
        (try? AutomationProperties.getAutomationId(control)) ?? ""
    }

    static func handOn(from part: UIElement?, to next: WinUI.Control?) {
        guard let next, let held = controls(in: part).first(where: { $0.focusState != .unfocused }) else { return }
        try? next.updateLayout()
        WindowKeyboard.give(held.focusState, to: next)
    }

    static func pressed(_ sender: Any?) -> Bool {
        let state = (sender as? WinUI.Control)?.focusState
        return state == .keyboard || state == .programmatic
    }

    static func name(_ control: WinUI.Control, _ key: String) {
        try? AutomationProperties.setAutomationId(control, key)
    }

    static func single(_ keys: [String]) -> Set<String> {
        Set(Dictionary(keys.map { ($0, 1) }, uniquingKeysWith: +).filter { !$0.key.isEmpty && $0.value == 1 }.keys)
    }

    private static func key(_ control: WinUI.Control) -> String {
        let id = Self.id(control)
        return id.isEmpty ? (try? AutomationProperties.getName(control)) ?? "" : id
    }

    static func controls(in element: UIElement?) -> [WinUI.Control] {
        guard let element, element.visibility == .visible else { return [] }
        if let scroller = element as? ScrollViewer { return controls(in: scroller.content as? UIElement) }
        if let control = element as? WinUI.Control { return [control] }
        if let frame = element as? Border { return controls(in: frame.child) }
        guard let panel = element as? WinUI.Panel else { return [] }
        return (0..<panel.children.size).flatMap { controls(in: panel.children.getAt($0)) }
    }
}
