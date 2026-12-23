import Foundation
import UWP
import WinUI

@MainActor
enum BrowserStartPageView {
    struct Site: Equatable {
        let address: String
        let title: String
        var icon: Data?
    }

    struct Actions {
        var open: @MainActor (String) -> Void
        var removePage: @MainActor (String) -> Void
        var removeSite: @MainActor (String) -> Void
    }

    static let pageCount = 6
    static let siteCount = 8
    private static let columns = 4

    static func make(pages: [Site], sites: [Site], _ actions: Actions) -> UIElement {
        guard !pages.isEmpty || !sites.isEmpty else { return BrowserPanelParts.covering(empty()) }
        let stack = StackPanel()
        stack.spacing = 22
        stack.maxWidth = 552
        stack.verticalAlignment = .center
        stack.padding = Thickness(left: 16, top: 28, right: 16, bottom: 28)
        if !pages.isEmpty {
            let list = section(L10n.string("Pages in this task"))
            for page in pages { list.children.append(row(page, actions)) }
            stack.children.append(list)
        }
        if !sites.isEmpty {
            let list = section(L10n.string("Frequently visited"))
            list.children.append(grid(sites, actions))
            stack.children.append(list)
        }
        let scroller = ScrollViewer()
        scroller.content = stack
        return BrowserPanelParts.covering(scroller)
    }

    private static func empty() -> UIElement {
        let stack = StackPanel()
        stack.spacing = 10
        stack.verticalAlignment = .center
        stack.horizontalAlignment = .center
        stack.children.append(ComposerParts.glyph("\u{E774}", size: 22))
        let words = ConversationStyle.text(L10n.string("Enter an address to open a page"), size: ConversationStyle.calloutSize, semibold: true)
        words.textAlignment = .center
        stack.children.append(words)
        return stack
    }

    private static func section(_ title: String) -> StackPanel {
        let list = StackPanel()
        list.spacing = 2
        let heading = ComposerParts.label(title, size: 12)
        heading.margin = Thickness(left: 10, top: 0, right: 0, bottom: 4)
        list.children.append(heading)
        return list
    }

    private static func icon(_ site: Site, size: Double) -> UIElement {
        if let icon = site.icon, !icon.isEmpty { return PackagedImage.element(icon, size: size) }
        let name = BrowserAddressHistory.site(of: site.address) ?? site.address
        let letter = ComposerParts.label(name.first.map { String($0).uppercased() } ?? "?", size: size * 0.8, weight: 500)
        letter.horizontalAlignment = .center
        return letter
    }

    private static func row(_ page: Site, _ actions: Actions) -> UIElement {
        let line = Grid()
        line.columnSpacing = 10
        SidebarStyle.columns(line, [SidebarStyle.pixels(16), SidebarStyle.star, SidebarStyle.auto])
        line.children.append(icon(page, size: 14))
        let title = ComposerParts.label(page.title, size: 13, color: WindowsTheme.text)
        try? Grid.setColumn(title, 1)
        line.children.append(title)
        let address = ComposerParts.label(BrowserAddressHistory.site(of: page.address) ?? page.address, size: 12, color: WindowsTheme.tertiaryText)
        address.maxWidth = 180
        try? Grid.setColumn(address, 2)
        line.children.append(address)
        let button = button(line, page, actions.open)
        button.height = 32
        button.padding = Thickness(left: 10, top: 0, right: 10, bottom: 0)
        button.contextFlyout = menu(L10n.string("Remove from list")) { actions.removePage(page.address) }
        return button
    }

    private static func grid(_ sites: [Site], _ actions: Actions) -> UIElement {
        let grid = Grid()
        grid.columnSpacing = 4
        grid.rowSpacing = 4
        SidebarStyle.columns(grid, Array(repeating: SidebarStyle.star, count: columns))
        for _ in 0..<((sites.count + columns - 1) / columns) {
            let row = RowDefinition()
            row.height = SidebarStyle.auto
            grid.rowDefinitions.append(row)
        }
        for (index, site) in sites.enumerated() {
            let tile = tile(site, actions)
            try? Grid.setColumn(tile, Int32(index % columns))
            try? Grid.setRow(tile, Int32(index / columns))
            grid.children.append(tile)
        }
        return grid
    }

    private static func tile(_ site: Site, _ actions: Actions) -> Button {
        let stack = StackPanel()
        stack.spacing = 8
        let circle = Border()
        circle.width = 40
        circle.height = 40
        circle.cornerRadius = ComposerParts.corners(20)
        circle.background = WindowsTheme.subtleFill.brush
        circle.horizontalAlignment = .center
        circle.child = icon(site, size: 20)
        stack.children.append(circle)
        let title = ComposerParts.label(site.title, size: 12, color: WindowsTheme.text)
        title.horizontalAlignment = .center
        stack.children.append(title)
        let button = button(stack, site, actions.open)
        button.padding = Thickness(left: 6, top: 10, right: 6, bottom: 10)
        button.contextFlyout = menu(L10n.string("Remove from history")) { actions.removeSite(site.address) }
        return button
    }

    private static func button(_ content: UIElement, _ site: Site, _ open: @escaping @MainActor (String) -> Void) -> Button {
        let button = Button()
        ComposerParts.styleFlat(button, radius: 8)
        button.content = content
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        try? AutomationProperties.setName(button, site.title)
        try? ToolTipService.setToolTip(button, site.address)
        button.click.addHandler { _, _ in open(site.address) }
        return button
    }

    private static func menu(_ title: String, _ remove: @escaping @MainActor () -> Void) -> MenuFlyout {
        let menu = MenuFlyout()
        menu.items.append(TaskActions.item(title, action: remove))
        return menu
    }
}
