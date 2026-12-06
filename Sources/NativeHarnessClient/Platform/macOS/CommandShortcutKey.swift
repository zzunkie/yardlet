import AppKit

extension NSEvent {
    var commandShortcutKey: String? {
        guard type == .keyDown || type == .keyUp else { return nil }
        if let key = characters(byApplyingModifiers: .command), !key.isEmpty { return key.lowercased() }
        return charactersIgnoringModifiers?.lowercased()
    }
}
