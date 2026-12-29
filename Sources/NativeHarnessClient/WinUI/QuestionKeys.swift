import Foundation
import UWP
import WinUI

@MainActor
enum NumberKeys {
    static let last = WindowsShortcut.numbers.upperBound

    static func number(_ args: KeyRoutedEventArgs, in scope: WindowsShortcut.Scope) -> Int? {
        TaskKeys.chord(args.key).flatMap { WindowsShortcutPreferences.shared.table.number($0, in: scope) }
    }
}

@MainActor
final class QuestionKeys {
    private var choices: [(control: Control, pick: @MainActor () -> Void)] = []
    private var place = NewPlace()

    var takesEnter: Bool { place.takesPress }

    func reset() {
        choices = []
    }

    private func add(_ control: Control, pick: @escaping @MainActor () -> Void) -> TextBlock? {
        choices.append((control, pick))
        guard choices.count <= NumberKeys.last else { return nil }
        let hint = ConversationStyle.text("\(choices.count)", size: ConversationStyle.captionSize, tone: .secondary,
                                          selectable: false, wraps: false)
        hint.verticalAlignment = .center
        try? AutomationProperties.setAccessibilityView(hint, .raw)
        return hint
    }

    func row(_ control: Control, pick: @escaping @MainActor () -> Void) -> FrameworkElement {
        let row = Grid()
        let column = ColumnDefinition()
        column.width = GridLength(value: 1, gridUnitType: .star)
        row.columnDefinitions.append(column)
        row.children.append(control)
        place(control, in: row, pick: pick)
        return row
    }

    func place(_ control: Control, in row: Grid, pick: @escaping @MainActor () -> Void) {
        guard let hint = add(control, pick: pick) else { return }
        let column = ColumnDefinition()
        column.width = GridLength(value: 0, gridUnitType: .auto)
        row.columnSpacing = 8
        row.columnDefinitions.append(column)
        try? Grid.setColumn(hint, Int32(row.columnDefinitions.size - 1))
        row.children.append(hint)
    }

    func listen(on form: UIElement, isStepped: Bool, move: @escaping @MainActor (_ offset: Int) -> Void,
                goOn: @escaping @MainActor () -> Void) {
        form.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            let isHeld = args.keyStatus.wasKeyDown
            if !isHeld, args.key != .enter { self.place.wasUsed() }
            let isTyping = args.originalSource is TextBox || args.originalSource is PasswordBox
            if !isTyping, let number = NumberKeys.number(args, in: .question) {
                guard self.choices.indices.contains(number - 1) else { return }
                args.handled = true
                if !isHeld { self.choices[number - 1].pick() }
                return
            }
            if isStepped, let offset = self.offset(args) {
                args.handled = true
                if !isHeld { move(offset) }
                return
            }
            guard !isTyping else { return }
            guard args.key == .enter, args.originalSource is RadioButton || args.originalSource is CheckBox,
                  !TaskKeys.isControlDown, !TaskKeys.isShiftDown, !TaskKeys.isAltDown else { return }
            args.handled = true
            if !isHeld, self.takesEnter { Task { @MainActor in goOn() } }
        }
    }

    private func offset(_ args: KeyRoutedEventArgs) -> Int? {
        guard args.key == .left || args.key == .right,
              !TaskKeys.isControlDown, !TaskKeys.isShiftDown, !TaskKeys.isAltDown else { return nil }
        let source = args.originalSource
        let hasNoCaret = source is ButtonBase || (choices.isEmpty
            && ((source as? TextBox)?.text.isEmpty ?? (source as? PasswordBox)?.password.isEmpty) == true)
        return hasNoCaret ? args.key == .left ? -1 : 1 : nil
    }

    func focusFirst(or field: Control?) {
        place.appear()
        let chosen = choices.first { ($0.control as? ToggleButton)?.isChecked == true } ?? choices.first
        _ = try? (chosen?.control ?? field)?.focus(.programmatic)
    }
}
