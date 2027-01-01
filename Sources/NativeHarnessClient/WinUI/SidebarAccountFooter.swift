import Foundation
import UWP
import WinUI

@MainActor
struct SidebarAccountSource {
    var identity = SidebarAccountIdentity(fullName: NSFullUserName(), userName: NSUserName())
    var menu: () -> SidebarAccountMenu
    var checkUsage: () async -> Void = {}
    var newWindow: (() -> Void)?
    var sendFeedback: (() -> Void)?
    var update: () -> MenuBarMenu.UpdateLine? = { nil }
    var onSelect: (SidebarAccountMenu.Destination) -> Void
}

@MainActor
final class SidebarAccountFooter {
    private static let height: Double = 32
    private static let markSize: Double = 20
    private static let markFill = ThemeColor(light: .ink(0.1), dark: .paper(0.1), design: \.fill)

    let view = StackPanel()
    private let row = Grid()
    private let strip: SidebarUpdateStrip
    private let source: SidebarAccountSource
    private let account = Button()
    private let feedback = Button()
    private let settings = Button()
    private var generation = 0

    init(source: SidebarAccountSource) {
        self.source = source
        strip = SidebarUpdateStrip(read: source.update, onRestart: { source.onSelect(.installUpdate) })
        view.children.append(strip.view)
        view.children.append(row)
        row.margin = Thickness(left: SidebarStyle.rowInset, top: 1, right: SidebarStyle.rowInset, bottom: 1)
        row.columnSpacing = 2
        let bellColumns: Int32 = SidebarTitlePlace().hasBell ? 0 : 1
        SidebarStyle.columns(row, [SidebarStyle.star] + Array(repeating: SidebarStyle.auto, count: 2 + Int(bellColumns)))
        makeAccount()
        make(settings, glyph: SettingsStyle.glyph(.general), name: L10n.string("Settings"),
             column: 1 + bellColumns) { [weak self] in
            self?.source.onSelect(.settings)
        }
        make(feedback, glyph: ConversationStyle.Glyph.message, name: L10n.string("Send Feedback"),
             column: 2 + bellColumns) { [weak self] in
            self?.source.sendFeedback?()
        }
        feedback.visibility = source.sendFeedback == nil ? .collapsed : .visible
    }

    func take(bell: Button) { Self.take(bell, in: row) }

    static func take(_ bell: Button, in row: Grid) {
        guard !SidebarTitlePlace().hasBell else { return }
        bell.verticalAlignment = .center
        try? Grid.setColumn(bell, 1)
        row.children.insertAt(1, bell)
    }

    func choose(_ place: SidebarPlace?) {
        settings.background = place == .settings ? WindowsTheme.selectedFill.brush : SidebarStyle.clear
        try? AutomationProperties.setItemStatus(settings, place == .settings ? L10n.string("Selected") : "")
    }

    private func makeAccount() {
        SidebarStyle.stylePlain(account)
        SidebarStyle.least(Self.height, of: account)
        account.padding = Thickness(left: 0, top: 0, right: SidebarStyle.rowTrailingPadding, bottom: 0)
        let content = Grid()
        SidebarStyle.columns(content, [SidebarStyle.pixels(SidebarStyle.gutterWidth), SidebarStyle.star, SidebarStyle.auto])
        content.children.append(makeMark())
        let name = SidebarStyle.label(source.identity.name, size: SidebarStyle.titleFontSize)
        name.textTrimming = .characterEllipsis
        name.verticalAlignment = .center
        try? Grid.setColumn(name, 1)
        content.children.append(name)
        let arrows = StackPanel()
        arrows.verticalAlignment = .center
        for code in ["\u{E70E}", "\u{E70D}"] {
            arrows.children.append(SidebarStyle.glyph(code, size: 6, color: WindowsTheme.tertiaryText))
        }
        try? Grid.setColumn(arrows, 2)
        content.children.append(arrows)
        account.content = content
        Self.brighten(account) { name.foreground = $0.brush }
        try? ToolTipService.setToolTip(account, source.identity.name)
        try? AutomationProperties.setName(account, L10n.format("Account menu, %@", source.identity.name))
        account.click.addHandler { [weak self] _, _ in self?.open() }
        row.children.append(account)
    }

    private func makeMark() -> Border {
        let mark = Border()
        mark.width = Self.markSize
        mark.height = Self.markSize
        mark.cornerRadius = ConversationStyle.corners(Self.markSize / 2)
        mark.background = Self.markFill.brush
        mark.horizontalAlignment = .center
        mark.verticalAlignment = .center
        let initial = source.identity.initial
        let sign: FrameworkElement = initial.isEmpty
            ? SidebarStyle.glyph("\u{E77B}", size: 10, color: WindowsTheme.secondaryText)
            : SidebarStyle.label(initial, size: 10.5, semibold: true)
        (sign as? TextBlock)?.isTextScaleFactorEnabled = false
        (sign as? FontIcon)?.isTextScaleFactorEnabled = false
        sign.horizontalAlignment = .center
        sign.verticalAlignment = .center
        mark.child = sign
        return mark
    }

    private func make(_ button: Button, glyph: String, name: String, column: Int32, _ action: @escaping @MainActor () -> Void) {
        Self.dress(button, glyph: glyph, name: name, height: Self.height, action)
        try? Grid.setColumn(button, column)
        row.children.append(button)
    }

    static func dress(_ button: Button, glyph: String, name: String, height: Double, _ action: @escaping @MainActor () -> Void) {
        SidebarStyle.stylePlain(button)
        button.width = 30
        button.height = height
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.horizontalContentAlignment = .center
        let mark = SidebarStyle.glyph(glyph, size: 13, color: WindowsTheme.secondaryText)
        button.content = mark
        brighten(button) { mark.foreground = $0.brush }
        try? ToolTipService.setToolTip(button, name)
        try? AutomationProperties.setName(button, name)
        button.click.addHandler { _, _ in action() }
    }

    private static func brighten(_ button: Button, _ paint: @escaping @MainActor (ThemeColor) -> Void) {
        button.pointerEntered.addHandler { _, _ in paint(WindowsTheme.text) }
        button.pointerExited.addHandler { _, _ in paint(WindowsTheme.secondaryText) }
    }

    private func open() {
        generation += 1
        let current = generation
        let flyout = DesignMenus.menu(of: .sidebarRows)
        flyout.placement = .topEdgeAlignedLeft
        let content = source.menu()
        let items = fill(flyout, with: content)
        flyout.closed.addHandler { [weak self] _, _ in self?.generation += 1 }
        try? flyout.showAt(account)
        Task { [weak self] in
            await self?.source.checkUsage()
            guard let self, self.generation == current else { return }
            let checked = self.source.menu()
            guard checked != content else { return }
            if checked.items.map(\.destination) == content.items.map(\.destination) {
                for (entry, item) in zip(checked.items, items) { Self.write(entry, to: item) }
            } else {
                _ = self.fill(flyout, with: checked)
            }
        }
    }

    private func fill(_ flyout: MenuFlyout, with content: SidebarAccountMenu) -> [MenuFlyoutItem] {
        flyout.items.clear()
        var items: [MenuFlyoutItem] = []
        if let newWindow = source.newWindow {
            flyout.items.append(ComposerParts.menuItem(L10n.string("New window"), glyph: "\u{E78B}",
                                                       keys: WindowsShortcut.newWindow.keys) { newWindow() })
        }
        for section in content.sections {
            if flyout.items.size > 0 { flyout.items.append(MenuFlyoutSeparator()) }
            if let title = section.title {
                flyout.items.append(Self.heading(title))
            }
            for entry in section.items {
                let item = item(entry)
                flyout.items.append(item)
                items.append(item)
            }
        }
        return items
    }

    private func item(_ entry: SidebarAccountMenu.Item) -> MenuFlyoutItem {
        Self.item(entry) { [weak self] in self?.source.onSelect($0) }
    }

    static func item(_ entry: SidebarAccountMenu.Item,
                     onSelect: @escaping @MainActor (SidebarAccountMenu.Destination) -> Void) -> MenuFlyoutItem {
        let item = ComposerParts.menuItem(entry.title, glyph: glyph(entry.destination),
                                          keys: entry.destination == .settings ? WindowsShortcut.settings.keys : nil) {
            onSelect(entry.destination)
        }
        if let harness = entry.harness { item.icon = HarnessIcon.element(for: harness) }
        write(entry, to: item)
        return item
    }

    static func heading(_ title: String) -> MenuFlyoutItem {
        let heading = MenuFlyoutItem()
        heading.text = title
        heading.isEnabled = false
        return heading
    }

    private static func write(_ entry: SidebarAccountMenu.Item, to item: MenuFlyoutItem) {
        item.text = [entry.title, entry.subtitle].compactMap { $0 }.joined(separator: "\n")
        if case .accountUsage = entry.destination {
            try? ToolTipService.setToolTip(item, entry.help)
        } else if let help = entry.help {
            HoverHint.show(help, on: item)
        }
        item.isEnabled = entry.isEnabled
    }

    private static func glyph(_ destination: SidebarAccountMenu.Destination) -> String? {
        switch destination {
        case .settings: SettingsStyle.glyph(.general)
        case let .settingsSection(section): SettingsStyle.glyph(section)
        case .usage: "\u{EC4A}"
        case .addAccount: "\u{E8FA}"
        case .archivedTasks: "\u{E7B8}"
        case .taskResourceUsage: "\u{E950}"
        case .importConversation: "\u{E8B5}"
        case .importFromOtherApps: "\u{E8B6}"
        case .refreshFromOtherApps: "\u{E72C}"
        case .installUpdate, .checkForUpdates: "\u{E896}"
        case .updateWaiting: "\u{E823}"
        case .cancelUpdateWait: "\u{E711}"
        case .accountUsage: nil
        }
    }
}
