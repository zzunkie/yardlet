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

    private static func firstControl(in panel: WinUI.Panel) -> WinUI.Control? {
        for index in 0..<panel.children.size {
            let child = panel.children.getAt(index)
            if let control = child as? WinUI.Control {
                if control.isEnabled, control.isTabStop, control.visibility == .visible { return control }
            } else if let inner = child as? WinUI.Panel, inner.visibility == .visible, let control = firstControl(in: inner) {
                return control
            }
        }
        return nil
    }
}
