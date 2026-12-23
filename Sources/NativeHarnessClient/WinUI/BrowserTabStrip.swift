import Foundation
import UWP
import WinUI

@MainActor
final class BrowserTabStrip {
    struct Item: Equatable {
        let key: UUID
        var title: String
        var address: String?
        var favicon: Data?
        var isLoading = false
        var isShown = false
        var isOpen = false
        var isMuted = false
        var isPlaying = false
        var isWaiting = false
    }

    enum Action {
        case show, close, closeOthers, closeToTheRight, newToTheRight, reload, duplicate, copyAddress, openOutside
        case mute(Bool)
    }

    let view = Grid()
    var perform: (Action, UUID) -> Void = { _, _ in }
    var addTab: () -> Void = {}
    var closePanel: () -> Void = {}
    private let row = StackPanel()
    private let scroller = ScrollViewer()
    private var items: [Item] = []

    init() {
        view.height = 34
        view.padding = Thickness(left: 8, top: 0, right: 8, bottom: 0)
        view.columnSpacing = 2
        SidebarStyle.columns(view, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        row.orientation = .horizontal
        row.spacing = 2
        scroller.content = row
        scroller.horizontalScrollMode = .enabled
        scroller.horizontalScrollBarVisibility = .hidden
        scroller.verticalScrollMode = .disabled
        scroller.verticalScrollBarVisibility = .disabled
        try? AutomationProperties.setName(row, L10n.string("Browser"))
        view.children.append(scroller)
        let add = Self.button("\u{E710}", name: L10n.string("New Tab"))
        WindowsShortcutPreferences.follow { [weak self] in
            guard self != nil else { return false }
            try? ToolTipService.setToolTip(add, WindowsShortcut.browserNew.named(L10n.string("New Tab")))
            return true
        }
        add.click.addHandler { [weak self] _, _ in self?.addTab() }
        try? Grid.setColumn(add, 1)
        view.children.append(add)
        let close = Self.button("\u{E711}", name: L10n.string("Close panel"))
        close.click.addHandler { [weak self] _, _ in self?.closePanel() }
        try? Grid.setColumn(close, 3)
        view.children.append(close)
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
    }

    func show(_ items: [Item]) {
        guard items != self.items else { return }
        let shownBefore = self.items.first(where: \.isShown)?.key
        self.items = items
        row.children.clear()
        for item in items { row.children.append(element(item)) }
        guard let shown = items.firstIndex(where: \.isShown), items[shown].key != shownBefore,
              let element = row.children.getAt(UInt32(shown)) else { return }
        try? element.startBringIntoView()
    }

    private func fit() {
        scroller.maxWidth = max(0, view.actualWidth - 16 - 2 * 30)
    }

    private static func button(_ glyph: String, name: String) -> Button {
        let button = ComposerParts.iconButton(glyph, name: name, size: 11, foreground: WindowsTheme.secondaryText, fill: nil,
                                              radius: 7)
        button.width = 26
        button.height = 26
        return button
    }

    private func element(_ item: Item) -> UIElement {
        let tab = StackPanel()
        tab.orientation = .horizontal
        tab.verticalAlignment = .center
        tab.cornerRadius = ComposerParts.corners(6)
        tab.background = item.isShown ? WindowsTheme.selectedFill.brush : SidebarStyle.clear
        let words = StackPanel()
        words.orientation = .horizontal
        words.spacing = 6
        words.children.append(mark(item))
        let title = ComposerParts.label(item.title, size: 12, color: item.isShown ? WindowsTheme.text : WindowsTheme.secondaryText)
        title.maxWidth = 140
        words.children.append(title)
        if item.isMuted || item.isPlaying {
            words.children.append(ComposerParts.glyph(item.isMuted ? "\u{E74F}" : "\u{E767}", size: 11))
        }
        if item.isWaiting { words.children.append(ComposerParts.glyph(ComposerParts.Glyph.warning, size: 11, color: ComposerParts.orange)) }
        let button = Button()
        ComposerParts.styleFlat(button)
        button.height = 26
        button.padding = Thickness(left: 8, top: 0, right: 4, bottom: 0)
        button.content = words
        try? AutomationProperties.setName(button, item.title)
        try? AutomationProperties.setItemStatus(button, item.isShown ? L10n.string("Selected") : "")
        try? ToolTipService.setToolTip(button, [item.title, item.address ?? ""].filter { !$0.isEmpty }.joined(separator: "\n"))
        let key = item.key
        button.click.addHandler { [weak self] _, _ in self?.perform(.show, key) }
        let close = ComposerParts.iconButton("\u{E711}", name: L10n.string("Close tab"), size: 9,
                                             foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
        close.width = 22
        close.height = 22
        close.click.addHandler { [weak self] _, _ in self?.perform(.close, key) }
        tab.children.append(button)
        tab.children.append(close)
        tab.contextFlyout = menu(item)
        tab.pointerPressed.addHandler { [weak self] sender, args in
            guard let self, let args, let tab = sender as? UIElement, let point = try? args.getCurrentPoint(tab),
                  point.properties.isMiddleButtonPressed else { return }
            args.handled = true
            self.perform(.close, key)
        }
        return tab
    }

    private func mark(_ item: Item) -> UIElement {
        if item.isLoading { return ConversationStyle.spinner(size: 12) }
        if let favicon = item.favicon, !favicon.isEmpty { return PackagedImage.element(favicon, size: 14) }
        return ComposerParts.glyph("\u{E774}", size: 12)
    }

    private func menu(_ item: Item) -> MenuFlyout {
        let menu = MenuFlyout(), key = item.key
        let index = items.firstIndex { $0.key == key } ?? 0
        func add(_ title: String, enabled: Bool = true, _ action: Action) {
            let entry = TaskActions.item(L10n.string(title)) { [weak self] in self?.perform(action, key) }
            entry.isEnabled = enabled
            menu.items.append(entry)
        }
        add("New Tab to the Right", .newToTheRight)
        add("Reload", enabled: item.isOpen, .reload)
        add("Duplicate", .duplicate)
        if item.isOpen { add(item.isMuted ? "Unmute Tab" : "Mute Tab", .mute(!item.isMuted)) }
        if BrowserTabAddress.copiable(item.address) != nil { add("Copy URL", .copyAddress) }
        if BrowserTabAddress.external(item.address) != nil { add("Open in External Browser", .openOutside) }
        menu.items.append(MenuFlyoutSeparator())
        add("Close Tab", .close)
        add("Close Other Tabs", enabled: items.count > 1, .closeOthers)
        add("Close Tabs to the Right", enabled: index + 1 < items.count, .closeToTheRight)
        return menu
    }
}
