import Foundation
import UWP
import WinUI

@MainActor
final class DiffScopeBar {
    struct Change {
        let title: String
        var isBad = false
        let act: @MainActor () -> Void
    }

    struct Offer {
        var changes: [Change] = []
        var isReady = false
        var reason: String?
    }

    private static let gap = Double(DesignSpaceMetrics.s8)
    private static let size = Double(DesignTypeMetrics.control)

    let view = Grid()
    private let files = ComposerParts.label("", size: DiffScopeBar.size, color: WindowsTheme.text, weight: 600)
    private let counts = Border()
    private let segments = Border()
    private let picker: PanelPicker
    private let pickerPlace = Border()
    private let rewind: Button
    private let more = DesignParts.iconButton("\u{E712}", name: L10n.string("More")) {}
    private let pick: @MainActor (GitDiffScope) -> Void
    private let offer: @MainActor () -> Offer
    private var scopes: [GitDiffScope] = []
    private var chosen = GitDiffScope.unstaged
    private var isHeld = false
    private var segmentsWidth: Double = 0
    private var shownCounts: (added: Int, removed: Int)?

    init(picker: PanelPicker, pick: @escaping @MainActor (GitDiffScope) -> Void, offer: @escaping @MainActor () -> Offer,
         askToRewind: @escaping @MainActor () -> Void) {
        rewind = DesignParts.button(L10n.string("Rewind…"), as: .quiet, size: .small, action: askToRewind)
        self.picker = picker
        self.pick = pick
        self.offer = offer
        let places: [FrameworkElement?] = [files, counts, nil, rewind, segments, pickerPlace, more]
        SidebarStyle.columns(view, places.indices.map { $0 == 2 ? SidebarStyle.star : SidebarStyle.auto })
        for (column, part) in places.enumerated() {
            guard let part else { continue }
            part.verticalAlignment = .center
            try? Grid.setColumn(part, Int32(column))
            view.children.append(part)
        }
        SidebarStyle.gap(Self.gap, before: [counts, rewind, segments, pickerPlace, more])
        rewind.visibility = .collapsed
        pickerPlace.child = picker.button
        pickerPlace.visibility = .collapsed
        let menu = MenuFlyout()
        menu.opening.addHandler { [weak self] sender, _ in
            guard let menu = sender as? MenuFlyout else { return }
            self?.fill(menu)
            DesignMenus.dress(menu, of: .changes)
        }
        more.flyout = menu
        more.visibility = .collapsed
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        TextScale.shared.follow(self) { [weak self] in self?.measureAgain() }
    }

    func show(_ snapshot: DiffSnapshot) {
        let count = snapshot.fileCount
        files.visibility = count == 0 ? .collapsed : .visible
        counts.visibility = files.visibility
        guard count > 0 else { return fit() }
        files.text = count == 1 ? L10n.string("1 file") : L10n.format("%lld files", Int64(count))
        let (added, removed) = (snapshot.additionCount, snapshot.deletionCount)
        if shownCounts.map({ $0 != (added, removed) }) ?? true {
            shownCounts = (added, removed)
            counts.child = SidePanelParts.counts(added: added, removed: removed, size: Self.size)
        }
        fit()
    }

    private func measureAgain() {
        let offered = scopes
        scopes = []
        show(chosen, among: offered, isHeld: isHeld)
    }

    func show(_ chosen: GitDiffScope, among next: [GitDiffScope], isHeld: Bool) {
        self.chosen = chosen
        self.isHeld = isHeld
        if next != scopes {
            let held = KeptKeyboard(in: segments)
            scopes = next
            let track = ChoiceSegments.make(
                named: L10n.string("Review scope"), options: next.map { ($0.rawValue, $0.displayName) },
                selected: chosen.rawValue, look: DesignSwitcher.look
            ) { [weak self] value in
                if let scope = GitDiffScope(rawValue: value) { self?.pick(scope) }
            }
            segments.child = track
            track.loaded.addHandler { [weak self] _, _ in self?.measureSegments() }
            segmentsWidth = HomeRows.width(track)
            held?.restore(in: segments)
        } else if let track = segments.child as? Border, let index = next.firstIndex(of: chosen) {
            _ = ChoiceSegments.choose(index, in: track)
        }
        for part in KeptKeyboard.controls(in: segments.child) where !isHeld || part.focusState == .unfocused {
            part.isEnabled = !isHeld
        }
        fit()
    }

    func showMore(_ isShown: Bool, or next: WinUI.Control) {
        KeptKeyboard.show(more, when: isShown, or: next)
        fit()
    }

    func showRewind(_ isShown: Bool, or next: WinUI.Control) {
        KeptKeyboard.show(rewind, when: isShown, or: next)
        fit()
    }

    private func measureSegments() {
        guard let track = segments.child else { return }
        segmentsWidth = HomeRows.width(track)
        fit()
    }

    private func fit() {
        guard view.actualWidth > 0 else { return }
        let others = ([files, counts, rewind, more] as [FrameworkElement]).filter { $0.visibility == .visible }
            .reduce(0) { $0 + HomeRows.width($1) + Self.gap }
        let fits = others + segmentsWidth <= view.actualWidth
        guard fits != (segments.visibility == .visible) else { return }
        let held = KeptKeyboard(in: fits ? pickerPlace : segments)
        segments.visibility = fits ? .visible : .collapsed
        pickerPlace.visibility = fits ? .collapsed : .visible
        if fits {
            held?.restore(in: segments, or: KeptKeyboard.controls(in: segments).first)
        } else {
            held?.restore(in: pickerPlace, or: picker.button)
        }
    }

    private func fill(_ menu: MenuFlyout) {
        menu.items.clear()
        let offer = offer()
        if !offer.isReady, let reason = offer.reason { menu.items.append(SidebarAccountFooter.heading(reason)) }
        for change in offer.changes {
            let item = ComposerParts.menuItem(change.title) { change.act() }
            item.isEnabled = offer.isReady
            if change.isBad, offer.isReady { item.foreground = WindowsTheme.bad.brush }
            menu.items.append(item)
        }
    }
}
