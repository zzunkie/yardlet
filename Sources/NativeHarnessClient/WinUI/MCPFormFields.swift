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
    private var refreshers: [@MainActor () -> Void] = []
    private var typing: [String: @MainActor () -> Void] = [:]

    init(_ form: CodexMCPElicitationForm, group: String, isAnswerable: Bool, read: @escaping @MainActor () -> Values,
         write: @escaping @MainActor (String, CodexMCPElicitationFieldValue) -> Void) {
        self.form = form
        self.group = group
        self.isAnswerable = isAnswerable
        self.read = read
        self.write = write
        view.spacing = 12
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
        refreshers.append(fill)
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
        let panel = StackPanel()
        panel.spacing = 4
        if case .boolean = field.kind {
            panel.children.append(checkBox(field))
        } else {
            let need = RequestCard.text(L10n.string(field.isRequired ? "Required" : "Optional"),
                                        size: ConversationStyle.captionSize, muted: true)
            need.verticalAlignment = .center
            panel.children.append(ConversationStyle.row([RequestCard.text(field.label, semibold: true), need], spacing: 6))
        }
        if let description = field.description, !description.isEmpty {
            panel.children.append(RequestCard.text(description, size: ConversationStyle.captionSize, muted: true))
        }
        switch field.kind {
        case .text, .number: panel.children.append(field.isSecret ? secretBox(field) : textBox(field))
        case let .choice(options): choices(field, options, isMultiple: false, in: panel)
        case let .choices(options, _, _): choices(field, options, isMultiple: true, in: panel)
        case .boolean: break
        }
        if let hint = CodexMCPElicitationForm.hint(field.kind) {
            panel.children.append(RequestCard.text(hint, size: ConversationStyle.captionSize, muted: true))
        }
        let issue = RequestCard.text("", size: ConversationStyle.captionSize)
        issue.foreground = ConversationStyle.red.solid.brush
        refreshers.append { [form, read] in
            let shown = form.shownIssue(of: field, in: read())
            issue.text = shown?.message ?? ""
            issue.visibility = shown == nil ? .collapsed : .visible
        }
        panel.children.append(issue)
        return panel
    }

    private func checkBox(_ field: CodexMCPElicitationForm.Field) -> CheckBox {
        let box = CheckBox()
        RequestCard.suppressFocusVisual(box)
        RequestCard.wrapLabel(box, field.label)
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
        RequestCard.suppressFocusVisual(box)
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
        box.placeholderText = CodexMCPElicitationForm.placeholder(field.kind)
        box.isEnabled = isAnswerable
        try? AutomationProperties.setName(box, field.label)
        follow(field, typed: { box.password }, show: { box.password = $0 })
        box.passwordChanged.addHandler { [weak self] _, _ in self?.typing[field.id]?() }
        controls.append(box)
        return box
    }

    private func choices(_ field: CodexMCPElicitationForm.Field, _ options: [CodexMCPElicitationForm.Option],
                         isMultiple: Bool, in panel: StackPanel) {
        for option in options {
            let pick: @MainActor () -> Void = { [form, read, write] in
                write(field.id, form.toggling(option.value, in: field, input: read()))
            }
            let isPicked: @MainActor () -> Bool = { [form, read] in form.picked(field, in: read()).contains(option.value) }
            if isMultiple {
                let box = CheckBox()
                place(box, option.title, in: panel)
                box.click.addHandler { _, _ in pick() }
                refreshers.append { box.isChecked = isPicked() }
            } else {
                let radio = RadioButton()
                radio.groupName = group + "\n" + field.id
                place(radio, option.title, in: panel)
                radio.click.addHandler { _, _ in pick() }
                refreshers.append { radio.isChecked = isPicked() }
            }
        }
    }

    private func place(_ control: ContentControl, _ title: String, in panel: StackPanel) {
        RequestCard.suppressFocusVisual(control)
        RequestCard.wrapLabel(control, title)
        control.isEnabled = isAnswerable
        panel.children.append(control)
    }
}
