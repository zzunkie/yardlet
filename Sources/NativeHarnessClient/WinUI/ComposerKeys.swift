import Foundation
import Observation
import UWP
import WinSDK
import WinUI

enum ComposerReturnKey: Equatable {
    case send
    case alternate
    case newline

    init?(control: Bool, shift: Bool, alt: Bool, keys: SendShortcut, draft: @autoclosure () -> String) {
        switch (control, shift, alt) {
        case (false, false, false): self = keys.returnSends(draft()) ? .send : .newline
        case (true, false, false): self = keys == .return ? .alternate : .send
        case (true, true, false) where keys != .return: self = .alternate
        case (false, true, false): self = .newline
        default: return nil
        }
    }

    private var command: WindowsShortcut {
        switch self {
        case .send: .composerSend
        case .alternate: .composerAlternate
        case .newline: .composerNewline
        }
    }

    static func resolve(_ chord: WindowsKeyChord, keys: SendShortcut, draft: @autoclosure () -> String,
                        table: WindowsShortcutTable = .standard) -> Self? {
        for action in [Self.send, .alternate, .newline]
        where table.isCustomized(action.command) && table.chords(for: action.command).contains(chord) { return action }
        guard chord.key == WindowsKeyChord.enter,
              let action = Self(control: chord.control, shift: chord.shift, alt: chord.alt, keys: keys, draft: draft()),
              !table.isCustomized(action.command) else { return nil }
        return action
    }

    func skips(_ chord: WindowsKeyChord, isHeld: Bool) -> Bool {
        isHeld && self != .newline && chord.key != WindowsKeyChord.enter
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
        var symbols: [String]
        var suggests: Bool

        static func current(in defaults: UserDefaults = .yardlet) -> Self {
            let keys = SendShortcut.current(in: defaults)
            return Self(keys: keys, followUp: .current(in: defaults), symbols: [keys.sendSymbol, keys.alternateSymbol],
                        suggests: NextMessageSuggestionPreference.isOn(in: defaults))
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

struct CarriedKeyPress {
    private var isOn = false
    private var place = NewPlace()

    mutating func fieldTookKeyboard(whileDown isDown: Bool, afterEnter: Bool = false, at time: ContinuousClock.Instant = .now) {
        isOn = isDown
        place = NewPlace(appeared: afterEnter ? time : nil)
    }

    mutating func didAct() { isOn = true }

    mutating func wasReleased() { isOn = false }

    mutating func ignores(isHeld: Bool, answers: Bool, at time: ContinuousClock.Instant = .now,
                          within pause: Duration = .zero) -> Bool {
        if !answers { place.wasUsed() }
        if !isHeld { isOn = !place.takes(at: time, within: pause) }
        return isOn && answers
    }
}

@MainActor
enum ComposerKeys {
    static let maximumHeight: Double = 200
    typealias Lists = @MainActor (_ key: ComposerListKey, _ otherwise: @escaping @MainActor () -> Void) -> Bool

    static func prepare(_ field: TextBox, isMarkdown: @escaping @MainActor () -> Bool = { true },
                        list: Lists? = nil,
                        suggestion: (@MainActor () -> Bool)? = nil,
                        send: @escaping @MainActor () -> Void,
                        alternate: (@MainActor () -> Bool)? = nil, escape: (@MainActor () -> Bool)? = nil,
                        tab: (@MainActor () -> Bool)? = nil) {
        field.textWrapping = .wrap
        field.acceptsReturn = true
        HeldKeys.repeats(in: field)
        if field.maxHeight == .infinity { field.maxHeight = maximumHeight }
        let markdown = ComposerMarkdownKeys(isOn: isMarkdown)
        markdown.follow(field)
        func answer(_ action: ComposerReturnKey?, in field: TextBox) {
            switch action {
            case .send: send()
            case .alternate: if alternate?() != true { send() }
            case .newline: if !markdown.takeNewline(in: field) { insertLine(in: field) }
            case nil: break
            }
        }
        func action(for key: VirtualKey, in field: TextBox) -> ComposerReturnKey? {
            TaskKeys.chord(key).flatMap {
                ComposerReturnKey.resolve($0, keys: ComposerSendKeys.shared.choice.keys, draft: field.text,
                                          table: WindowsShortcutPreferences.shared.table)
            }
        }
        var carried = CarriedKeyPress()
        field.gotFocus.addHandler { _, _ in
            carried.fieldTookKeyboard(whileDown: isDown(VK_RETURN) || isDown(VK_ESCAPE),
                                      afterEnter: WindowKeyboard.justTook(VK_RETURN))
        }
        field.previewKeyUp.addHandler { _, args in
            if args?.key == .enter || args?.key == .escape { carried.wasReleased() }
        }
        field.previewKeyDown.addHandler { sender, args in
            guard let args, let field = sender as? TextBox else { return }
            if carried.ignores(isHeld: args.keyStatus.wasKeyDown, answers: args.key == .enter || args.key == .escape,
                               within: PressOnce.pause) {
                args.handled = true
                return
            }
            markdown.keyPressed()
            if let list, let key = ComposerListKey.pressed(args.key, in: .composer) {
                let pressed = key == .choose ? action(for: args.key, in: field) : nil
                if list(key, { answer(pressed, in: field) }) {
                    args.handled = true
                    carried.didAct()
                    return
                }
            }
            if args.key == .escape {
                if let escape, escape() { args.handled = true }
                carried.didAct()
                return
            }
            guard let press = TaskKeys.terminalPress(args.key.rawValue) else { return }
            let chord = WindowsKeyChord(press)
            let action = ComposerReturnKey.resolve(chord, keys: ComposerSendKeys.shared.choice.keys, draft: field.text,
                                                   table: WindowsShortcutPreferences.shared.table)
            if action?.skips(chord, isHeld: args.keyStatus.wasKeyDown) == true {
                args.handled = true
                return
            }
            switch action {
            case .send:
                args.handled = true
                send()
                carried.didAct()
            case .alternate:
                args.handled = true
                if alternate?() != true { send() }
                carried.didAct()
            case .newline:
                if markdown.takeNewline(in: field) {
                    args.handled = true
                    return
                }
                guard chord.key != WindowsKeyChord.enter || chord.control || chord.alt else { return }
                args.handled = true
                insertLine(in: field)
            case nil:
                let takes = suggestion != nil && ComposerSuggestionKey.takes(
                    chord, text: field.text, isHeld: args.keyStatus.wasKeyDown, isComposing: markdown.isComposing,
                    table: WindowsShortcutPreferences.shared.table)
                if (takes && suggestion?() == true) || markdown.take(chord, in: field) {
                    args.handled = true
                } else if chord == WindowsKeyChord(WindowsKeyChord.tab), !args.keyStatus.wasKeyDown, !markdown.isComposing,
                          tab?() == true {
                    args.handled = true
                }
            }
        }
    }

    static func tell(_ field: TextBox, _ hint: String) {
        try? AutomationProperties.setHelpText(field, hint)
    }

    static func tell(_ field: TextBox, sending words: String, with keys: SendShortcut) {
        tell(field, hint(sending: words, with: keys))
    }

    static func hint(sending words: String, with keys: SendShortcut) -> String {
        keys.sendKeyName.isEmpty ? "" : L10n.format(words, keys.sendKeyName)
    }

    private static func insertLine(in field: TextBox) {
        let start = field.selectionStart
        field.selectedText = "\r"
        field.selectionStart = start + 1
        field.selectionLength = 0
    }

    nonisolated static func answersRequest(text: String, draft: CodexComposerDraft) -> Bool {
        text.isEmpty && draft.isEmpty
    }

    static func canSend(_ text: String) -> Bool {
        text.hasWords
    }

    static var isControlDown: Bool { isDown(VK_CONTROL) }
    static var isShiftDown: Bool { isDown(VK_SHIFT) }
    static var isAltDown: Bool { isDown(VK_MENU) }

    private static func isDown(_ key: Int32) -> Bool {
        GetKeyState(key) < 0
    }
}
