import Foundation
import UWP
import WinUI

@MainActor
final class ComposerCommandList {
    struct Source: Equatable {
        var commands: [ProviderComposerCommand]
        var isLoading = false
        var error: String?
        var neverText: Set<String> = []
    }

    private let rows = ComposerListRows(name: L10n.string("Slash commands"))
    var view: Border { rows.view }
    var choose: (ProviderComposerCommand) -> Void = { _ in }
    private(set) var query: String?
    private var source: Source?
    private var text = ""
    private var dismissedText: String?
    private var matches: [ProviderComposerCommand] = []
    private var highlight = 0

    func search(_ query: String?, source: Source?) {
        guard query != self.query || (query != nil && source != self.source) else { return }
        let chosen = query == self.query ? highlighted : nil
        self.query = query
        self.source = source
        draw(keeping: chosen)
    }

    func show(_ text: String, source: Source?, isFocused: Bool) {
        self.text = text
        if dismissedText != text { dismissedText = nil }
        let query = ComposerTypedLists.commandQuery(
            in: text, offersCommands: source != nil, isFocused: isFocused, isCommandMenuOpen: false, isBashMode: false,
            dismissedText: dismissedText)
        search(query, source: source)
    }

    func take(_ key: ComposerListKey) -> Bool {
        guard let typed = query else { return false }
        switch key {
        case .previous: return move(by: -1)
        case .next: return move(by: 1)
        case .complete, .choose:
            guard let command = highlighted else {
                return key == .choose && source?.neverText.contains(typed.lowercased()) == true
            }
            choose(command)
        case .dismiss:
            dismissedText = text
            query = nil
            draw()
        }
        return true
    }

    private var highlighted: ProviderComposerCommand? {
        matches.indices.contains(highlight) ? matches[highlight] : matches.first
    }

    private func move(by offset: Int) -> Bool {
        guard let next = ComposerTypedLists.movedCommandHighlight(highlight, by: offset, count: matches.count,
                                                                  hasMarkedText: false) else { return false }
        highlight = next
        rows.highlight(next, bringsIntoView: true)
        return true
    }

    private func draw(keeping chosen: ProviderComposerCommand? = nil) {
        matches = []
        rows.clear(isShown: query != nil)
        guard let query, let source else { return }
        if source.isLoading {
            rows.sayBusy(L10n.string("Loading commands…"))
        } else if let error = source.error, !error.isEmpty {
            rows.say(error, isError: true)
        } else {
            matches = ComposerCommands.matching(source.commands, query: query)
            highlight = ComposerTypedLists.keptCommandHighlight(on: chosen, in: matches)
            if matches.isEmpty { rows.say(L10n.string("No commands")) }
            for (index, command) in matches.enumerated() {
                if index == 0 || matches[index - 1].group != command.group, let group = command.group {
                    rows.addHeading(group)
                }
                rows.add(Self.lines(command), name: command.displayTitle, detail: command.description) { [weak self] in
                    self?.choose(command)
                }
            }
            rows.highlight(highlight, bringsIntoView: highlight > 0)
        }
    }

    private static func lines(_ command: ProviderComposerCommand) -> StackPanel {
        let lines = StackPanel()
        lines.spacing = 3
        let title = SettingsGroup.text(command.displayTitle, isTitle: true)
        title.textWrapping = .noWrap
        if command.argumentHint.isEmpty {
            lines.children.append(title)
        } else {
            let hint = SettingsGroup.text(command.argumentHint)
            hint.fontSize = title.fontSize
            hint.textWrapping = .noWrap
            hint.textTrimming = .characterEllipsis
            lines.children.append(ConversationStyle.row([title, hint], shortening: 1))
        }
        if !command.description.isEmpty {
            let detail = SettingsGroup.text(command.description)
            detail.maxLines = 2
            detail.textTrimming = .characterEllipsis
            lines.children.append(detail)
        }
        return lines
    }
}
