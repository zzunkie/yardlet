import SwiftUI

enum ShortcutHelp {
    static func text(_ title: String, _ shortcut: KeyboardShortcut?) -> String {
        text(title, shortcut.map { [$0] } ?? [])
    }

    static func text(_ title: String, _ shortcuts: [KeyboardShortcut]) -> String {
        guard !shortcuts.isEmpty else { return title }
        return "\(title) (\(shortcuts.map(\.displayText).joined(separator: ", ")))"
    }
}

extension KeyboardShortcut {
    var displayText: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + Self.keyText(key.character)
    }

    private static func keyText(_ key: Character) -> String {
        switch key {
        case "\t", "\u{19}": "⇥"
        case "\r": "↩"
        case "\u{1B}": "⎋"
        case "\u{08}", "\u{7F}": "⌫"
        case "\u{F728}": "⌦"
        case "\u{F729}": "↖"
        case "\u{F72B}": "↘"
        case "\u{F72C}": "⇞"
        case "\u{F72D}": "⇟"
        case " ": "Space"
        case "\u{F700}": "↑"
        case "\u{F701}": "↓"
        case "\u{F702}": "←"
        case "\u{F703}": "→"
        default:
            if let scalar = key.unicodeScalars.first, (0xF704...0xF726).contains(scalar.value) {
                "F\(scalar.value - 0xF703)"
            } else { String(key).uppercased() }
        }
    }
}
