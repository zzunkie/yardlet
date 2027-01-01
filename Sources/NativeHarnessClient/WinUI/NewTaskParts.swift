import Foundation
import UWP
import WinUI

@MainActor
final class NewTaskGuidance {
    let view = StackPanel()
    var onManageHarnesses: (() -> Void)?
    private let words = ComposerParts.label("", weight: 400)
    private let plain = ConversationStyle.grayButton(L10n.string("Manage harnesses")) {}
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
        WholeWords.wrap(words)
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
        WholeWords.show(need.words, in: words)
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
    static let chipSpacing: Double = 7

    static func harnessControl(_ harness: HarnessKind?, name: String?, choices: [(kind: HarnessKind, name: String)],
                               manage: (@MainActor () -> Void)? = nil,
                               choose: @escaping @MainActor (HarnessKind) -> Void) -> Button {
        let button = Button()
        ComposerParts.styleFlat(button)
        SidebarStyle.least(ComposerParts.controlHeight, of: button)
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
        ComposerParts.showValue(name ?? L10n.string("No available harnesses"), of: button)
        try? ToolTipService.setToolTip(button, name ?? L10n.string("No available harnesses"))
        let menu = DesignMenus.menu(of: .home)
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

    static func destinationControl(_ place: String, isChat: Bool, menu: MenuFlyout) -> Button {
        let title = L10n.string("New task")
        let button = ComposerParts.control(title: title, detail: place, glyph: isChat ? "\u{E8BD}" : ComposerParts.Glyph.folder,
                                           chevron: true, name: title, look: .place(.shown)) { label in
            label.title.foreground = WindowsTheme.text.brush
            label.detail.foreground = WindowsTheme.secondaryText.brush
            label.detail.maxWidth = TextScale.shared.value.width(160, holding: 13)
        }
        ComposerParts.showValue(place, of: button)
        try? ToolTipService.setToolTip(button, place)
        button.flyout = menu
        return button
    }

    static func folderControl(_ folders: [URL], chosen: URL, choose: @escaping @MainActor (URL) -> Void) -> Button {
        let title = L10n.string("Primary folder"), name = chosen.lastPathComponent
        let button = ComposerParts.control(title: name, glyph: ComposerParts.Glyph.place, chevron: true,
                                           name: title + ", " + name) { $0.title.maxWidth = 120 }
        try? ToolTipService.setToolTip(button, title)
        let menu = DesignMenus.menu(of: .home)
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
        HoverHint.show(L10n.string("Select where to run the task"), on: button)
        let menu = DesignMenus.menu(of: .home)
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
}
