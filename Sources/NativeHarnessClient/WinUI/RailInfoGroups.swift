import Foundation
import UWP
import WinUI

@MainActor
final class RailInfoGroups {
    @MainActor
    private final class Slot {
        let view = Border()
        let ticks = RailTicks()
        var drawn: RailFeed.Reading?
        var isFilled = false

        func clear() {
            view.child = nil
            isFilled = false
            drawn = nil
            ticks.clear()
        }
    }

    @MainActor
    private struct Group {
        let view = StackPanel()
        let rule = Border()
        let body = StackPanel()
        var sections: [RailInfoSection] = []
    }

    struct Doors {
        var change: @MainActor ((inout SessionRailPreferences) -> Void) -> Void
        var reset: @MainActor () -> Void
        var fold: @MainActor (SessionRailFolds) -> Void
        var redraw: @MainActor () -> Void
    }

    private let card: RailInfoCard
    private let changes: RailInfoChanges
    private let doors: Doors
    private let requestCards: RailRequestCards
    private let browserPicture: RailBrowserPicture
    private let computerPicture: RailComputerPicture
    private var slots: [RailInfoSection: Slot] = [:]
    private var groups: [SessionRailInfoGroup: Group] = [:]
    private(set) var order: [SessionRailInfoGroup] = []
    private var folds = SessionRailFolds()
    private var preferences = SessionRailPreferences()
    private var showsAll: Set<RailInfoSection> = []

    init(card: RailInfoCard, requestCards: RailRequestCards, browserPicture: RailBrowserPicture,
         computerPicture: RailComputerPicture, pullRequestParts: RailPullRequestGroup, doors: Doors) {
        self.card = card
        self.requestCards = requestCards
        self.browserPicture = browserPicture
        self.computerPicture = computerPicture
        self.doors = doors
        changes = RailInfoChanges(parts: pullRequestParts, redraw: doors.redraw)
    }

    var ticks: [RailTicks] { shown.compactMap { slots[$0]?.ticks } + [changes.ticks] }
    var showsConnectors: Bool { shown.contains(.connectors) }
    private var shown: [RailInfoSection] { order.flatMap { groups[$0]?.sections ?? [] } }

    func leaveTask() {
        showsAll = []
        changes.leaveTask()
        for slot in slots.values { slot.clear() }
    }

    func forget(_ section: RailInfoSection) {
        slots[section]?.drawn = nil
        if section == .changes { changes.forget() }
    }

    func forgetAll() {
        for section in slots.keys { forget(section) }
    }

    func draw(_ reading: RailFeed.Reading, actions: RailActions, preferences: SessionRailPreferences, folds: SessionRailFolds) {
        let content = reading.content
        if folds.isFolded(.progress) != self.folds.isFolded(.progress) { forget(.progress) }
        self.folds = folds
        self.preferences = preferences
        let next = content.infoGroups(preferences)
        let sections = next.map { ($0, RailInfoSection.shown(in: $0, of: content, folds: folds)) }
        let all = Set(sections.flatMap(\.1))
        let stale = RailInfoSection.allCases.filter { section in
            guard all.contains(section) else { return false }
            return slots[section]?.drawn.map { !section.isSame($0, reading) } ?? true
        }
        if !all.contains(.preview) {
            browserPicture.hide()
            computerPicture.hide()
        }
        let isArranged = next == order && sections.allSatisfy { groups[$0.0]?.sections == $0.1 }
        defer { changes.follow(content.changes, cards: cards(reading, actions, for: .changes, changes.ticks)) }
        guard !stale.isEmpty || !isArranged else { return }
        let held = stale.contains(.running) ? requestCards.heldFocus : []
        let kept = held.isEmpty ? KeptKeyboard(in: card.stack) : nil
        for section in stale { draw(section, reading, actions) }
        if !isArranged { arrange(sections) }
        for (section, slot) in slots where slot.isFilled && !all.contains(section) { slot.clear() }
        for focus in held { focus.restore() }
        guard let kept, !kept.stays(in: card.stack) else { return }
        kept.restore(in: card.stack, or: nil)
    }

    private func draw(_ section: RailInfoSection, _ reading: RailFeed.Reading, _ actions: RailActions) {
        let slot = slots[section] ?? Slot()
        slots[section] = slot
        defer { slot.drawn = reading }
        if section == .changes {
            changes.show(reading.content.changes, cards: cards(reading, actions, for: section, slot.ticks))
            if !slot.isFilled { slot.view.child = changes.view }
            slot.isFilled = true
            return
        }
        slot.clear()
        let cards = cards(reading, actions, for: section, slot.ticks)
        slot.view.child = RailInfoRows(cards: cards, folds: { [weak self] in self?.folds ?? SessionRailFolds() },
                                       fold: doors.fold).element(section)
        slot.isFilled = true
    }

    private func cards(_ reading: RailFeed.Reading, _ actions: RailActions, for section: RailInfoSection,
                       _ ticks: RailTicks) -> RailCards {
        var cards = RailCards(reading: reading, actions: actions, ticks: ticks, showsAll: showsAll.contains(section))
        cards.showAll = { [weak self] in self?.showAll(section, $0) }
        cards.requestCards = requestCards
        cards.browserPicture = browserPicture
        cards.computerPicture = computerPicture
        cards.pullRequestParts = changes.parts
        return cards
    }

    private func showAll(_ section: RailInfoSection, _ all: Bool) {
        if all { showsAll.insert(section) } else { showsAll.remove(section) }
        forget(section)
        doors.redraw()
    }

    private func arrange(_ sections: [(SessionRailInfoGroup, [RailInfoSection])]) {
        let before = order.compactMap { groups[$0]?.view }
        for (kind, next) in sections {
            var group = groups[kind] ?? make(kind)
            group.body.keepChildren(next.compactMap { slots[$0]?.view }, shown: group.sections.compactMap { slots[$0]?.view })
            group.sections = next
            group.rule.visibility = kind == sections.first?.0 ? .collapsed : .visible
            groups[kind] = group
        }
        order = sections.map(\.0)
        card.stack.keepChildren(order.compactMap { groups[$0]?.view }, shown: before)
        for kind in groups.keys where !order.contains(kind) {
            groups[kind]?.body.children.clear()
            groups[kind]?.sections = []
        }
    }

    private func make(_ kind: SessionRailInfoGroup) -> Group {
        let group = Group()
        group.rule.height = 1
        group.rule.background = WindowsTheme.separator.brush
        let space = Double(DesignRailInfoMetrics.splitSpace)
        group.rule.margin = Thickness(left: RailInfoFace.inset, top: space, right: RailInfoFace.inset, bottom: space)
        group.view.children.append(group.rule)
        group.view.children.append(group.body)
        group.body.background = SidebarStyle.clear
        try? AutomationProperties.setName(group.body, kind.title)
        let menu = MenuFlyout()
        menu.opening.addHandler { [weak self] sender, _ in
            guard let menu = sender as? MenuFlyout else { return }
            menu.items.clear()
            self?.fill(menu, for: kind)
            DesignMenus.dress(menu, of: .rail)
        }
        group.body.contextFlyout = menu
        return group
    }

    func fill(_ menu: MenuFlyout, for kind: SessionRailInfoGroup) {
        let shown = order, change = doors.change, reset = doors.reset
        guard let index = shown.firstIndex(of: kind) else { return }
        for (title, offset) in [(L10n.string("Move up"), -1), (L10n.string("Move down"), 1)] {
            let item = ComposerParts.menuItem(title) { change { $0.move(kind, by: offset, among: shown) } }
            item.isEnabled = shown.indices.contains(index + offset)
            menu.items.append(item)
        }
        if kind.canHide {
            menu.items.append(ComposerParts.menuItem(L10n.string("Hide")) { change { $0.setHidden(kind, true) } })
        }
        menu.items.append(MenuFlyoutSeparator())
        let show = MenuFlyoutSubItem()
        show.text = L10n.string("Show")
        for other in SessionRailInfoGroup.allCases where other.canHide {
            let item = ToggleMenuFlyoutItem(), isHidden = preferences.isHidden(other)
            item.text = other.title
            item.isChecked = !isHidden
            item.click.addHandler { _, _ in change { $0.setHidden(other, !isHidden) } }
            show.items.append(item)
        }
        menu.items.append(show)
        menu.items.append(ComposerParts.menuItem(L10n.string("Reset to defaults")) { reset() })
    }
}
