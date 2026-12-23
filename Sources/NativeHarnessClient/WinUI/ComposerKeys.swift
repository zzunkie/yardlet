import Foundation
import UWP
import WinSDK
import WinUI

@MainActor
enum ComposerKeys {
    static let maximumHeight: Double = 200

    static func prepare(_ field: TextBox, list: (@MainActor (ComposerListKey) -> Bool)? = nil,
                        send: @escaping @MainActor () -> Void,
                        alternate: (@MainActor () -> Bool)? = nil, escape: (@MainActor () -> Bool)? = nil) {
        field.textWrapping = .wrap
        field.acceptsReturn = true
        if field.maxHeight == .infinity { field.maxHeight = maximumHeight }
        field.previewKeyDown.addHandler { _, args in
            guard let args else { return }
            if let list, !isDown(VK_SHIFT), let key = ComposerListKey(args.key), list(key) {
                args.handled = true
                return
            }
            switch args.key {
            case .enter where isDown(VK_SHIFT):
                return
            case .enter where isDown(VK_CONTROL):
                guard let alternate, alternate() else { return }
                args.handled = true
            case .enter:
                args.handled = true
                send()
            case .escape:
                if let escape, escape() { args.handled = true }
            default:
                return
            }
        }
    }

    static func sendButton(_ title: String, action: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        button.content = title
        button.verticalAlignment = .bottom
        button.isEnabled = false
        try? AutomationProperties.setName(button, title)
        button.click.addHandler { _, _ in action() }
        return button
    }

    static func canSend(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static var isControlDown: Bool { isDown(VK_CONTROL) }
    static var isShiftDown: Bool { isDown(VK_SHIFT) }
    static var isAltDown: Bool { isDown(VK_MENU) }

    private static func isDown(_ key: Int32) -> Bool {
        GetKeyState(key) < 0
    }
}
