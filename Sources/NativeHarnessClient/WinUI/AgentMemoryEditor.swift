import Foundation
import UWP
import WinUI

@MainActor
final class AgentMemoryEditor {
    struct Reading: Equatable {
        var files: [PersonalAgentMemoryFile]
        var saving: Set<PersonalAgentMemoryFile.Kind>
        var failures: [PersonalAgentMemoryFile.Kind: PersonalAgentFailure]
    }

    let view = RailCards.stack()
    private let center: PersonalAgentCenter
    private var rows: [PersonalAgentMemoryFile.Kind: AgentMemoryRow] = [:]
    private var order: [PersonalAgentMemoryFile.Kind] = []
    private var opened: PersonalAgentMemoryFile.Kind?
    private var problem: UIElement?

    private let agent: PersonalAgentIdentity

    init(center: PersonalAgentCenter, agent: PersonalAgentIdentity) {
        self.center = center
        self.agent = agent
    }

    var isEdited: Bool { rows.values.contains(where: \.isEdited) }

    func show(problem next: UIElement?) {
        let held = KeptKeyboard(in: problem)
        if problem != nil { view.children.removeAt(0) }
        problem = next
        if let next { view.children.insertAt(0, next) }
        guard let held, !held.returns(to: next), let first = KeptKeyboard.controls(in: view).first else { return }
        WindowKeyboard.give(to: first)
    }

    func keep(saving: Set<PersonalAgentMemoryFile.Kind>, failures: [PersonalAgentMemoryFile.Kind: PersonalAgentFailure]) {
        for (kind, row) in rows { row.show(isSaving: saving.contains(kind), failure: failures[kind]) }
    }

    func show(_ reading: Reading) {
        show(problem: nil)
        for file in reading.files {
            let row = rows[file.kind] ?? make(file)
            row.show(file, isSaving: reading.saving.contains(file.kind), failure: reading.failures[file.kind])
        }
        let kinds = reading.files.map(\.kind)
        guard kinds != order else { return }
        order = kinds
        view.children.clear()
        for kind in kinds { if let row = rows[kind] { view.children.append(row.view) } }
    }

    private func make(_ file: PersonalAgentMemoryFile) -> AgentMemoryRow {
        let kind = file.kind
        let row = AgentMemoryRow(file, center: center, agent: agent) { [weak self] in
            guard let self else { return }
            self.opened = self.opened == kind ? nil : kind
            for (kind, row) in self.rows { row.isOpen = kind == self.opened }
        }
        rows[kind] = row
        return row
    }
}

@MainActor
final class AgentMemoryDrafts {
    struct Key: Hashable {
        let agent: PersonalAgentIdentity
        let kind: PersonalAgentMemoryFile.Kind
    }

    private struct Entry {
        weak var window: AnyObject?
        var draft: PersonalAgentMemoryDraft
    }

    static let shared = AgentMemoryDrafts()
    private var kept: [Key: [Entry]] = [:]

    func take(_ key: Key, for window: AnyObject) -> PersonalAgentMemoryDraft? {
        guard var entries = kept[key], let index = entries.firstIndex(where: { $0.window === window })
            ?? entries.firstIndex(where: { $0.window == nil }) else { return nil }
        entries[index].window = window
        kept[key] = entries
        return entries[index].draft
    }

    func keep(_ draft: PersonalAgentMemoryDraft?, insteadOf old: PersonalAgentMemoryDraft?, at key: Key, for window: AnyObject) {
        var entries = kept[key] ?? []
        let index = entries.firstIndex { $0.window === window }
        if let draft {
            if let index { entries[index].draft = draft } else { entries.append(Entry(window: window, draft: draft)) }
        } else if let index, entries[index].draft == old {
            entries.remove(at: index)
        }
        kept[key] = entries.isEmpty ? nil : entries
    }
}

@MainActor
private final class AgentMemoryRow {
    let view = RailCards.stack()
    var isOpen = false {
        didSet { if isOpen != oldValue { draw() } }
    }

    private let center: PersonalAgentCenter
    private let chevron = ComposerParts.glyph(ConversationStyle.Glyph.chevronRight, size: 12)
    private let mark = ComposerParts.glyph(ConversationStyle.Glyph.warning, size: 11)
    private let note = RailCards.words("", color: WindowsTheme.tertiaryText)
    private let header: Button
    private let editor = RailCards.stack(spacing: 6)
    private let field = TextBox()
    private let bar = Border()
    private let length = RailCards.words("", color: WindowsTheme.secondaryText)
    private let problem = RailCards.words("", color: WindowsTheme.secondaryText)
    private let ring = ConnectorSetupParts.ring(14)
    private let revert: Button
    private let save: Button
    private var file: PersonalAgentMemoryFile
    private let place: AgentMemoryDrafts.Key
    private var draft: PersonalAgentMemoryDraft? {
        didSet { AgentMemoryDrafts.shared.keep(draft, insteadOf: oldValue, at: place, for: center) }
    }
    private var failure: PersonalAgentFailure?
    private var isSaving = false

    init(_ file: PersonalAgentMemoryFile, center: PersonalAgentCenter, agent: PersonalAgentIdentity,
         toggle: @escaping @MainActor () -> Void) {
        place = .init(agent: agent, kind: file.kind)
        draft = AgentMemoryDrafts.shared.take(place, for: center)
        self.file = file
        self.center = center
        let line = Grid()
        line.minHeight = 24
        line.columnSpacing = 8
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        chevron.width = RailCards.iconWidth
        for (column, part) in ([chevron, RailCards.words(file.kind.rawValue), mark, note] as [FrameworkElement]).enumerated() {
            part.verticalAlignment = .center
            try? Grid.setColumn(part, Int32(column))
            line.children.append(part)
        }
        header = RailCards.button(line, name: file.kind.rawValue, action: toggle)
        header.cornerRadius = ConversationStyle.corners(8)
        revert = SidePanelParts.segment(L10n.string("Revert"), isOn: false) {}
        save = ConversationStyle.primaryButton(L10n.string("Save")) {}
        view.children.append(header)
        layOutEditor()
        view.children.append(editor)
        revert.click.addHandler { [weak self] _, _ in self?.goBack() }
        save.click.addHandler { [weak self] _, _ in self?.keep() }
        draw()
    }

    func show(_ next: PersonalAgentMemoryFile, isSaving: Bool, failure: PersonalAgentFailure?) {
        if draft?.text == Self.plain(next.text) { draft = nil }
        file = next
        show(isSaving: isSaving, failure: failure)
    }

    func show(isSaving: Bool, failure: PersonalAgentFailure?) {
        self.isSaving = isSaving
        self.failure = failure
        draw()
    }

    private func layOutEditor() {
        editor.padding = Thickness(left: 0, top: 2, right: 0, bottom: 6)
        MCPFormFields.dress(field, fill: WindowsTheme.elevated, line: WindowsTheme.separator, radius: 6,
                            padding: Thickness(left: 4, top: 4, right: 4, bottom: 4))
        field.acceptsReturn = true
        HeldKeys.repeats(in: field)
        field.textWrapping = .wrap
        field.minHeight = 120
        field.maxHeight = 240
        field.fontSize = RailCards.textSize
        field.fontFamily = ConversationStyle.codeFont()
        field.isSpellCheckEnabled = false
        try? ScrollViewer.setVerticalScrollBarVisibility(field, .auto)
        try? AutomationProperties.setName(field, file.kind.rawValue)
        field.textChanged.addHandler { [weak self] _, _ in self?.typed() }
        DroppedWords.take(on: field)
        editor.children.append(field)
        bar.horizontalAlignment = .stretch
        editor.children.append(bar)
        for words in [length, problem] {
            WholeWords.wrap(words)
            editor.children.append(words)
        }
        let buttons = ConnectorSetupParts.line(spacing: 6, [ring, revert, save])
        buttons.horizontalAlignment = .right
        editor.children.append(buttons)
    }

    private static func plain(_ text: String) -> String {
        YardletInstructionsSettings.normalizedNewlines(text)
    }

    private var text: String { draft?.text ?? Self.plain(file.text) }
    var isEdited: Bool { draft.map { $0.text != Self.plain(file.text) } ?? false }

    private func typed() {
        let typed = Self.plain(field.text)
        guard typed != text else { return }
        draft = typed == Self.plain(file.text) ? nil : PersonalAgentMemoryDraft(text: typed, base: draft?.base ?? file)
        draw()
    }

    private func draw() {
        let isBroken = file.failure != nil, isEdited = isEdited
        let size = file.characterLimit.map { PersonalAgentMemoryLength(text, limit: $0) }
        chevron.glyph = isOpen ? ConversationStyle.Glyph.chevronDown : ConversationStyle.Glyph.chevronRight
        header.background = (isOpen ? WindowsTheme.selectedFill : ConversationStyle.clear).brush
        ConnectorSetupParts.show(mark, when: isBroken)
        let saved = file.characterLimit.map { PersonalAgentMemoryLength(file.text, limit: $0).short }
        note.text = isBroken ? "" : isEdited ? L10n.string("Edited") : saved ?? ""
        let status = [isOpen ? L10n.string("Expanded") : L10n.string("Collapsed"), isEdited ? L10n.string("Edited") : nil]
        try? AutomationProperties.setItemStatus(header, status.compactMap { $0 }.joined(separator: ", "))
        ConnectorSetupParts.show(editor, when: isOpen)
        guard isOpen else { return }
        if Self.plain(field.text) != text { field.text = text.replacingOccurrences(of: "\n", with: "\r") }
        field.isEnabled = !isSaving
        for part in [field, save] as [FrameworkElement] { ConnectorSetupParts.show(part, when: !isBroken) }
        ConnectorSetupParts.show(bar, when: !isBroken && size != nil)
        ConnectorSetupParts.show(length, when: !isBroken && size != nil)
        if let size {
            bar.child = RailMeter.element(Double(size.count) / Double(max(1, size.limit)),
                                          tint: size.isOver ? SidebarStyle.orange : WindowsTheme.accent)
            WholeWords.show(size.words, in: length)
            ConversationStyle.steadyDigits(length)
            length.foreground = (size.isOver ? SidebarStyle.orange : WindowsTheme.secondaryText).brush
        }
        ConnectorSetupParts.show((failure ?? file.failure ?? draft?.problem(beside: file))?.message, in: problem)
        ConnectorSetupParts.show(ring, when: isSaving)
        PressUnderWay.show(isSaving, on: revert)
        let title = L10n.string(isBroken ? "Try again" : "Revert")
        (revert.content as? TextBlock)?.text = title
        try? AutomationProperties.setName(revert, title)
        PressUnderWay.show(isSaving, on: save)
        guard !isSaving else { return }
        if !isEdited, save.focusState != .unfocused {
            field.leaveOutQuickPress()
            KeptKeyboard.handOn(from: save, to: field)
        }
        save.isEnabled = isEdited
    }

    private func goBack() {
        guard !isSaving else { return }
        draft = nil
        draw()
        let kind = file.kind
        Task { [center] in await center.revertMemory(kind) }
    }

    private func keep() {
        typed()
        guard isEdited, !isSaving, let draft else { return }
        let words = draft.text
        let saved = draft.base.text.contains("\r\n") ? words.replacingOccurrences(of: "\n", with: "\r\n") : words
        Task { [weak self, center] in
            guard await center.saveMemoryFile(draft.base, text: saved), let self, self.draft == draft else { return }
            self.draft = nil
            self.draw()
        }
    }
}
