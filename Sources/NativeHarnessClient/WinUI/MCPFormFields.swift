import UWP
import WinUI

@MainActor
final class MCPFormFields {
    typealias Values = [String: CodexMCPElicitationFieldValue]

    let view = StackPanel()
    private(set) var controls: [Control] = []
    private let form: CodexMCPElicitationForm
    private let group: String
    private let isAnswerable: Bool
    private let read: @MainActor () -> Values
    private let write: @MainActor (String, CodexMCPElicitationFieldValue) -> Void
    private var refreshers: [() -> Void] = []
    private var typing: [String: @MainActor () -> Void] = [:]

    init(_ form: CodexMCPElicitationForm, group: String, isAnswerable: Bool, read: @escaping @MainActor () -> Values,
         write: @escaping @MainActor (String, CodexMCPElicitationFieldValue) -> Void) {
        self.form = form
        self.group = group
        self.isAnswerable = isAnswerable
        self.read = read
        self.write = write
        view.spacing = 16
        for field in form.fields { view.children.append(form.recorded != nil ? sentRow(field) : row(field)) }
    }

    func refresh() {
        for refresher in refreshers { refresher() }
    }

    func takeTyped() {
        for take in typing.values { take() }
    }

    private func follow(_ field: CodexMCPElicitationForm.Field, typed: @escaping @MainActor () -> String,
                        show: @escaping @MainActor (String) -> Void) {
        let stored: @MainActor () -> String = { [form, read] in
            if case let .text(text)? = form.value(of: field, in: read()) { text } else { "" }
        }
        var known = ""
        let fill: @MainActor () -> Void = {
            let text = stored()
            guard text != known else { return }
            known = text
            if typed() != text { show(text) }
        }
        fill()
        refreshers.append { fill() }
        typing[field.id] = { [write] in
            guard stored() == known else { return fill() }
            guard typed() != known else { return }
            known = typed()
            write(field.id, .text(known))
        }
    }

    private func sentRow(_ field: CodexMCPElicitationForm.Field) -> StackPanel {
        let row = StackPanel()
        row.spacing = 2
        row.children.append(RequestCard.text(field.label, size: ConversationStyle.captionSize, muted: true))
        let sent = form.sentText(of: field)
        row.children.append(RequestCard.text(sent ?? L10n.string("Not answered"), muted: sent == nil))
        return row
    }

    private func row(_ field: CodexMCPElicitationForm.Field) -> StackPanel {
        let panel = StackPanel(), head = StackPanel()
        panel.spacing = 8
        head.spacing = 2
        panel.children.append(head)
        if case .boolean = field.kind {
            head.children.append(checkBox(field))
        } else {
            let need = RequestCard.text(L10n.string(field.isRequired ? "Required" : "Optional"),
                                        size: ConversationStyle.captionSize, muted: true)
            need.margin = Thickness(left: 0, top: 1, right: 0, bottom: 0)
            let label = RequestCard.text(field.label, size: ConversationStyle.calloutSize)
            label.fontWeight = UWP.FontWeight(weight: 500)
            let line = Grid()
            line.columnSpacing = 6
            line.horizontalAlignment = .left
            SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto])
            try? Grid.setColumn(need, 1)
            for part in [label, need] { line.children.append(part) }
            head.children.append(line)
        }
        if let description = field.description, !description.isEmpty {
            head.children.append(RequestCard.text(description, size: ConversationStyle.captionSize, muted: true))
        }
        switch field.kind {
        case .text, .number: panel.children.append(field.isSecret ? secretBox(field) : textBox(field))
        case let .choice(options): panel.children.append(choices(field, options, isMultiple: false))
        case let .choices(options, _, _): panel.children.append(choices(field, options, isMultiple: true))
        case .boolean: break
        }
        if let hint = CodexMCPElicitationForm.hint(field.kind) {
            panel.children.append(RequestCard.text(hint, size: ConversationStyle.captionSize, muted: true))
        }
        let issue = RequestCard.text("", size: ConversationStyle.captionSize)
        issue.foreground = ConversationStyle.red.solid.brush
        refreshers.append { [form, read] in
            let shown = form.shownIssue(of: field, in: read())
            WholeWords.show(shown?.message ?? "", in: issue)
            issue.visibility = shown == nil ? .collapsed : .visible
        }
        panel.children.append(issue)
        return panel
    }

    private func checkBox(_ field: CodexMCPElicitationForm.Field) -> CheckBox {
        let box = CheckBox()
        RequestCard.suppressFocusVisual(box)
        RequestCard.wrapLabel(box, field.label)
        (box.content as? TextBlock)?.fontWeight = UWP.FontWeight(weight: 500)
        box.isEnabled = isAnswerable
        box.click.addHandler { [write] sender, _ in
            guard let box = sender as? CheckBox else { return }
            write(field.id, .flag(box.isChecked == true))
        }
        refreshers.append { [form, read] in
            if case let .flag(flag)? = form.value(of: field, in: read()) { box.isChecked = flag } else { box.isChecked = false }
        }
        controls.append(box)
        return box
    }

    private func textBox(_ field: CodexMCPElicitationForm.Field) -> TextBox {
        let box = TextBox()
        DroppedWords.take(on: box)
        RequestCard.suppressFocusVisual(box)
        Self.dress(box)
        box.placeholderText = CodexMCPElicitationForm.placeholder(field.kind)
        box.isEnabled = isAnswerable
        try? AutomationProperties.setName(box, field.label)
        follow(field, typed: { box.text }, show: { box.text = $0 })
        box.textChanged.addHandler { [weak self] _, _ in self?.typing[field.id]?() }
        controls.append(box)
        return box
    }

    private func secretBox(_ field: CodexMCPElicitationForm.Field) -> PasswordBox {
        let box = PasswordBox()
        RequestCard.suppressFocusVisual(box)
        Self.dress(box)
        box.placeholderText = CodexMCPElicitationForm.placeholder(field.kind)
        box.isEnabled = isAnswerable
        try? AutomationProperties.setName(box, field.label)
        follow(field, typed: { box.password }, show: { box.password = $0 })
        box.passwordChanged.addHandler { [weak self] _, _ in self?.typing[field.id]?() }
        controls.append(box)
        return box
    }

    static func dress(_ field: Control, fill: ThemeColor = WindowsTheme.input,
                      line: ThemeColor = WindowsTheme.strongSeparator, radius: Double = 8,
                      padding: Thickness = Thickness(left: 11, top: 7, right: 11, bottom: 7)) {
        for state in ["", "PointerOver", "Focused", "Disabled"] {
            let border = state == "Focused" ? WindowsTheme.composerFocusBorder : line
            _ = field.resources?.insert("TextControlBackground" + state, fill.brush)
            _ = field.resources?.insert("TextControlBorderBrush" + state, border.brush)
        }
        field.background = fill.brush
        field.borderBrush = line.brush
        field.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        field.cornerRadius = ConversationStyle.corners(radius)
        field.padding = padding
        field.fontSize = ConversationStyle.calloutSize
        field.minHeight = 0
    }

    private func choices(_ field: CodexMCPElicitationForm.Field, _ options: [CodexMCPElicitationForm.Option],
                         isMultiple: Bool) -> StackPanel {
        let panel = StackPanel()
        panel.spacing = 4
        for option in options {
            let pick: @MainActor () -> Void = { [form, read, write] in
                write(field.id, form.toggling(option.value, in: field, input: read()))
            }
            let isPicked = { [form, read] in form.picked(field, in: read()).contains(option.value) }
            let row = RequestCard.makeOptionRow(isAnswerable: isAnswerable, isPicked: isPicked, refreshers: &refreshers)
            panel.children.append(row)
            if isMultiple {
                let box = CheckBox()
                place(box, option.title, isPicked, in: row)
                box.click.addHandler { _, _ in pick() }
                refreshers.append { box.isChecked = isPicked() }
            } else {
                let radio = RadioButton()
                radio.groupName = group + "\n" + field.id
                place(radio, option.title, isPicked, in: row)
                radio.click.addHandler { _, _ in pick() }
                refreshers.append { radio.isChecked = isPicked() }
            }
        }
        return panel
    }

    private func place(_ control: ContentControl, _ title: String, _ isPicked: @escaping () -> Bool, in row: Border) {
        RequestCard.suppressFocusVisual(control)
        RequestCard.wrapLabel(control, title)
        control.isEnabled = isAnswerable
        if let words = control.content as? TextBlock {
            refreshers.append { words.fontWeight = UWP.FontWeight(weight: isPicked() ? 500 : 400) }
        }
        row.child = control
    }
}
