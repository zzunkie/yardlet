import Foundation
import Observation
import UWP
import WinUI

@MainActor
@Observable
final class SidebarGroupingStore {
    static let shared = SidebarGroupingStore()
    @ObservationIgnored private let defaults: UserDefaults
    var grouping: SidebarGrouping {
        didSet { if grouping != oldValue { defaults.set(grouping.rawValue, forKey: SidebarGrouping.defaultsKey) } }
    }

    init(defaults: UserDefaults = .yardlet) {
        self.defaults = defaults
        grouping = defaults.string(forKey: SidebarGrouping.defaultsKey).flatMap(SidebarGrouping.init(rawValue:)) ?? .project
    }
}

@MainActor
final class SidebarGroupingButton {
    let view = Border()
    private let button = Button()
    var isAvailable = true {
        didSet {
            guard isAvailable != oldValue else { return }
            button.isEnabled = isAvailable
            button.opacity = isAvailable ? 1 : 0.5
            let reason = isAvailable ? nil : L10n.string("Turn off the activity view to group tasks")
            try? ToolTipService.setToolTip(view, reason)
            try? AutomationProperties.setHelpText(button, reason ?? "")
        }
    }

    func showValue() {
        try? AutomationProperties.setItemStatus(button, SidebarGroupingStore.shared.grouping.title)
    }

    init() {
        view.background = SidebarStyle.clear
        view.child = button
        SidebarStyle.stylePlain(button)
        button.width = 28
        button.height = SidebarStyle.rowHeight
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.horizontalContentAlignment = .center
        button.content = SidebarStyle.glyph("\u{E71C}", size: 12, color: WindowsTheme.secondaryText)
        let menu = MenuFlyout()
        menu.opening.addHandler { sender, _ in
            guard let menu = sender as? MenuFlyout else { return }
            Self.fill(menu)
        }
        Self.fill(menu)
        button.flyout = menu
        let title = L10n.string("Group by")
        try? AutomationProperties.setName(button, title)
        try? ToolTipService.setToolTip(button, title)
    }

    private static func fill(_ menu: MenuFlyout) {
        menu.items.clear()
        let title = MenuFlyoutItem()
        title.text = L10n.string("Group by")
        title.isEnabled = false
        menu.items.append(title)
        for grouping in SidebarGrouping.allCases {
            let item = RadioMenuFlyoutItem()
            item.text = grouping.title
            item.groupName = SidebarGrouping.defaultsKey
            item.isChecked = SidebarGroupingStore.shared.grouping == grouping
            item.click.addHandler { _, _ in SidebarGroupingStore.shared.grouping = grouping }
            menu.items.append(item)
        }
    }
}

@MainActor
final class SidebarStateGroup {
    let key: String
    let view = StackPanel()
    let list = SidebarList()
    var onToggle: () -> Void = {}
    var onShowMore: () -> Void = {}
    private let header = Button()
    private let name = SidebarStyle.label("")
    private let caret = SidebarStyle.glyph("\u{E76C}", size: 8, color: WindowsTheme.secondaryText)
    private let more = Button()
    private var isCollapsed = false
    private var isHovering = false

    init(key: String) {
        self.key = key
        let words = Grid()
        SidebarStyle.least(SidebarStyle.headerHeight, of: words)
        SidebarStyle.columns(words, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star])
        words.children.append(name)
        caret.margin = Thickness(left: 4, top: 1, right: 0, bottom: 0)
        caret.verticalAlignment = .center
        try? Grid.setColumn(caret, 1)
        words.children.append(caret)
        SidebarStyle.stylePlain(header)
        _ = header.resources?.insert("ButtonBackgroundPointerOver", SidebarStyle.clear)
        header.padding = Thickness(left: SidebarStyle.labelLeading - SidebarStyle.rowInset, top: 0,
                                   right: SidebarStyle.rowTrailingPadding, bottom: 0)
        header.margin = Thickness(left: SidebarStyle.rowInset, top: 4, right: SidebarStyle.rowInset, bottom: 0)
        header.content = words
        try? AutomationProperties.setHeadingLevel(header, .level2)
        header.click.addHandler { [weak self] _, _ in self?.onToggle() }
        header.pointerEntered.addHandler { [weak self] _, _ in self?.hover(true) }
        header.pointerExited.addHandler { [weak self] _, _ in self?.hover(false) }
        view.children.append(header)
        view.children.append(list.view)
        TaskSidebar.showMore(in: more)
        more.margin = Thickness(left: SidebarStyle.rowInset, top: 0, right: SidebarStyle.rowInset, bottom: 0)
        more.click.addHandler { [weak self] _, _ in self?.onShowMore() }
        view.children.append(more)
    }

    func show(title: String, isCollapsed: Bool, hiddenRowCount: Int) {
        name.text = title
        self.isCollapsed = isCollapsed
        SidebarStyle.showCaret(caret, isCollapsed: isCollapsed, isHovering: isHovering)
        list.view.visibility = isCollapsed ? .collapsed : .visible
        view.padding = Thickness(left: 0, top: 0, right: 0, bottom: isCollapsed ? 0 : 8)
        more.visibility = hiddenRowCount > 0 ? .visible : .collapsed
        let state = L10n.string(isCollapsed ? "Collapsed" : "Expanded")
        try? AutomationProperties.setName(header, title)
        try? AutomationProperties.setItemStatus(header, state)
    }

    private func hover(_ isOver: Bool) {
        isHovering = isOver
        name.foreground = (isOver ? WindowsTheme.text : WindowsTheme.secondaryText).brush
        SidebarStyle.showCaret(caret, isCollapsed: isCollapsed, isHovering: isOver)
    }
}
