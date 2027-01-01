import Foundation
import UWP
import WinUI

@MainActor
final class SidebarTabRow {
    private typealias Metrics = DesignSidebarMetrics

    let view = Border()
    var onChoose: @MainActor (SidebarTab, _ byKey: Bool) -> Void = { _, _ in }
    var onSet: @MainActor (SidebarTab, Bool) -> Void = { _, _ in }
    var onLeave: @MainActor () -> Void = {}
    var isOn: @MainActor (SidebarTab) -> Bool = { SidebarTabVisibility.isShown($0) }
    private let row = Grid()
    private var parts: [SidebarTab: SidebarTabPart] = [:]
    private var choices: SidebarTabChoices?

    var isCovered = false {
        didSet { if isCovered != oldValue { place() } }
    }

    init() {
        let padding = Double(Metrics.stripPadding)
        view.background = DesignPartColors.track.brush
        view.padding = DesignParts.even(padding)
        view.margin = DesignParts.sides(SidebarStyle.rowInset, 0, SidebarStyle.rowInset, Double(Metrics.stripBelow))
        view.visibility = .collapsed
        view.child = row
        try? AutomationProperties.setName(view, L10n.string("Sidebar tabs"))
        view.previewKeyDown.addHandler { [weak self] _, args in
            guard let args, let step = Self.step(args), self?.move(by: step) == true else { return }
            args.handled = true
        }
        view.sizeChanged.addHandler { [weak self] _, change in
            guard let change, change.newSize.width != change.previousSize.width else { return }
            self?.fitWords()
        }
        TextScale.shared.follow(self) { [weak self] in self?.fit() }
        fit()
    }

    var hasKeyboard: Bool { focused != nil }

    func show(_ next: SidebarTabChoices) {
        guard next != choices else { return }
        let held = focused, order = choices?.items.map(\.tab)
        choices = next
        if order != next.items.map(\.tab) { arrange(next) }
        for (index, item) in next.items.enumerated() {
            part(item.tab).show(item, at: index, of: next.items.count)
            let column = row.columnDefinitions.getAt(UInt32(index))
            column?.width = item.isSelected ? SidebarStyle.auto : SidebarStyle.star
        }
        place()
        fitWords()
        if let held {
            if next.isShown { give(next.items.contains { $0.tab == held } ? held : selected, .programmatic) } else { onLeave() }
        }
        keepOneStop()
    }

    func focus() { give(selected, .keyboard) }

    private var selected: SidebarTab { choices?.items.first(where: \.isSelected)?.tab ?? .tasks }

    private var focused: SidebarTab? { parts.values.first { $0.button.focusState != .unfocused }?.tab }

    private func give(_ tab: SidebarTab, _ state: FocusState) {
        guard let button = parts[tab]?.button, button.focusState == .unfocused else { return }
        button.isTabStop = true
        try? view.updateLayout()
        _ = try? button.focus(state)
        keepOneStop()
    }

    private func place() {
        let shows = choices?.isShown == true && !isCovered
        view.visibility = shows ? .visible : .collapsed
    }

    private func arrange(_ next: SidebarTabChoices) {
        row.children.clear()
        row.columnDefinitions.clear()
        for (index, item) in next.items.enumerated() {
            row.columnDefinitions.append(ColumnDefinition())
            let view = part(item.tab).view
            try? Grid.setColumn(view, Int32(index))
            row.children.append(view)
        }
    }

    private func part(_ tab: SidebarTab) -> SidebarTabPart {
        if let part = parts[tab] { return part }
        let part = SidebarTabPart(tab)
        part.button.click.addHandler { [weak self] _, _ in self?.press(tab) }
        part.button.contextFlyout = SidebarTabMenu.menu(
            for: tab, isOn: { [weak self] in self?.isOn($0) ?? true }, set: { [weak self] in self?.onSet($0, $1) })
        parts[tab] = part
        return part
    }

    private func press(_ tab: SidebarTab) {
        guard tab != selected else { return }
        onChoose(tab, parts[tab]?.button.focusState == .keyboard)
    }

    private func fit() {
        let height = SidebarTabPart.height + 2 * Double(Metrics.stripPadding)
        view.cornerRadius = ConversationStyle.corners(height / 2)
        for part in parts.values { part.fit() }
        fitWords()
    }

    private func fitWords() {
        guard let count = choices?.items.count, view.actualWidth > 0 else { return }
        let scale = TextScale.shared.value, icon = scale.size(Double(Metrics.tabIcon))
        let wanted = Double(Metrics.tabSide), room = SidebarTabRoom.words(
            in: view.actualWidth - 2 * Double(Metrics.stripPadding), others: count - 1,
            least: max(Double(Metrics.tabHeight), icon + 12), icon: icon + 6, side: wanted)
        let side = SidebarTabRoom.side(besideWords: room, wanted: wanted)
        for part in parts.values { part.hold(words: room + 2 * (wanted - side), side: side) }
    }

    private func keepOneStop() {
        for part in parts.values {
            part.button.isTabStop = part.tab == selected || part.button.focusState != .unfocused
        }
    }

    private static func step(_ args: KeyRoutedEventArgs) -> Int? {
        guard args.key == .left || args.key == .right,
              !TaskKeys.isControlDown, !TaskKeys.isShiftDown, !TaskKeys.isAltDown else { return nil }
        return args.key == .left ? -1 : 1
    }

    private func move(by step: Int) -> Bool {
        guard let focused, let choices else { return false }
        guard let next = choices.tab(from: focused, by: step) else { return true }
        if next == selected { give(next, .keyboard) } else { onChoose(next, true) }
        return true
    }
}

@MainActor
enum SidebarTabMenu {
    static func menu(for tab: SidebarTab, isOn: @escaping @MainActor (SidebarTab) -> Bool,
                     set: @escaping @MainActor (SidebarTab, Bool) -> Void) -> MenuFlyout {
        guard tab != .tasks else { return toggles(isOn: isOn, set: set) }
        let menu = MenuFlyout()
        menu.items.append(ComposerParts.menuItem(tab.hideTitle) { set(tab, false) })
        DesignMenus.dress(menu)
        return menu
    }

    static func toggles(isOn: @escaping @MainActor (SidebarTab) -> Bool,
                        set: @escaping @MainActor (SidebarTab, Bool) -> Void) -> MenuFlyout {
        let menu = MenuFlyout()
        for tab in SidebarTabVisibility.hideableTabs {
            let item = ToggleMenuFlyoutItem()
            item.text = tab.menuTitle
            item.isChecked = isOn(tab)
            item.click.addHandler { sender, _ in
                if let item = sender as? ToggleMenuFlyoutItem { set(tab, item.isChecked) }
            }
            menu.items.append(item)
        }
        DesignMenus.dress(menu)
        menu.opening.addHandler { sender, _ in
            guard let menu = sender as? MenuFlyout else { return }
            for (index, tab) in SidebarTabVisibility.hideableTabs.enumerated() {
                let item = menu.items.getAt(UInt32(index)) as? ToggleMenuFlyoutItem
                item?.isChecked = isOn(tab)
            }
        }
        return menu
    }
}
