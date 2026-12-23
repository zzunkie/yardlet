import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ComposerCommandList {
    enum Key {
        case previous
        case next
        case complete
        case choose
        case dismiss

        init?(_ key: VirtualKey) {
            switch key {
            case .up: self = .previous
            case .down: self = .next
            case .tab: self = .complete
            case .enter: self = .choose
            case .escape: self = .dismiss
            default: return nil
            }
        }
    }

    struct Source: Equatable {
        var commands: [ProviderComposerCommand]
        var isLoading = false
        var error: String?
    }

    private static let maximumHeight: Double = 240
    let view = Border()
    var choose: (ProviderComposerCommand) -> Void = { _ in }
    private(set) var query: String?
    private let scroller = ScrollViewer()
    private let rows = StackPanel()
    private var source: Source?
    private var text = ""
    private var dismissedText: String?
    private var matches: [ProviderComposerCommand] = []
    private var buttons: [(button: Button, fill: Border)] = []
    private var highlight = 0

    init() {
        rows.spacing = 2
        scroller.maxHeight = Self.maximumHeight
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.isTabStop = false
        scroller.content = rows
        view.child = scroller
        view.margin = Thickness(left: 10, top: 8, right: 10, bottom: 0)
        view.visibility = .collapsed
        try? AutomationProperties.setName(view, L10n.string("Slash commands"))
    }

    func show(_ text: String, source: Source?, isFocused: Bool) {
        self.text = text
        if dismissedText != text { dismissedText = nil }
        let query = ComposerTypedLists.commandQuery(
            in: text, offersCommands: source != nil, isFocused: isFocused, isCommandMenuOpen: false, isBashMode: false,
            dismissedText: dismissedText)
        guard query != self.query || (query != nil && source != self.source) else { return }
        if query != self.query { highlight = 0 }
        self.query = query
        self.source = source
        draw()
    }

    func take(_ key: Key) -> Bool {
        guard query != nil else { return false }
        switch key {
        case .previous: return move(by: -1)
        case .next: return move(by: 1)
        case .complete:
            guard let command = highlighted else { return false }
            choose(command)
        case .choose:
            if let command = highlighted { choose(command) }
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
        buttons[highlight].fill.background = ComposerParts.clear
        highlight = next
        buttons[highlight].fill.background = WindowsTheme.selectedFill.brush
        try? buttons[highlight].button.startBringIntoView()
        return true
    }

    private func draw() {
        rows.children.clear()
        buttons = []
        matches = []
        view.visibility = query == nil ? .collapsed : .visible
        guard let query, let source else { return }
        if source.isLoading {
            let loading = ConversationStyle.row([ConversationStyle.spinner(size: 14), Self.words(L10n.string("Loading commands…"))],
                                                spacing: 8)
            loading.margin = Self.wordsMargin
            rows.children.append(loading)
        } else if let error = source.error, !error.isEmpty {
            let words = Self.words(error)
            words.foreground = ComposerParts.red.brush
            words.isTextSelectionEnabled = true
            words.margin = Self.wordsMargin
            rows.children.append(words)
        } else {
            matches = ComposerCommands.matching(source.commands, query: query)
            if matches.isEmpty {
                let words = Self.words(L10n.string("No commands"))
                words.margin = Self.wordsMargin
                rows.children.append(words)
            }
            for (index, command) in matches.enumerated() { append(command, at: index) }
            if buttons.indices.contains(highlight) {
                buttons[highlight].fill.background = WindowsTheme.selectedFill.brush
            }
        }
    }

    private func append(_ command: ProviderComposerCommand, at index: Int) {
        if index == 0 || matches[index - 1].group != command.group, let group = command.group {
            let heading = Self.words(group)
            heading.fontWeight = UWP.FontWeight(weight: 600)
            heading.margin = Thickness(left: 9, top: index == 0 ? 2 : 8, right: 9, bottom: 2)
            try? AutomationProperties.setHeadingLevel(heading, .level3)
            rows.children.append(heading)
        }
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
            lines.children.append(ConversationStyle.row([title, hint], spacing: 6))
        }
        if !command.description.isEmpty {
            let detail = SettingsGroup.text(command.description)
            detail.maxLines = 2
            detail.textTrimming = .characterEllipsis
            lines.children.append(detail)
        }
        let fill = Border()
        fill.cornerRadius = ComposerParts.corners(7)
        fill.padding = Thickness(left: 9, top: 7, right: 9, bottom: 7)
        fill.background = ComposerParts.clear
        fill.child = lines
        let button = Button()
        ComposerParts.styleFlat(button, radius: 7)
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.content = fill
        button.isTabStop = false
        button.allowFocusOnInteraction = false
        try? AutomationProperties.setName(button, command.displayTitle)
        try? AutomationProperties.setHelpText(button, command.description)
        button.click.addHandler { [weak self] _, _ in self?.choose(command) }
        buttons.append((button, fill))
        rows.children.append(button)
    }

    private static let wordsMargin = Thickness(left: 8, top: 8, right: 8, bottom: 8)

    private static func words(_ value: String) -> TextBlock { SettingsGroup.text(value) }
}
