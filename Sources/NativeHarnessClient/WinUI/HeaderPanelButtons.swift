import Foundation
import UWP
import WinUI

@MainActor
final class HeaderPanelButtons {
    enum Kind: CaseIterable {
        case find, rail, terminal, sidePanel

        var glyph: String {
            switch self {
            case .find: "\u{E721}"
            case .rail: "\u{E8FD}"
            case .terminal: "\u{E756}"
            case .sidePanel: "\u{E90D}"
            }
        }

        func title(isOn: Bool) -> String {
            switch self {
            case .find: L10n.string(isOn ? "Close find" : "Find in chat")
            case .rail: L10n.string(isOn ? "Hide session rail" : "Show session rail")
            case .terminal: L10n.string(isOn ? "Hide terminal" : "Show terminal")
            case .sidePanel: L10n.string(isOn ? "Hide side panel" : "Show side panel")
            }
        }

        func name(isOn: Bool) -> String {
            self == .terminal ? L10n.string("Terminal") : title(isOn: isOn)
        }

        func shortcut(isOn: Bool) -> WindowsShortcut? {
            switch self {
            case .find: isOn ? nil : .conversationFind
            case .rail: .toggleSessionRail
            case .terminal: .toggleTerminal
            case .sidePanel: .toggleSidePanel
            }
        }
    }

    nonisolated static let foldedWidth: Double = 362
    nonisolated private static let buttonsWidth: Double = 124

    nonisolated static func folds(_ width: Double, showsPullRequest: Bool = false, otherPullRequests others: Int = 0,
                                  hostWidth: Double = 0, textFactor: Double = 1) -> Bool {
        let badge = showsPullRequest ? HeaderServers.Extent.badgeWidth : 0
        let count = showsPullRequest && others > 0 ? HeaderOtherPullRequests.countWidth : 0
        return width < buttonsWidth + hostWidth + max(1, textFactor) * (foldedWidth - buttonsWidth + badge + count)
    }

    let view = StackPanel()
    private let buttons = Kind.allCases.map { kind in
        (kind: kind, button: ComposerParts.iconButton(kind.glyph, name: kind.name(isOn: false), size: 13,
                                                      foreground: WindowsTheme.secondaryText, fill: nil, radius: 7))
    }
    private let more = ComposerParts.iconButton("\u{E712}", name: L10n.string("More"), size: 13,
                                                foreground: WindowsTheme.secondaryText, fill: nil, radius: 7)
    private let menu = MenuFlyout()
    var fallback: WinUI.Control?
    private weak var find: ConversationFindDoor?
    private weak var rail: RailFrame?
    private weak var panel: TaskSidePanel?
    private var drawn: [Kind: Bool] = [:]
    var isFolded = false {
        didSet { if isFolded != oldValue { place() } }
    }

    init() {
        view.orientation = .horizontal
        view.spacing = 4
        view.verticalAlignment = .center
        view.xyFocusKeyboardNavigation = .enabled
        view.visibility = .collapsed
        for (kind, button) in buttons {
            button.visibility = .collapsed
            button.click.addHandler { [weak self] _, _ in self?.press(kind) }
            view.children.append(button)
        }
        more.visibility = .collapsed
        menu.placement = .bottomEdgeAlignedRight
        menu.opening.addHandler { [weak self] _, _ in self?.fillMenu() }
        more.flyout = menu
        view.children.append(more)
        WindowsShortcutPreferences.follow { [weak self] in
            self?.describeKeys()
            return self != nil
        }
    }

    var interactive: [FrameworkElement] {
        guard view.visibility == .visible else { return [] }
        return isFolded ? [more] : buttons.filter { drawn[$0.kind] != nil }.map(\.button)
    }

    func show(find: ConversationFindDoor?, rail: RailFrame?, panel: TaskSidePanel?) {
        if self.find !== find {
            self.find?.onChange = {}
            self.find = find
            find?.onChange = { [weak self] in self?.draw() }
        }
        if self.rail !== rail {
            self.rail?.onState = {}
            self.rail = rail
            rail?.onState = { [weak self] in self?.draw() }
        }
        if self.panel !== panel {
            self.panel?.onState = {}
            self.panel = panel
            panel?.onState = { [weak self] in self?.draw() }
        }
        draw()
    }

    private var states: [Kind: Bool] {
        var next: [Kind: Bool] = [:]
        next[.find] = find?.isOpen
        next[.rail] = rail?.state.isOnScreen
        next[.terminal] = panel?.state.isTerminalShown
        if let state = panel?.state, !state.offered.isEmpty { next[.sidePanel] = state.mode != nil }
        return next
    }

    private func draw() {
        let next = states
        guard next != drawn else { return }
        let before = drawn
        drawn = next
        for (kind, button) in buttons where before[kind] != next[kind] {
            guard let isOn = next[kind] else { continue }
            button.background = isOn ? WindowsTheme.selectedFill.brush : SidebarStyle.clear
            (button.content as? FontIcon)?.foreground = (isOn ? WindowsTheme.text : WindowsTheme.secondaryText).brush
            try? AutomationProperties.setName(button, kind.name(isOn: isOn))
            try? AutomationProperties.setItemStatus(button, isOn ? L10n.string("Selected") : "")
            describeKeys(of: kind, button, isOn: isOn)
        }
        if Set(before.keys) != Set(next.keys) { place() }
    }

    private func place() {
        if isFolded { more.visibility = .visible }
        for (kind, button) in buttons {
            KeptKeyboard.show(button, when: !isFolded && drawn[kind] != nil, or: isFolded ? more : fallback)
        }
        KeptKeyboard.show(more, when: isFolded, or: fallback)
        view.visibility = drawn.isEmpty ? .collapsed : .visible
    }

    private func describeKeys() {
        for (kind, button) in buttons { describeKeys(of: kind, button, isOn: drawn[kind] == true) }
    }

    private func describeKeys(of kind: Kind, _ button: Button, isOn: Bool) {
        let title = kind.title(isOn: isOn)
        try? ToolTipService.setToolTip(button, kind.shortcut(isOn: isOn)?.named(title) ?? title)
    }

    private func press(_ kind: Kind) {
        switch kind {
        case .find: find?.toggle()
        case .rail: rail?.toggle()
        case .terminal: panel?.terminal?.toggle()
        case .sidePanel: panel?.toggle()
        }
    }

    private func fillMenu() {
        menu.items.clear()
        for kind in Kind.allCases {
            guard let isOn = drawn[kind] else { continue }
            menu.items.append(ComposerParts.menuItem(kind.title(isOn: isOn), glyph: kind.glyph,
                                                     keys: kind.shortcut(isOn: isOn)?.keys) { [weak self] in self?.press(kind) })
        }
    }
}
