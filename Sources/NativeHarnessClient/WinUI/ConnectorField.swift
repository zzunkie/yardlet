import Foundation
import UWP
import WinUI

@MainActor
final class ConnectorField {
    enum Label {
        case inside
        case above
        case beside(Double, isCode: Bool = false)
    }

    let view = StackPanel()
    let input: WinUI.Control
    var onChange: @MainActor () -> Void = {}
    var onSubmit: (@MainActor () -> Void)?
    private let open: TextBox?
    private let secret: PasswordBox?
    private let mark = ComposerParts.glyph("\u{E930}")
    private let problem = ConnectorSetupParts.problem()
    private let validate: (@MainActor (String) -> ConnectorSetupAssistant.Validation)?

    init(_ title: String, isSecret: Bool = false, placeholder: String = "", label: Label = .inside,
         validate: (@MainActor (String) -> ConnectorSetupAssistant.Validation)? = nil) {
        self.validate = validate
        let isInside = if case .inside = label { true } else { false }
        let placeholder = placeholder.isEmpty && isInside ? title : placeholder
        if isSecret {
            let field = PasswordBox()
            field.placeholderText = placeholder
            open = nil
            secret = field
            input = field
        } else {
            let field = TextBox()
            field.placeholderText = placeholder
            DroppedWords.take(on: field)
            open = field
            secret = nil
            input = field
        }
        ConnectorSetupParts.compact(input)
        try? AutomationProperties.setName(input, title)
        view.spacing = 3
        place(title, label)
        view.children.append(problem)
        open?.textChanged.addHandler { [weak self] _, _ in self?.changed() }
        secret?.passwordChanged.addHandler { [weak self] _, _ in self?.changed() }
        ConnectorSetupParts.onEnter(input) { [weak self] in self?.submit() == true }
    }

    private func place(_ title: String, _ label: Label) {
        let row = Grid()
        row.columnSpacing = 8
        var parts: [FrameworkElement] = [input], columns = [SidebarStyle.star]
        if validate != nil {
            mark.opacity = 0
            parts.append(mark)
            columns.append(SidebarStyle.auto)
        }
        switch label {
        case .inside: break
        case .above:
            let words = SettingsGroup.text(title, isTitle: true)
            words.margin = Thickness(left: 0, top: 0, right: 0, bottom: 3)
            view.children.append(words)
        case let .beside(width, isCode):
            parts.insert(Self.label(title, isCode: isCode), at: 0)
            columns.insert(SidebarStyle.pixels(width), at: 0)
            problem.margin = Thickness(left: width + row.columnSpacing, top: 0, right: 0, bottom: 0)
        }
        SidebarStyle.columns(row, columns)
        for (column, part) in parts.enumerated() {
            try? Grid.setColumn(part, Int32(column))
            row.children.append(part)
        }
        view.children.append(row)
    }

    static func label(_ title: String, isCode: Bool = false) -> TextBlock {
        let words = ConnectorSetupParts.short(title)
        words.verticalAlignment = .center
        if isCode {
            words.fontFamily = ConversationStyle.codeFont()
            words.foreground = WindowsTheme.text.brush
        }
        return words
    }

    var text: String {
        get { open?.text ?? secret?.password ?? "" }
        set {
            open?.text = newValue
            secret?.password = newValue
        }
    }

    func clear(_ sent: String) {
        if text == sent { text = "" }
    }

    var isEnabled = true {
        didSet { input.isEnabled = isEnabled }
    }

    var validation: ConnectorSetupAssistant.Validation { validate?(text) ?? .valid }
    var isValid: Bool { validation.isValid }

    func focusWhenShown() {
        input.loaded.addHandler { sender, _ in if let input = sender as? WinUI.Control { WindowKeyboard.give(to: input, isNew: true) } }
    }

    private func changed() {
        let validation = validation
        ConnectorSetupParts.show(validation.message, in: problem)
        mark.glyph = validation.isValid ? "\u{E930}" : ConversationStyle.Glyph.error
        mark.foreground = (validation.isValid ? SidebarStyle.green : SidebarStyle.red).brush
        mark.opacity = validation == .empty ? 0 : 1
        onChange()
    }

    private func submit() -> Bool {
        guard let onSubmit else { return false }
        changed()
        onSubmit()
        return true
    }
}
