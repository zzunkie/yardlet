import Foundation
import UWP
import WinSDK
import WinUI

extension ComposerMarkdown {
    static func mark(for chord: WindowsKeyChord, table: WindowsShortcutTable = .standard) -> InlineMark? {
        let mark: InlineMark? = switch chord {
        case WindowsKeyChord.letter("B"): .bold
        case WindowsKeyChord.letter("I"): .italic
        case WindowsKeyChord.letter("E"): .code
        default: nil
        }
        guard let mark, ![WindowsShortcut.Scope.window, .composer].contains(where: { scope in
            table.commands(for: chord, in: scope).contains(where: table.isCustomized)
        }) else { return nil }
        return mark
    }

    static func newline(typedIn text: String, caret: Int) -> Edit? {
        let string = text as NSString
        guard caret > 0, caret <= string.length, string.character(at: caret - 1) == 0x0D else { return nil }
        let before = string.replacingCharacters(in: NSRange(location: caret - 1, length: 1), with: "")
        guard var edit = newline(in: before, selection: NSRange(location: caret - 1, length: 0)) else { return nil }
        edit.range.length += 1
        return edit
    }
}

@MainActor
final class ComposerMarkdownKeys {
    private static weak var typing: ComposerMarkdownKeys?

    private let isOn: @MainActor () -> Bool
    private(set) var isComposing = false
    private var continuesTypedLine = false

    init(isOn: @escaping @MainActor () -> Bool) {
        self.isOn = isOn
    }

    static func keeps(_ chord: WindowsKeyChord) -> Bool {
        guard let typing, ComposerMarkdown.mark(for: chord, table: WindowsShortcutPreferences.shared.table) != nil else {
            return false
        }
        return typing.isOn()
    }

    func follow(_ field: TextBox) {
        field.gotFocus.addHandler { [weak self] _, _ in Self.typing = self }
        field.lostFocus.addHandler { [weak self] _, _ in
            guard let self else { return }
            if Self.typing === self { Self.typing = nil }
            self.isComposing = false
        }
        field.textCompositionStarted.addHandler { [weak self] _, _ in self?.isComposing = true }
        field.textCompositionEnded.addHandler { [weak self] _, _ in self?.isComposing = false }
        field.textChanged.addHandler { [weak self] sender, _ in
            guard let self, self.continuesTypedLine, !self.isComposing, let field = sender as? TextBox else { return }
            self.continueTypedLine(in: field)
        }
    }

    func keyPressed() {
        continuesTypedLine = false
    }

    func take(_ chord: WindowsKeyChord, in field: TextBox) -> Bool {
        if let mark = ComposerMarkdown.mark(for: chord, table: WindowsShortcutPreferences.shared.table) {
            guard isOn() else { return false }
            if !isComposing, !field.isReadOnly {
                perform(ComposerMarkdown.toggle(mark, in: field.text, selection: Self.selection(of: field)), in: field)
            }
            return true
        }
        guard !chord.control, !chord.alt, chord.key == WindowsKeyChord.tab || chord.key == VK_BACK,
              !isComposing, !field.isReadOnly, isOn() else { return false }
        let selection = Self.selection(of: field)
        if chord.key == WindowsKeyChord.tab {
            return perform(ComposerMarkdown.indent(in: field.text, selection: selection, outdent: chord.shift), in: field)
        }
        guard selection.length == 0, selection.location > 0 else { return false }
        return perform(ComposerMarkdown.deleteBackward(in: field.text, selection: selection), in: field)
    }

    func takeNewline(in field: TextBox) -> Bool {
        guard isOn(), !field.isReadOnly else { return false }
        guard !isComposing else {
            continuesTypedLine = true
            return false
        }
        return perform(ComposerMarkdown.newline(in: field.text, selection: Self.selection(of: field)), in: field)
    }

    private func continueTypedLine(in field: TextBox) {
        guard field.selectionLength == 0,
              let edit = ComposerMarkdown.newline(typedIn: field.text, caret: Int(field.selectionStart)) else { return }
        continuesTypedLine = false
        perform(edit, in: field)
    }

    private static func selection(of field: TextBox) -> NSRange {
        NSRange(location: Int(field.selectionStart), length: Int(field.selectionLength))
    }

    @discardableResult
    private func perform(_ edit: ComposerMarkdown.Edit?, in field: TextBox) -> Bool {
        guard let edit else { return false }
        try? field.select(Int32(edit.range.location), Int32(edit.range.length))
        field.selectedText = edit.replacement.replacingOccurrences(of: "\n", with: "\r")
        try? field.select(Int32(edit.selection.location), Int32(edit.selection.length))
        return true
    }
}
