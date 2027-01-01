import Foundation
import UWP
import WinUI

@MainActor
final class MailNextFavorites {
    struct Chip: Equatable {
        var title: String
        var help: String?
        var isOn: Bool
    }

    typealias Entry = KeyedRows<Chip>.Entry

    private static let all = "all"
    private static let height = Double(DesignMailMetrics.chip)

    let view: Grid
    private let questions: MailFolderQuestions
    private let drag: @MainActor () -> MailNextDrag
    private let takeKeyboard: @MainActor () -> Void
    private let scroller = ScrollViewer()
    private let menu = MenuFlyout()
    private var drawn: [Entry] = []
    private var chipViews: [String: Border] = [:]
    private weak var taskDrag: TaskDrag?
    private var dragged: Set<String> = []
    private lazy var rows = KeyedRows<Chip>(spacing: 5) { [unowned self] in self.make($0) }

    private var center: MailboxCenter { questions.center }
    private var window: MailWindowState { questions.window }

    init(questions: MailFolderQuestions, isInSidebar: Bool, drag: @escaping @MainActor () -> MailNextDrag,
         takeKeyboard: @escaping @MainActor () -> Void) {
        self.questions = questions
        self.drag = drag
        self.takeKeyboard = takeKeyboard
        let line = Grid()
        scroller.content = line
        scroller.horizontalScrollBarVisibility = .hidden
        scroller.horizontalScrollMode = .enabled
        scroller.verticalScrollBarVisibility = .disabled
        scroller.verticalScrollMode = .disabled
        view = EdgeFade.area(scroller, [.right], length: Double(DesignMailMetrics.chipFade), on: isInSidebar ? .raised : .side)
        line.children.append(rows.view)
        rows.view.orientation = .horizontal
        rows.view.margin = DesignParts.sides(9, 3, Double(DesignMailMetrics.chipFade))
        rows.view.tabFocusNavigation = .once
        rows.view.previewKeyDown.addHandler { [weak self] _, args in
            if let args { self?.take(args) }
        }
        scroller.pointerWheelChanged.addHandler { sender, args in
            guard let scroller = sender as? ScrollViewer, let args, scroller.scrollableWidth > 0,
                  let turned = try? args.getCurrentPoint(scroller).properties else { return }
            let step = Double(turned.mouseWheelDelta) * (turned.isHorizontalMouseWheel ? 1 : -1)
            args.handled = true
            _ = try? scroller.changeView(scroller.horizontalOffset + step, nil, nil)
        }
        view.margin = DesignParts.sides(0, 0, 0, 6)
        view.visibility = .collapsed
        try? AutomationProperties.setName(view, L10n.string("Favorites"))
        view.loaded.addHandler { [weak self] _, _ in self?.offerDrags() }
    }

    static func entries(in center: MailboxCenter, window: MailWindowState) -> [Entry] {
        let favorites = MailFavoriteStrip.shown(in: center)
        guard !favorites.isEmpty else { return [] }
        let isAll = window.mailbox == .allInboxes && window.searchResults == nil && window.person == nil
        return [Entry(id: all, row: Chip(title: L10n.string("All"), help: nil, isOn: isAll))] + favorites.map { favorite in
            Entry(id: favorite.id, row: Chip(
                title: MailFavoriteStrip.name(of: favorite, in: center),
                help: favorite.address ?? favorite.accountID.flatMap(center.account)?.address ?? favorite.name,
                isOn: MailFavoriteStrip.isChosen(favorite, in: window)))
        }
    }

    func show(_ entries: [Entry]) {
        guard entries != drawn else { return }
        let held = rows.elements.firstIndex { KeptKeyboard(in: $0.element) != nil }.map { ($0, rows.elements[$0].id) }
        let chosen = drawn.first(where: \.row.isOn)?.id
        drawn = entries
        if entries.isEmpty {
            if held != nil { takeKeyboard() }
            view.visibility = .collapsed
            return rows.show([])
        }
        view.visibility = .visible
        rows.show(entries)
        let kept = Set(entries.map(\.id))
        chipViews = chipViews.filter { kept.contains($0.key) }
        offerDrags()
        if let held, KeptKeyboard(in: rows.view) == nil {
            let next = rows.elements.first { $0.id == held.1 } ?? rows.elements[min(held.0, rows.elements.count - 1)]
            try? view.updateLayout()
            if let button = (next.element as? Border)?.child { WindowKeyboard.give(.keyboard, to: button) }
        }
        if let now = entries.first(where: \.row.isOn)?.id, now != chosen {
            try? view.updateLayout()
            try? chipViews[now]?.startBringIntoView()
        }
    }

    private func favorite(_ id: String) -> MailFavorite? { center.favorites.first { $0.id == id } }

    private func make(_ entry: Entry) -> FrameworkElement {
        let id = entry.id, chip = entry.row, button = Button(), place = Border()
        if chip.isOn {
            ComposerParts.styleFlat(button, rest: WindowsTheme.primaryActionFill.brush,
                                    pointerOver: DesignPartColors.fill(.primary, .hovered).brush,
                                    pressed: DesignPartColors.fill(.primary, .pressed).brush)
            try? AutomationProperties.setItemStatus(button, L10n.string("Selected"))
        } else {
            ComposerParts.styleFlat(button, rest: WindowsTheme.selectedFill.brush, pointerOver: WindowsTheme.fillHover.brush,
                                    pressed: WindowsTheme.fillHover.brush)
        }
        DesignParts.ring(around: button)
        DesignParts.keepRound(button, height: Self.height)
        button.minHeight = Self.height
        button.padding = DesignParts.sides(11, 0)
        let words = ComposerParts.label(chip.title, size: DesignParts.captionSize,
                                        color: chip.isOn ? WindowsTheme.primaryActionForeground : WindowsTheme.text,
                                        weight: chip.isOn ? 600 : 500)
        words.maxWidth = TextScale.shared.value.width(180, holding: DesignParts.captionSize)
        button.content = words
        KeptKeyboard.name(button, "favorite/\(id)")
        try? AutomationProperties.setName(button, chip.title)
        HoverHint.show(chip.help, on: button)
        button.click.addHandler { [weak self] _, _ in self?.open(id) }
        place.child = button
        chipViews[id] = place
        dragged.remove(id)
        if id != Self.all {
            SidePanelParts.offerMenu(on: place) { [weak self] in self?.fillMenu(of: id) }
        }
        return place
    }

    private func open(_ id: String) {
        if id == Self.all { return window.show(.allInboxes, in: center) }
        if let favorite = favorite(id) { MailFavoriteStrip.open(favorite, in: window, center: center) }
    }

    private func fillMenu(of id: String) -> MenuFlyout? {
        guard let favorite = favorite(id) else { return nil }
        let center = center, questions = questions, favorites = MailFavoriteStrip.shown(in: center)
        menu.items.clear()
        menu.items.append(TaskActions.item(L10n.string("Remove from favorites")) {
            questions.attempt { try await center.removeFavorite(favorite) }
        })
        if favorites.count > 1, let index = favorites.firstIndex(where: { $0.id == id }) {
            menu.items.append(MenuFlyoutSeparator())
            for (title, step) in [(L10n.string("Move left"), -1), (L10n.string("Move right"), 1)] {
                let target = favorites.indices.contains(index + step) ? favorites[index + step].id : nil
                menu.items.append(TaskActions.item(title, isEnabled: target != nil) {
                    guard let target else { return }
                    questions.attempt { try await center.placeFavorite(id, at: target) }
                })
            }
        }
        DesignMenus.dress(menu, of: .mail)
        return menu
    }

    private func take(_ args: KeyRoutedEventArgs) {
        guard !TaskKeys.isControlDown, !TaskKeys.isShiftDown, !TaskKeys.isAltDown else { return }
        let buttons = rows.elements.compactMap { ($0.element as? Border)?.child as? Button }
        guard let index = buttons.firstIndex(where: { $0.focusState != .unfocused }) else { return }
        let next: Int? = switch args.key {
        case .left: index - 1
        case .right: index + 1
        case .home: 0
        case .end: buttons.count - 1
        default: nil
        }
        guard let next else { return }
        args.handled = true
        if buttons.indices.contains(next) { _ = try? buttons[next].focus(.keyboard) }
    }

    private func offerDrags() {
        if taskDrag == nil { taskDrag = TaskDrag.inWindow(of: view) }
        guard let taskDrag else { return }
        let shown = chipViews.filter { $0.key != Self.all }
        dragged.formIntersection(shown.keys)
        for (id, place) in shown where dragged.insert(id).inserted {
            guard let button = place.child as? Button else { continue }
            taskDrag.offer(on: place, handle: .init(button: button) { [weak self] in self?.chipViews[id] }) { [weak self] in
                self?.favorite(id).flatMap { self?.drag().start(of: $0) }
            }
        }
    }

    func target(at point: CGPoint, in root: UIElement) -> MailNextTarget? {
        guard view.visibility == .visible, let shown = TaskDrag.frame(of: scroller, in: root),
              shown.contains(point) else { return nil }
        for (id, place) in chipViews where id != Self.all {
            guard let frame = TaskDrag.frame(of: place, in: root), frame.contains(point),
                  let favorite = favorite(id) else { continue }
            return MailNextTarget(frame: frame.intersection(shown), radius: frame.height / 2,
                                  place: favorite.selection, favorite: id)
        }
        return nil
    }
}
