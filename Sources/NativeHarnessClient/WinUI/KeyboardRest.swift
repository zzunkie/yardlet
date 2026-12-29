import WinUI

@MainActor
enum KeyboardRest {
    static func prepare(_ part: FrameworkElement) {
        part.useSystemFocusVisuals = false
        part.lostFocus.addHandler { sender, _ in
            if let part = sender as? FrameworkElement, part.isTabStop, !has(part) { part.isTabStop = false }
        }
    }

    static func take(in part: FrameworkElement) {
        guard !WindowKeyboard.waits(for: part, { take(in: part) }) else { return }
        part.isTabStop = true
        _ = try? part.focus(.programmatic)
    }

    static func has(_ part: FrameworkElement) -> Bool { part.focusState != .unfocused }
}
