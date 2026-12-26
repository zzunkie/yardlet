import UWP
import WinUI

@MainActor
struct KeptKeyboard {
    private let key: String?
    private let earlier: [String]
    private let state: FocusState

    init?(in part: UIElement?) {
        let controls = Self.controls(in: part)
        guard let index = controls.firstIndex(where: { $0.focusState != .unfocused }) else { return nil }
        let keys = controls.map(Self.key)
        let single = Self.single(keys)
        key = single.contains(keys[index]) ? keys[index] : nil
        earlier = keys[..<index].reversed().filter(single.contains)
        state = controls[index].focusState
    }

    func restore(in part: UIElement?, or fallback: WinUI.Control? = nil) {
        let controls = Self.controls(in: part).filter(\.isEnabled)
        let keys = controls.map(Self.key)
        let single = Self.single(keys)
        func control(_ key: String) -> WinUI.Control? {
            single.contains(key) ? keys.firstIndex(of: key).map { controls[$0] } : nil
        }
        let next = fallback ?? earlier.lazy.compactMap(control).first
        for control in [key.flatMap(control), next].compactMap({ $0 }) {
            try? control.updateLayout()
            if (try? control.focus(state)) == true { return }
        }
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
        let id = (try? AutomationProperties.getAutomationId(control)) ?? ""
        return id.isEmpty ? (try? AutomationProperties.getName(control)) ?? "" : id
    }

    private static func controls(in element: UIElement?) -> [WinUI.Control] {
        guard let element, element.visibility == .visible else { return [] }
        if let scroller = element as? ScrollViewer { return controls(in: scroller.content as? UIElement) }
        if let control = element as? WinUI.Control { return [control] }
        if let frame = element as? Border { return controls(in: frame.child) }
        guard let panel = element as? WinUI.Panel else { return [] }
        return (0..<panel.children.size).flatMap { controls(in: panel.children.getAt($0)) }
    }
}
