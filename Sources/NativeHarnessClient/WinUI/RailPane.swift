import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class RailPane {
    let view: FrameworkElement
    var isRaised = false {
        didSet {
            guard isRaised != oldValue else { return }
            inset()
            for card in cards.values { card.isRaised = isRaised }
        }
    }

    static let drawnKinds: Set<SessionRailCardKind> = [
        .environment, .settings, .context, .usage, .connectors, .progress, .outputs, .changes, .suggestions, .agents,
        .backgroundTasks, .preview
    ]

    var drag: TaskDrag?
    private let preferences: SessionRailPreferenceStore
    private let workspaces: TaskWorkspaceStore
    private let log: QAEventLog
    private let makeActions: @MainActor (RailFeed.Reading) -> RailActions
    private let scroller: ScrollViewer
    private let card: RailInfoCard?
    private lazy var groups = card.map { makeGroups($0) }
    private let stack = StackPanel()
    private var cards: [SessionRailCardKind: RailCard] = [:]
    private var order: [SessionRailCardKind] = []
    private var reading: RailFeed.Reading?
    private var showsAll: Set<SessionRailCardKind> = []
    private let requestCards = RailRequestCards()
    private let browserPicture = RailBrowserPicture()
    private let computerPicture = RailComputerPicture()
    private lazy var pullRequestParts = RailPullRequestGroup { [weak self] in self?.redrawChanges() }
    private var clock: (eachSecond: Bool, task: Task<Void, Never>)?
    private var connectors: (list: ComposerConnectorList, task: Task<Void, Never>)?

    init(preferences: SessionRailPreferenceStore, workspaces: TaskWorkspaceStore, log: QAEventLog,
         actions: @escaping @MainActor (RailFeed.Reading) -> RailActions) {
        self.preferences = preferences
        self.workspaces = workspaces
        self.log = log
        makeActions = actions
        card = NewDesign.shows(.rail) ? RailInfoCard() : nil
        scroller = card?.scroller ?? ScrollViewer()
        if let card { view = card.view } else { view = scroller }
        if card == nil {
            stack.spacing = Double(SessionRailPlacement.cardSpacing)
            scroller.content = stack
            scroller.verticalScrollBarVisibility = .auto
            scroller.horizontalScrollBarVisibility = .disabled
        } else {
            TextScale.shared.follow(self) { [weak self] in
                self?.groups?.forgetAll()
                self?.draw()
            }
        }
        view.onLeavingPage { [weak self] in
            self?.stopClock()
            self?.followConnectors(nil)
        }
        view.loaded.addHandler { [weak self] _, _ in
            self?.runClock()
            self?.followConnectors()
        }
        try? AutomationProperties.setName(view, L10n.string("Session details"))
        inset()
    }

    func show(_ next: RailFeed.Reading) {
        if next.session.id != reading?.session.id {
            showsAll = []
            pullRequestParts.forget()
            for card in cards.values { card.put(nil, drawing: nil) }
            groups?.leaveTask()
            computerPicture.hide()
            followConnectors(nil)
            makeActions(next).chips.leaveTask()
            _ = try? scroller.changeView(nil, 0, nil, true)
        }
        let isNew = reading?.session.id != next.session.id
        reading = next
        if isNew { followFolds() }
        requestCards.keep(next.content.agents?.agents ?? [])
        draw()
        let names = groups?.order.map(\.rawValue) ?? order.map(\.rawValue)
        if isNew { log.write("session rail cards: \(names.joined(separator: " "))") }
    }

    private func makeGroups(_ card: RailInfoCard) -> RailInfoGroups {
        RailInfoGroups(
            card: card, requestCards: requestCards, browserPicture: browserPicture, computerPicture: computerPicture,
            pullRequestParts: pullRequestParts, doors: .init(
                change: { [weak self] in self?.change($0) }, reset: { [weak self] in self?.reset() },
                fold: { [weak self] in self?.fold($0) }, redraw: { [weak self] in self?.draw() }))
    }

    private func fold(_ next: SessionRailFolds) {
        for kind in [SessionRailCardKind.progress, .connectors, .usage] where next.isFolded(kind) != folds.isFolded(kind) {
            log.write("session rail card: \(kind.rawValue) \(next.isFolded(kind) ? "folded" : "opened")")
        }
        folds = next
        draw()
    }

    private func reset() {
        folds = SessionRailFolds()
        change { $0.reset() }
    }

    private func inset() {
        stack.margin = Thickness(left: isRaised ? 12 : 4, top: 12, right: 12, bottom: 16)
    }

    private var foldReads = 0
    private var drawnFolds = SessionRailFolds()
    private var folds: SessionRailFolds {
        get { reading.map { workspaces.state(for: $0.session.id).railFolds } ?? SessionRailFolds() }
        set { if let reading { workspaces.state(for: reading.session.id).railFolds = newValue } }
    }

    private func followFolds() {
        foldReads += 1
        let read = foldReads
        guard let reading else { return }
        let workspace = workspaces.state(for: reading.session.id)
        withObservationTracking { _ = workspace.railFolds } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, read == self.foldReads else { return }
                self.followFolds()
                if !self.isPaused, self.folds != self.drawnFolds { self.draw() }
            }
        }
    }

    private func draw() {
        guard let reading else { return }
        let content = reading.content
        let kinds = content.cards(preferences.preferences).filter(Self.drawnKinds.contains)
        let folds = folds
        drawnFolds = folds
        let actions = makeActions(reading)
        if let groups {
            groups.draw(reading, actions: actions, preferences: preferences.preferences, folds: folds)
            runClock()
            return followConnectors()
        }
        for kind in kinds {
            let card = cards[kind] ?? make(kind)
            let isFolded = folds.isFolded(kind)
            card.show(.init(rollup: content.rollup(kind), meter: content.meter(kind), isFolded: isFolded))
            defer { if kind == .changes { pullRequestParts.showLoading(content.changes, glyph: RailPullRequest.Glyph.refresh) } }
            if kind == .settings { actions.chips.showInPicker(reading.options) }
            guard !isFolded, card.drawn.map({ !RailCards.isSame(kind, $0, reading) }) ?? true else { continue }
            if kind == .settings, actions.chips.holdsForMenu(reading.options), card.drawn != nil { continue }
            if kind == .preview { card.put(nil, drawing: nil) }
            card.ticks.clear()
            var body = RailCards(reading: reading, actions: actions, ticks: card.ticks, showsAll: showsAll.contains(kind))
            body.showAll = { [weak self] in self?.showAll(kind, $0) }
            body.requestCards = requestCards
            body.browserPicture = browserPicture
            body.computerPicture = computerPicture
            body.pullRequestParts = pullRequestParts
            let held = kind == .agents ? requestCards.heldFocus : []
            let place = kind == .changes ? pullRequestParts.leave() : nil
            let kept = place != nil || !held.isEmpty ? nil : card.heldKeyboard()
            card.put(body.element(kind), drawing: reading)
            for focus in held { focus.restore() }
            card.restore(kept)
            if kind == .changes { pullRequestParts.restore(place) }
        }
        if !kinds.contains(.preview) || folds.isFolded(.preview) {
            browserPicture.hide()
            computerPicture.hide()
        }
        if kinds != order {
            let shown = order.compactMap { cards[$0]?.view }, held = KeptKeyboard(in: stack)
            order = kinds
            stack.keepChildren(kinds.compactMap { cards[$0]?.view }, shown: shown)
            held?.restore(in: stack)
        }
        runClock()
        followConnectors()
    }

    private func followConnectors() {
        let isShown = view.isLoaded && !isPaused
            && (groups?.showsConnectors ?? (order.contains(.connectors) && !folds.isFolded(.connectors)))
        followConnectors(isShown ? reading?.content.connectors : nil)
    }

    private func followConnectors(_ list: ComposerConnectorList?) {
        guard list != connectors?.list else { return }
        connectors?.task.cancel()
        connectors = nil
        guard let list, let reading, let refresh = makeActions(reading).refreshConnectors else { return }
        connectors = (list, Task { await list.follow(refresh: refresh) { try await Task.sleep(for: $0) } })
    }

    func redraw(_ kind: SessionRailCardKind) {
        if kind == .changes { groups?.forget(.changes) }
        cards[kind]?.put(nil, drawing: nil)
        draw()
    }

    private func showAll(_ kind: SessionRailCardKind, _ all: Bool) {
        if all { showsAll.insert(kind) } else { showsAll.remove(kind) }
        cards[kind]?.forget()
        draw()
    }

    private func redrawChanges() {
        cards[.changes]?.forget()
        groups?.forget(.changes)
        draw()
    }

    private func make(_ kind: SessionRailCardKind) -> RailCard {
        let card = RailCard(kind)
        card.isRaised = isRaised
        card.onToggle = { [weak self] all in self?.toggle(kind, all: all) }
        card.fillMenu = { [weak self] menu in self?.fill(menu, for: kind) }
        if let drag { card.offer(drag) { [weak self] in self?.dragStart(of: kind) } }
        cards[kind] = card
        return card
    }

    private func dragStart(of kind: SessionRailCardKind) -> TaskDrag.Start? {
        guard order.count > 1 else { return nil }
        let inside = TaskDrag.Inside(spot: { [weak self] in self?.spot(of: kind, at: $0, in: $1) }, drop: { [weak self] in
            guard let self, case let .railCard(target) = $0 else { return }
            self.change { $0.move(kind, before: target) }
        })
        return .init(subject: nil, preview: .init(title: kind.title), inside: inside)
    }

    private func spot(of kind: SessionRailCardKind, at point: CGPoint, in root: UIElement) -> TaskDrag.Spot? {
        guard TaskDrag.frame(of: view, in: root)?.contains(point) == true else { return nil }
        for other in order where other != kind {
            guard let card = cards[other]?.view, let frame = TaskDrag.frame(of: card, in: root), frame.contains(point) else { continue }
            return .init(place: .railCard(other), frame: frame, shape: .area(radius: 8))
        }
        return nil
    }

    private func toggle(_ kind: SessionRailCardKind, all: Bool) {
        let folding = !folds.isFolded(kind)
        var next = folds
        if all { next.setAll(folded: folding) } else { next.setFolded(kind, folding) }
        folds = next
        log.write("session rail card: \(kind.rawValue) \(folding ? "folded" : "opened")")
        draw()
    }

    private func fill(_ menu: MenuFlyout, for kind: SessionRailCardKind) {
        let shown = order
        if let index = shown.firstIndex(of: kind) {
            for (title, offset) in [(L10n.string("Move up"), -1), (L10n.string("Move down"), 1)] {
                let item = ComposerParts.menuItem(title) { [weak self] in
                    self?.change { $0.move(kind, by: offset, among: shown) }
                }
                item.isEnabled = shown.indices.contains(index + offset)
                menu.items.append(item)
            }
            menu.items.append(MenuFlyoutSeparator())
        }
        let show = MenuFlyoutSubItem()
        show.text = L10n.string("Show")
        for other in SessionRailCardKind.allCases where other.canHide && Self.drawnKinds.contains(other) {
            let item = ToggleMenuFlyoutItem()
            item.text = other.title
            let isHidden = preferences.preferences.isHidden(other)
            item.isChecked = !isHidden
            item.click.addHandler { [weak self] _, _ in self?.change { $0.setHidden(other, !isHidden) } }
            show.items.append(item)
        }
        menu.items.append(show)
        menu.items.append(ComposerParts.menuItem(L10n.string("Reset to defaults")) { [weak self] in self?.reset() })
    }

    private func change(_ change: (inout SessionRailPreferences) -> Void) {
        preferences.update(change)
        draw()
    }

    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            runClock()
            followConnectors()
            guard !isPaused else { return }
            if folds != drawnFolds { draw() }
            tick(halfMinute: true)
        }
    }

    private var ticks: [RailTicks] { groups?.ticks ?? order.compactMap { cards[$0]?.ticks } }

    private func runClock() {
        let ticks = ticks
        let eachSecond = ticks.contains { !$0.everySecond.isEmpty }
        guard view.isLoaded, !isPaused, eachSecond || ticks.contains(where: { !$0.everyHalfMinute.isEmpty }) else { return stopClock() }
        guard clock?.eachSecond != eachSecond else { return }
        stopClock()
        clock = (eachSecond, Task { [weak self] in
            var seconds = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(eachSecond ? 1 : 30))
                guard !Task.isCancelled, let self else { return }
                seconds += eachSecond ? 1 : 30
                self.tick(halfMinute: seconds % 30 == 0)
            }
        })
    }

    private func stopClock() {
        clock?.task.cancel()
        clock = nil
    }

    private func tick(halfMinute: Bool) {
        for ticks in ticks {
            for update in ticks.everySecond { update() }
            if halfMinute { for update in ticks.everyHalfMinute { update() } }
        }
    }
}
