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

    private static func firstControl(in element: UIElement?) -> WinUI.Control? {
        guard let element, element.visibility == .visible else { return nil }
        if let control = element as? WinUI.Control { return control.isEnabled && control.isTabStop ? control : nil }
        if let frame = element as? Border { return firstControl(in: frame.child) }
        guard let panel = element as? WinUI.Panel else { return nil }
        for index in 0..<panel.children.size {
            if let control = firstControl(in: panel.children.getAt(index)) { return control }
        }
        return nil
    }
}
