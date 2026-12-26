import Foundation
import UWP
import WinUI

@MainActor
final class ComposerCommandSearch {
    private static let width: Double = 330
    private static let edge = Thickness(left: -6, top: -5, right: -6, bottom: -7)

    var source: () -> ComposerCommandList.Source? = { nil }
    var prepare: () -> Void = {}
    var choose: (ProviderComposerCommand) -> Void = { _ in }
    private let log: QAEventLog
    private let flyout = Flyout()
    private let field = TextBox()
    private let list = ComposerCommandList()
    private var isComposing = false
    private var picked: ProviderComposerCommand?

    init(log: QAEventLog) {
        self.log = log
        let row = SearchRow.style(field, words: L10n.string("Search commands"), fill: WindowsTheme.subtleFill)
        field.isSpellCheckEnabled = false
        field.isTextPredictionEnabled = false
        field.textCompositionStarted.addHandler { [weak self] _, _ in self?.isComposing = true }
        field.textCompositionEnded.addHandler { [weak self] _, _ in self?.isComposing = false }
        field.textChanged.addHandler { [weak self] _, _ in self?.refresh() }
        field.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, let key = ComposerListKey.pressed(args.key, in: .palette), self.take(key) else { return }
            args.handled = true
        }
        list.choose = { [weak self] in self?.pick($0) }
        list.view.margin = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        let title = ComposerParts.label(L10n.string("Slash commands"), size: 12, weight: 600)
        title.margin = Thickness(left: 4, top: 0, right: 4, bottom: 0)
        let content = ConnectorSetupParts.column(spacing: 8, [title, row, list.view])
        content.width = Self.width
        content.margin = Self.edge
        flyout.placement = .topEdgeAlignedLeft
        InterfaceFonts.shared.fill(flyout, with: content)
        flyout.opened.addHandler { [weak self] _, _ in
            self?.refresh()
            _ = try? self?.field.focus(.programmatic)
        }
        flyout.closed.addHandler { [weak self] _, _ in
            Task { @MainActor in self?.closed() }
        }
    }

    func open(over button: Button) {
        guard !flyout.isOpen, source() != nil else { return }
        log.write("commands: search")
        picked = nil
        field.text = ""
        list.search("", source: source())
        try? flyout.showAt(button)
        prepare()
    }

    func close() {
        picked = nil
        if flyout.isOpen { try? flyout.hide() }
    }

    func refresh() {
        guard flyout.isOpen, picked == nil else { return }
        guard let source = source() else { return close() }
        list.search(field.text.trimmingCharacters(in: .whitespacesAndNewlines), source: source)
    }

    private func take(_ key: ComposerListKey) -> Bool {
        guard !isComposing else { return false }
        refresh()
        guard key == .dismiss else { return list.take(key) }
        if field.text.isEmpty { close() } else { field.text = "" }
        return true
    }

    private func pick(_ command: ProviderComposerCommand) {
        guard flyout.isOpen, picked == nil else { return }
        picked = command
        try? flyout.hide()
    }

    private func closed() {
        guard !flyout.isOpen else { return }
        list.search(nil, source: nil)
        guard let command = picked else { return }
        picked = nil
        choose(command)
    }
}

extension ComposerCard {
    func insert(_ command: ProviderComposerCommand) {
        Self.type(ComposerCommands.inserting(command, in: field.text), in: field)
    }

    static func type(_ text: String, caret: Int? = nil, in field: TextBox) {
        let edit = edit(from: YardletInstructionsSettings.normalizedNewlines(field.text), to: text)
        try? field.select(Int32(edit.range.location), Int32(edit.range.length))
        field.selectedText = edit.replacement.replacingOccurrences(of: "\n", with: "\r")
        try? field.select(Int32(caret ?? text.utf16.count), 0)
    }

    nonisolated static func edit(from old: String, to new: String) -> (range: NSRange, replacement: String) {
        let start = zip(old, new).prefix { $0 == $1 }.count
        let end = zip(old.dropFirst(start).reversed(), new.dropFirst(start).reversed()).prefix { $0 == $1 }.count
        let changed = old.dropFirst(start).dropLast(end)
        return (NSRange(changed.startIndex..<changed.endIndex, in: old), String(new.dropFirst(start).dropLast(end)))
    }
}
