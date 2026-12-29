import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class ConversationFindBar {
    let view = Grid()
    private static let width: Double = 340
    private static let radius: Double = 18
    private let shadow = CardShadow(cornerRadius: radius, fill: WindowsTheme.elevated)
    private let field = TextBox()
    private let results = Grid()
    private let status = ConversationStyle.text("", size: ConversationStyle.captionSize, tone: .secondary,
                                                selectable: false, wraps: false)
    private let glass = ConversationStyle.icon("\u{E721}", size: 12)
    private let searching = ConversationStyle.spinner()
    private let previous: Button
    private let next: Button
    private var find: ConversationFindModel?
    private var generation = 0
    private var focused = 0

    init() {
        previous = Self.button("\u{E70E}", name: L10n.string("Previous result"))
        next = Self.button("\u{E70D}", name: L10n.string("Next result"))
        ConversationStyle.steadyDigits(status)
        let close = Self.button(ComposerParts.Glyph.remove, name: L10n.string("Close find"), keys: "Esc")
        previous.click.addHandler { [weak self] _, _ in self?.find?.previous() }
        next.click.addHandler { [weak self] _, _ in self?.find?.next() }
        close.click.addHandler { [weak self] _, _ in self?.find?.close() }
        WindowsShortcutPreferences.follow { [weak self] in
            guard let self else { return false }
            try? ToolTipService.setToolTip(self.previous, WindowsShortcut.previousResult.named(L10n.string("Previous result")))
            try? ToolTipService.setToolTip(self.next, WindowsShortcut.nextResult.named(L10n.string("Next result")))
            return true
        }

        let top = Grid()
        top.minHeight = 40
        top.columnSpacing = 8
        top.padding = Thickness(left: 14, top: 0, right: 8, bottom: 0)
        SidebarStyle.columns(top, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        glass.verticalAlignment = .center
        top.children.append(glass)
        ConnectorSetupParts.show(searching, when: false)
        try? AutomationProperties.setName(searching, L10n.string("Searching"))
        top.children.append(searching)
        SidebarStyle.styleSearch(field, cornerRadius: 6, fill: WindowsTheme.elevated)
        for state in ["", "PointerOver", "Focused"] {
            _ = field.resources?.insert("TextControlBackground\(state)", ComposerParts.clear)
            _ = field.resources?.insert("TextControlBorderBrush\(state)", ComposerParts.clear)
        }
        field.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        field.fontSize = ConversationStyle.calloutSize
        field.padding = Thickness(left: 3, top: 5, right: 6, bottom: 6)
        field.placeholderText = L10n.string("Search chat…")
        field.verticalAlignment = .center
        try? AutomationProperties.setName(field, L10n.string("Find in chat"))
        field.textChanged.addHandler { [weak self] _, _ in self?.typed() }
        HeldKeys.repeats(in: field)
        try? Grid.setColumn(field, 1)
        top.children.append(field)
        let line = Border()
        line.width = 1
        line.height = 16
        line.margin = Thickness(left: 2, top: 0, right: 2, bottom: 0)
        line.background = WindowsTheme.strongSeparator.brush
        try? Grid.setColumn(line, 2)
        top.children.append(line)
        try? Grid.setColumn(close, 3)
        top.children.append(close)

        results.minHeight = 34
        results.columnSpacing = 6
        results.padding = Thickness(left: 9, top: 0, right: 14, bottom: 0)
        results.borderBrush = WindowsTheme.separator.brush
        results.borderThickness = Thickness(left: 0, top: 1, right: 0, bottom: 0)
        SidebarStyle.columns(results, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star])
        results.children.append(previous)
        try? Grid.setColumn(next, 1)
        results.children.append(next)
        status.horizontalAlignment = .right
        status.verticalAlignment = .center
        try? Grid.setColumn(status, 2)
        results.children.append(status)

        let rows = StackPanel()
        rows.children.append(top)
        rows.children.append(results)
        let card = Border()
        card.child = rows
        card.background = WindowsTheme.elevated.brush
        card.borderBrush = WindowsTheme.strongSeparator.brush
        card.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        card.cornerRadius = ConversationStyle.corners(Self.radius)
        SidebarStyle.columns(view, [SidebarStyle.star, GridLength(value: 1_000, gridUnitType: .star)])
        view.columnDefinitions.getAt(1)?.maxWidth = Self.width
        for part in [shadow.view, card] as [FrameworkElement] {
            try? Grid.setColumn(part, 1)
            view.children.append(part)
        }
        view.verticalAlignment = .top
        view.margin = Thickness(left: 16, top: 8, right: 16, bottom: 0)
        view.visibility = .collapsed
        try? AutomationProperties.setName(view, L10n.string("Find in chat"))
        view.previewKeyDown.addHandler { [weak self] _, args in
            guard let args, self?.take(args.key) == true else { return }
            args.handled = true
        }
    }

    func show(_ find: ConversationFindModel) {
        guard find !== self.find else { return }
        self.find = find
        focused = find.focusRequest
        follow()
    }

    private func typed() {
        guard let find, find.query != field.text else { return }
        find.query = field.text
    }

    private func take(_ key: UWP.VirtualKey) -> Bool {
        guard let find else { return false }
        if key == .escape {
            find.close()
            return true
        }
        let goesBack = TaskKeys.command(key, in: .findBar) == .previousFindMatch
        guard goesBack || key == .enter, field.focusState != .unfocused else { return false }
        typed()
        find.submit(backward: goesBack)
        return true
    }

    private func follow() {
        guard let find else { return }
        generation += 1
        let current = generation
        let (isPresented, query, words, hasMatches, focus, isSearching) = withObservationTracking {
            (find.isPresented, find.query, find.statusText, find.hasMatches, find.focusRequest, find.isSearching)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        view.visibility = isPresented ? .visible : .collapsed
        if field.text != query { field.text = query }
        glass.visibility = isSearching ? .collapsed : .visible
        ConnectorSetupParts.show(searching, when: isSearching)
        results.visibility = find.normalizedQuery.isEmpty ? .collapsed : .visible
        if status.text != words {
            status.text = words
            ScreenReader.say(words, from: field)
        }
        previous.isEnabled = hasMatches
        next.isEnabled = hasMatches
        guard isPresented, focus != focused else { return }
        focused = focus
        try? view.updateLayout()
        _ = try? field.focus(.programmatic)
        try? field.selectAll()
    }

    private static func button(_ glyph: String, name: String, keys: String? = nil) -> Button {
        let button = ComposerParts.iconButton(glyph, name: name, size: 11, foreground: WindowsTheme.secondaryText,
                                              fill: nil, radius: 6)
        button.width = 24
        button.height = 24
        if let keys { try? ToolTipService.setToolTip(button, "\(name) (\(keys))") }
        return button
    }
}
