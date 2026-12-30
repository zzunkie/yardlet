import Foundation
import UWP
import WinUI

@MainActor
final class PanelPicker {
    struct Choice {
        let title: String
        let isOn: Bool
        let pick: @MainActor () -> Void
    }

    let button = ConversationStyle.grayButton("") {}
    private let name: String
    private let folder = ComposerParts.label("", size: ConversationStyle.captionSize, color: WindowsTheme.text, weight: 400)
    private let words = ComposerParts.label("", size: ConversationStyle.captionSize, color: WindowsTheme.text, weight: 400)
    private let menu = MenuFlyout()
    private let choices: @MainActor () -> [Choice]
    private var shown: [Choice] = []
    private var items: [ToggleMenuFlyoutItem] = []
    private lazy var pages = PagedChoices(name, choices: choices)
    private var showsPages = false

    init(_ name: String, limit: Double = 160, showsPath: Bool = false, choices: @escaping @MainActor () -> [Choice]) {
        self.name = name
        self.choices = choices
        SidebarStyle.least(ComposerParts.controlHeight, of: button)
        button.minWidth = 0
        button.padding = Thickness(left: 8, top: 0, right: 8, bottom: 0)
        button.verticalAlignment = .center
        button.horizontalContentAlignment = .stretch
        let title = Grid(), row = Grid(), chevron = ConversationStyle.icon("\u{E70D}", size: 8)
        title.horizontalAlignment = .left
        title.children.append(words)
        if showsPath {
            SidebarStyle.columns(title, [SidebarStyle.star, SidebarStyle.auto])
            title.children.append(folder)
            try? Grid.setColumn(words, 1)
            button.sizeChanged.addHandler { [weak self] _, change in
                guard let self, let change else { return }
                self.words.maxWidth = max(40, Double(change.newSize.width) - 32)
            }
        } else {
            words.maxWidth = limit
        }
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        row.columnSpacing = 6
        row.children.append(title)
        try? Grid.setColumn(chevron, 1)
        row.children.append(chevron)
        button.content = row
        menu.placement = .bottomEdgeAlignedLeft
        menu.items.append(MenuFlyoutItem())
        menu.opening.addHandler { [weak self] _, _ in self?.fill() }
        button.flyout = menu
    }

    func show(_ title: String?, help: String? = nil) {
        button.visibility = title == nil ? .collapsed : .visible
        guard let title else { return }
        words.text = title
        describe(title, help: help ?? name)
    }

    func hold(_ isHeld: Bool) {
        if !isHeld || button.focusState == .unfocused { button.isEnabled = !isHeld }
    }

    func show(path: String, of count: Int) {
        let needsPages = count > PagedChoices.page
        if needsPages != showsPages {
            showsPages = needsPages
            button.flyout = needsPages ? pages.flyout : menu
        }
        let slash = path.lastIndex(of: "/")
        folder.text = slash.map { String(path[..<$0]) } ?? ""
        words.text = slash.map { String(path[$0...]) } ?? path
        describe(path, help: path)
    }

    private func describe(_ title: String, help: String) {
        try? AutomationProperties.setName(button, "\(name), \(title)")
        HoverHint.show(help, on: button)
    }

    private func fill() {
        let next = choices()
        let isNew = next.map(\.title) != shown.map(\.title)
        shown = next
        if isNew || items.isEmpty {
            menu.items.clear()
            items = next.indices.map { item(at: $0) }
            for item in items { menu.items.append(item) }
        }
        for (item, choice) in zip(items, next) where item.isChecked != choice.isOn { item.isChecked = choice.isOn }
    }

    private func item(at index: Int) -> ToggleMenuFlyoutItem {
        let item = ToggleMenuFlyoutItem()
        item.text = shown[index].title
        item.click.addHandler { [weak self] _, _ in
            guard let self, self.shown.indices.contains(index) else { return }
            self.shown[index].pick()
        }
        return item
    }
}
