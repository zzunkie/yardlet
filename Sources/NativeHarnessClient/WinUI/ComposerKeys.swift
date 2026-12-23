import Foundation
import Observation
import UWP
import WinSDK
import WinUI

enum ComposerReturnKey: Equatable {
    case send
    case alternate
    case newline

    init?(control: Bool, shift: Bool, alt: Bool, keys: SendShortcut, draft: String) {
        switch (control, shift, alt) {
        case (false, false, false): self = keys.returnSends(draft) ? .send : .newline
        case (true, false, false): self = keys == .return ? .alternate : .send
        case (true, true, false) where keys != .return: self = .alternate
        case (false, true, false): self = .newline
        default: return nil
        }
    }

    static func allowSymbol(_ keys: SendShortcut) -> String {
        keys == .commandReturn ? keys.sendSymbol : SendShortcut.return.sendSymbol
    }
}

@MainActor
@Observable
final class ComposerSendKeys {
    struct Choice: Equatable {
        var keys: SendShortcut
        var followUp: FollowUpMode

        static func current(in defaults: UserDefaults = .yardlet) -> Self {
            Self(keys: .current(in: defaults), followUp: .current(in: defaults))
        }
    }

    static let shared = ComposerSendKeys()

    private(set) var choice = Choice.current()
    @ObservationIgnored private var changes: (any NSObjectProtocol)?

    private init() {
        changes = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: UserDefaults.yardlet, queue: nil
        ) { _ in
            Task { @MainActor in ComposerSendKeys.shared.read() }
        }
    }

    private func read() {
        let now = Choice.current()
        if now != choice { choice = now }
    }
}

@MainActor
enum ComposerKeys {
    static let maximumHeight: Double = 200

    static func prepare(_ field: TextBox, list: (@MainActor (ComposerListKey) -> Bool)? = nil,
                        send: @escaping @MainActor () -> Void,
                        alternate: (@MainActor () -> Bool)? = nil, escape: (@MainActor () -> Bool)? = nil) {
        field.textWrapping = .wrap
        field.acceptsReturn = true
        if field.maxHeight == .infinity { field.maxHeight = maximumHeight }
        field.previewKeyDown.addHandler { sender, args in
            guard let args, let field = sender as? TextBox else { return }
            if let list, !isDown(VK_SHIFT), let key = ComposerListKey(args.key), list(key) {
                args.handled = true
                return
            }
            switch args.key {
            case .enter:
                switch ComposerReturnKey(control: isDown(VK_CONTROL), shift: isDown(VK_SHIFT), alt: isDown(VK_MENU),
                                         keys: ComposerSendKeys.shared.choice.keys, draft: field.text) {
                case .send:
                    args.handled = true
                    send()
                case .alternate:
                    args.handled = true
                    if alternate?() != true { send() }
                case .newline, nil:
                    return
                }
            case .escape:
                if let escape, escape() { args.handled = true }
            default:
                return
            }
        }
    }

    static func tell(_ field: TextBox, _ hint: String) {
        try? AutomationProperties.setHelpText(field, hint)
    }

    static func tell(_ field: TextBox, sending words: String, with keys: SendShortcut) {
        tell(field, L10n.format(words, keys.sendKeyName))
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
