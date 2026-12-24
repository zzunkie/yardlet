import Foundation
import UWP
import WinUI

@MainActor
final class NewTaskTitle {
    let view = StackPanel()
    private let title = StackPanel()
    private let destination = Grid()
    private let parent = Border()
    private var texts: [TextBlock] = []
    private var width: Double = 0

    init() {
        title.orientation = .horizontal
        title.horizontalAlignment = .center
        view.children.append(title)
        parent.horizontalAlignment = .center
        parent.margin = Thickness(left: 0, top: 8, right: 0, bottom: 0)
        parent.padding = Thickness(left: 10, top: 2, right: 4, bottom: 2)
        parent.maxWidth = 420
        parent.cornerRadius = ConversationStyle.corners(12)
        parent.background = WindowsTheme.subtleFill.brush
        parent.visibility = .collapsed
        view.children.append(parent)
        destination.horizontalAlignment = .center
        destination.margin = Thickness(left: 0, top: 8, right: 0, bottom: 0)
        view.children.append(destination)
    }

    func show(_ kind: NewTaskHeroTitleKind, chip: (title: String, glyph: String)?,
              clear: @escaping @MainActor () -> Void, menu: @MainActor () -> MenuFlyout) {
        let parts = kind.parts
        title.children.clear()
        texts = []
        if !parts.before.isEmpty { title.children.append(text(parts.before)) }
        if let project = parts.project {
            let name = Button()
            ComposerParts.styleFlat(name, pointerOver: ComposerParts.clear, pressed: ComposerParts.clear, radius: 0)
            name.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
            let words = text(project)
            words.foreground = WindowsTheme.text.brush
            let underline = Border()
            underline.borderBrush = WindowsTheme.tertiaryText.brush
            underline.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1.5)
            underline.child = words
            name.content = underline
            name.flyout = menu()
            try? AutomationProperties.setName(name, L10n.string("Project"))
            try? ToolTipService.setToolTip(name, L10n.string("Project"))
            title.children.append(name)
        }
        if !parts.after.isEmpty { title.children.append(text(parts.after)) }
        if parts.project != nil {
            let button = ComposerParts.iconButton(ComposerParts.Glyph.remove, name: L10n.string("Switch to chat"), size: 11,
                                                  foreground: WindowsTheme.secondaryText, fill: nil, radius: 10)
            button.width = 20
            button.height = 20
            button.margin = Thickness(left: 4, top: 0, right: 0, bottom: 0)
            button.verticalAlignment = .center
            button.click.addHandler { _, _ in clear() }
            title.children.append(button)
        }
        try? AutomationProperties.setName(title, kind.sentence)
        fit(width: width)

        destination.children.clear()
        if let chip {
            let control = ComposerParts.control(title: chip.title, glyph: chip.glyph, chevron: true,
                                                name: L10n.string("Project"))
            control.flyout = menu()
            destination.children.append(control)
            destination.visibility = .visible
        } else {
            destination.visibility = .collapsed
        }
    }

    func showParent(_ name: String?, onClear: @escaping @MainActor () -> Void) {
        parent.visibility = name == nil ? .collapsed : .visible
        guard let name else { return }
        let row = Grid()
        row.columnSpacing = 6
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let arrow = SidebarStyle.label("\u{21B3}", size: 12)
        row.children.append(arrow)
        let words = SidebarStyle.label(L10n.format("Nested under %@", name), size: 12)
        try? Grid.setColumn(words, 1)
        row.children.append(words)
        let clear = ComposerParts.iconButton(ComposerParts.Glyph.remove, name: L10n.string("Clear parent task"), size: 9,
                                             foreground: WindowsTheme.secondaryText, fill: nil, radius: 8)
        clear.width = 18
        clear.height = 18
        clear.click.addHandler { _, _ in onClear() }
        try? Grid.setColumn(clear, 2)
        row.children.append(clear)
        parent.child = row
    }

    func fit(width: Double) {
        self.width = width
        let size: Double = width > 0 && width < 640 ? 22 : 28
        for text in texts where text.fontSize != size { text.fontSize = size }
    }

    private func text(_ words: String) -> TextBlock {
        let text = TextBlock()
        text.text = words.last?.isWhitespace == true ? words + "\u{2060}" : words
        text.fontSize = 28
        text.fontWeight = UWP.FontWeight(weight: 600)
        text.foreground = WindowsTheme.text.brush
        text.textWrapping = .noWrap
        text.verticalAlignment = .bottom
        texts.append(text)
        return text
    }
}

@MainActor
final class NewTaskGuidance {
    let view = StackPanel()
    var onManageHarnesses: (() -> Void)?
    private let words = ComposerParts.label("", size: 12)
    private let plain = Button()
    private let prominent = ConversationStyle.prominentButton(L10n.string("Manage harnesses")) {}
    private static let buttonRoom: Double = 200
    private static let narrow: Double = 560

    enum Need: Equatable {
        case connection
        case runtime

        var words: String {
            L10n.string(self == .connection
                ? "Connect a harness, such as Claude Code or Codex, to start a task."
                : "The selected harness is unavailable. Choose another harness or manage harnesses.")
        }
    }

    init() {
        words.textWrapping = .wrap
        words.maxLines = 0
        plain.content = L10n.string("Manage harnesses")
        view.children.append(words)
        for button in [plain, prominent] {
            button.verticalAlignment = .center
            button.click.addHandler { [weak self] _, _ in self?.onManageHarnesses?() }
            view.children.append(button)
        }
        view.margin = Thickness(left: 0, top: 0, right: 0, bottom: 12)
        fit(width: Self.narrow)
        show(nil)
    }

    func show(_ need: Need?) {
        view.visibility = need == nil ? .collapsed : .visible
        guard let need else { return }
        words.text = need.words
        prominent.visibility = need == .connection ? .visible : .collapsed
        plain.visibility = need == .connection ? .collapsed : .visible
    }

    func fit(width: Double) {
        let isNarrow = width < Self.narrow
        view.orientation = isNarrow ? .vertical : .horizontal
        view.spacing = isNarrow ? 6 : 10
        words.maxWidth = isNarrow ? .infinity : width - Self.buttonRoom
    }
}

@MainActor
enum NewTaskParts {
    static func harnessControl(_ harness: HarnessKind?, name: String?, choices: [(kind: HarnessKind, name: String)],
                               manage: (@MainActor () -> Void)? = nil,
                               choose: @escaping @MainActor (HarnessKind) -> Void) -> Button {
        let button = Button()
        ComposerParts.styleFlat(button)
        button.height = ComposerParts.controlHeight
        button.padding = Thickness(left: 7, top: 0, right: 7, bottom: 0)
        button.verticalAlignment = .center
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = 5
        if let harness, let icon = HarnessIcon.element(for: harness) {
            icon.verticalAlignment = .center
            row.children.append(icon)
        }
        row.children.append(ComposerParts.label(name ?? L10n.string("Choose harness"), color: WindowsTheme.text))
        row.children.append(ComposerParts.glyph(ComposerParts.Glyph.chevronDown, size: 8, color: WindowsTheme.text))
        button.content = row
        try? AutomationProperties.setName(button, L10n.string("Harness"))
        try? ToolTipService.setToolTip(button, name ?? L10n.string("No available harnesses"))
        let menu = MenuFlyout()
        menu.placement = .top
        for choice in choices {
            let item = RadioMenuFlyoutItem()
            item.text = choice.name
            item.groupName = "harness"
            item.isChecked = choice.kind == harness
            if let icon = HarnessIcon.element(for: choice.kind) { item.icon = icon }
            let kind = choice.kind
            item.click.addHandler { _, _ in choose(kind) }
            menu.items.append(item)
        }
        if let manage {
            if choices.isEmpty {
                let none = ComposerParts.menuItem(L10n.string("No available harnesses")) {}
                none.isEnabled = false
                menu.items.append(none)
            }
            menu.items.append(MenuFlyoutSeparator())
            menu.items.append(ComposerParts.menuItem(L10n.string("Manage harnesses"), action: manage))
        }
        if !choices.isEmpty || manage != nil { button.flyout = menu }
        return button
    }

    static func folderControl(_ folders: [URL], chosen: URL, choose: @escaping @MainActor (URL) -> Void) -> Button {
        let title = L10n.string("Primary folder"), name = chosen.lastPathComponent
        let button = ComposerParts.control(title: name, glyph: ComposerParts.Glyph.place, chevron: true,
                                           name: title + ", " + name) { $0.title.maxWidth = 120 }
        try? ToolTipService.setToolTip(button, title)
        let menu = MenuFlyout()
        menu.placement = .top
        for folder in folders {
            let item = RadioMenuFlyoutItem()
            item.text = folder.lastPathComponent
            item.groupName = "folder"
            item.isChecked = Project.isSamePath(folder, chosen)
            item.click.addHandler { _, _ in choose(folder) }
            menu.items.append(item)
        }
        button.flyout = menu
        return button
    }

    static func worktreeControl(startsInNew: Bool, choose: @escaping @MainActor (Bool) -> Void) -> Button {
        let title = L10n.string(startsInNew ? "New worktree" : "Local")
        let button = ComposerParts.control(title: title, glyph: startsInNew ? RailCards.Glyph.branch : RailCards.Glyph.computer,
                                           chevron: true, name: L10n.string("Where to run") + ", " + title)
        try? ToolTipService.setToolTip(button, L10n.string("Select where to run the task"))
        let menu = MenuFlyout()
        menu.placement = .top
        for (words, value) in [("Work locally", false), ("New worktree", true)] {
            let item = RadioMenuFlyoutItem()
            item.text = L10n.string(words)
            item.groupName = "worktree"
            item.isChecked = value == startsInNew
            item.click.addHandler { _, _ in choose(value) }
            menu.items.append(item)
        }
        button.flyout = menu
        return button
    }

    static func recentRow(_ session: SessionRecord, place: String,
                          open: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        ComposerParts.styleFlat(button, radius: 8)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.padding = Thickness(left: 10, top: 6, right: 10, bottom: 6)
        button.minHeight = 48
        let row = Grid()
        row.columnSpacing = 11
        for width in [GridLength(value: 24, gridUnitType: .pixel), GridLength(value: 1, gridUnitType: .star),
                      GridLength(value: 0, gridUnitType: .auto), GridLength(value: 0, gridUnitType: .auto)] {
            let column = ColumnDefinition()
            column.width = width
            row.columnDefinitions.append(column)
        }
        if let icon = HarnessIcon.element(for: session.harness) {
            icon.verticalAlignment = .center
            icon.horizontalAlignment = .center
            row.children.append(icon)
        }
        let words = StackPanel()
        words.spacing = 2
        words.verticalAlignment = .center
        words.children.append(ComposerParts.label(session.title, size: 14, color: WindowsTheme.text))
        words.children.append(ComposerParts.label("\(place) · \(session.harness.displayName)", size: 12, weight: 400))
        try? Grid.setColumn(words, 1)
        row.children.append(words)
        let state = ComposerParts.label(session.status.displayName, size: 12,
                                        color: session.status == .failed ? ComposerParts.red : WindowsTheme.secondaryText,
                                        weight: 400)
        try? Grid.setColumn(state, 2)
        row.children.append(state)
        let chevron = ComposerParts.glyph("\u{E76C}", size: 10, color: WindowsTheme.tertiaryText)
        try? Grid.setColumn(chevron, 3)
        row.children.append(chevron)
        button.content = row
        try? AutomationProperties.setName(button, session.title)
        button.click.addHandler { _, _ in open() }
        return button
    }
}
