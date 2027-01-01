import Foundation
import UWP
import WinUI

@MainActor
final class ReviewCommentCard {
    private static let typingBorder = ThemeColor(light: .ink(0.3), dark: .paper(0.33), design: \.edge)

    let view = Border()
    private let title: String
    private let isNew: Bool
    private let editor = TextBox()
    private let words = ConversationStyle.prose("", size: ConversationStyle.calloutSize, selectable: false)
    private let reading = StackPanel()
    private let writing = StackPanel()
    private let accept: Button
    private let onSave: @MainActor (String) -> Void
    private let onCancel: @MainActor () -> Void
    private let onDelete: (@MainActor () -> Void)?
    var onTyped: @MainActor () -> Void = {}
    private var text: String
    private(set) var isEditing: Bool
    private var takesKeyboard = false
    private var isComposing = false

    init(title: String, text: String = "", edit: String? = nil, isNew: Bool, onSave: @escaping @MainActor (String) -> Void,
         onCancel: @escaping @MainActor () -> Void = {}, onDelete: (@MainActor () -> Void)? = nil) {
        self.title = title
        self.text = text
        self.isNew = isNew
        self.onSave = onSave
        self.onCancel = onCancel
        self.onDelete = onDelete
        isEditing = isNew || edit != nil
        let save = isNew ? L10n.string("Comment") : L10n.string("Save")
        accept = DiffLook.current.isDesign ? DesignParts.button(save, as: .primary, size: .small) {}
            : ConversationStyle.prominentButton(save) {}
        make()
        if let edit { editor.text = edit }
        draw()
    }

    var unsavedEdit: String? { !isNew && isEditing && canSave ? written : nil }
    var typed: String { isNew ? written : "" }
    var isTyping: Bool { editor.focusState != .unfocused }

    func show(_ next: String) {
        guard next != text else { return }
        text = next
        if !isEditing { draw() }
    }

    func focus() {
        takesKeyboard = !WindowKeyboard.waits(for: editor) { [weak self] in self?.focus() }
        if takesKeyboard, (try? editor.focus(.programmatic)) == true { takesKeyboard = false }
    }

    private func make() {
        let stack = StackPanel()
        stack.spacing = 8
        let who = ConversationStyle.text(L10n.string("You"), size: ConversationStyle.captionSize, semibold: true,
                                         selectable: false, wraps: false)
        let place = ConversationStyle.text(title, size: 11, tone: .secondary, selectable: false, wraps: false)
        let head = ConversationStyle.row([ConversationStyle.icon("\u{EA8C}", size: 17), who, place], shortening: 2, spacing: 6)
        for block in [who, place] { block.verticalAlignment = .center }
        stack.children.append(head)

        editor.acceptsReturn = true
        HeldKeys.repeats(in: editor)
        editor.textWrapping = .wrap
        editor.maxHeight = 220
        editor.fontSize = ConversationStyle.calloutSize
        ComposerParts.styleBare(editor)
        editor.minHeight = 20
        if isNew { editor.text = text }
        editor.placeholderText = L10n.string("Add a comment…")
        try? AutomationProperties.setName(editor, title)
        DroppedWords.take(on: editor)
        editor.textChanged.addHandler { [weak self] _, _ in
            self?.drawAccept()
            self?.onTyped()
        }
        editor.loaded.addHandler { [weak self] _, _ in
            guard let self, self.takesKeyboard else { return }
            self.focus()
        }
        editor.gotFocus.addHandler { [weak self] _, _ in self?.view.borderBrush = Self.typingBorder.brush }
        editor.lostFocus.addHandler { [weak self] _, _ in self?.view.borderBrush = WindowsTheme.separator.brush }
        editor.textCompositionStarted.addHandler { [weak self] _, _ in self?.isComposing = true }
        editor.textCompositionEnded.addHandler { [weak self] _, _ in self?.isComposing = false }
        editor.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            switch args.key {
            case .escape where !self.isComposing: self.cancel()
            case .enter where !ComposerKeys.isShiftDown: self.save()
            default: return
            }
            args.handled = true
        }
        writing.spacing = 8
        writing.children.append(editor)
        writing.children.append(editorButtons())
        stack.children.append(writing)

        let edit = ConversationStyle.plainButton(words, name: title) { [weak self] in self?.edit() }
        edit.horizontalAlignment = .stretch
        reading.spacing = 6
        reading.children.append(edit)
        if let remove = deleteButton(color: WindowsTheme.secondaryText) {
            remove.horizontalAlignment = .right
            reading.children.append(remove)
        }
        stack.children.append(reading)

        view.child = stack
        view.padding = Thickness(left: 10, top: 10, right: 10, bottom: 10)
        view.cornerRadius = ConversationStyle.corners(8)
        view.background = WindowsTheme.subtleFill.brush
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        view.horizontalAlignment = .left
        try? AutomationProperties.setName(view, title)
    }

    private func editorButtons() -> Grid {
        let bar = Grid()
        SidebarStyle.columns(bar, [SidebarStyle.star, SidebarStyle.auto])
        if !isNew, let remove = deleteButton(color: ComposerParts.red) {
            remove.horizontalAlignment = .left
            bar.children.append(remove)
        }
        let cancel = ConversationStyle.grayButton(L10n.string("Cancel")) { [weak self] in self?.cancel() }
        accept.click.addHandler { [weak self] _, _ in self?.save() }
        let actions = ConversationStyle.row([cancel, accept], spacing: 8)
        try? Grid.setColumn(actions, 1)
        bar.children.append(actions)
        return bar
    }

    private func deleteButton(color: ThemeColor) -> Button? {
        guard let onDelete else { return nil }
        let label = ConversationStyle.text(L10n.string("Delete"), size: ConversationStyle.captionSize,
                                           selectable: false, wraps: false)
        label.foreground = color.brush
        return ConversationStyle.plainButton(label, name: L10n.string("Delete"), action: onDelete)
    }

    private var written: String {
        editor.text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool { !written.isEmpty && (isNew || written != text) }

    private func draw() {
        WholeWords.show(text, in: words)
        writing.visibility = isEditing ? .visible : .collapsed
        reading.visibility = isEditing ? .collapsed : .visible
        drawAccept()
    }

    private func drawAccept() { accept.isEnabled = canSave }

    private func edit() {
        editor.text = text
        isEditing = true
        draw()
        editor.selectionStart = Int32(editor.text.utf16.count)
        focus()
    }

    private func save() {
        guard canSave else { return }
        let next = written
        if !isNew {
            text = next
            isEditing = false
            draw()
            onTyped()
        }
        onSave(next)
    }

    private func cancel() {
        guard !isNew else { return onCancel() }
        isEditing = false
        draw()
        onTyped()
        onCancel()
    }
}
