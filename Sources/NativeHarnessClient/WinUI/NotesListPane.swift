import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class NotesListPane {
    private struct Drawing: Equatable {
        var pinned: [NoteRow.State]
        var recent: [NoteRow.State]
        var count: Int
        var selection: NoteKey?
        var hasListed: Bool

        var rows: [NoteRow.State] { pinned + recent }
    }

    private static let rowsAtOnce = 15
    private static let nearEnd = 240.0

    let view = Grid()
    var onOpen: @MainActor (String) -> Void = { _ in }
    var onNew: @MainActor () -> Void = {}
    private let book: NoteBook
    private let scroller = ScrollViewer()
    private let content = StackPanel()
    private let topHeading = SidebarStyle.label("", size: Double(DesignTypeMetrics.caption))
    private let recentHeading = SidebarStyle.label(L10n.string("Recent"), size: Double(DesignTypeMetrics.caption))
    private let pinnedList = SidebarList()
    private let recentList = SidebarList()
    private let empty = SidebarStyle.label(L10n.string("No notes yet"), size: Double(DesignTypeMetrics.caption))
    private var newButton: Button?
    private var rows: [NoteKey: NoteRow] = [:]
    private var names: [String: String] = [:]
    private var steps = ListRowSteps()
    private var growing: Task<Void, Never>?
    private var drawn: Drawing?
    private var generation = 0
    private var isStopped = true

    init(book: NoteBook) {
        self.book = book
        layOut()
        listen()
    }

    private var lists: [SidebarList] { [pinnedList, recentList] }

    func start() {
        guard isStopped else { return }
        isStopped = false
        drawn = nil
        follow()
    }

    func stop() {
        isStopped = true
        generation += 1
        growing?.cancel()
        growing = nil
    }

    func focusChosen() {
        guard !WindowKeyboard.waits(for: view, { [weak self] in self?.focusChosen() }) else { return }
        let row = book.selection.flatMap { rows[NoteKey($0)] }?.entry.view
        guard (try? row?.focus(.programmatic)) != true, let newButton else { return }
        _ = try? newButton.focus(.programmatic)
    }

    private func layOut() {
        view.background = WindowsTheme.innerRail.brush
        let add = DesignParts.iconButton("\u{E710}", name: L10n.string("New note"), side: 24) { [weak self] in self?.onNew() }
        newButton = add
        let top = ConnectorSetupParts.ending(topHeading, [add])
        top.columnSpacing = 0
        SidebarStyle.least(SidebarStyle.headerHeight, of: top)
        recentHeading.margin = DesignParts.sides(0, 12, 0, 6)
        empty.margin = DesignParts.sides(0, 4)
        for words in [topHeading, recentHeading] { try? AutomationProperties.setHeadingLevel(words, .level2) }
        for part in [top, recentHeading, empty] as [FrameworkElement] {
            let own = part.margin
            part.margin = Thickness(left: 11, top: own.top, right: 2, bottom: own.bottom)
        }
        for list in lists { list.view.margin = DesignParts.sides(-SidebarStyle.rowInset) }
        for part in [top, pinnedList.view, recentHeading, empty, recentList.view] as [UIElement] { content.children.append(part) }
        content.padding = Thickness(left: 6 + SidebarStyle.rowInset, top: 8, right: 6 + SidebarStyle.rowInset, bottom: 12)
        scroller.content = content
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        view.children.append(scroller)
        try? AutomationProperties.setName(pinnedList.view, L10n.string("Pinned"))
        try? AutomationProperties.setName(recentList.view, L10n.string("Recent"))
    }

    private func listen() {
        for list in lists {
            list.onPick = { [weak self] in self?.pick($0) }
            list.onPickShown = { [weak self] in
                if let self, let name = self.book.selection { self.onOpen(name) }
            }
            list.makeMore = { [weak self] in self?.reachMore(atEnd: $0) ?? false }
        }
        SidebarRowSteps.follow(view) { [weak self] in self?.lists ?? [] }
        scroller.viewChanged.addHandler { [weak self] _, _ in self?.showMoreAtEnd() }
        scroller.sizeChanged.addHandler { [weak self] _, _ in self?.showMoreAtEnd() }
    }

    private func pick(_ key: String) {
        guard let name = names[key] else { return }
        onOpen(name)
        choose()
    }

    private func choose() {
        let chosen = book.selection.map { NoteKey($0) }, key = names.first { NoteKey($0.value) == chosen }?.key
        for list in lists { list.choose(key.flatMap { list.keys.contains($0) ? $0 : nil }) }
    }

    private func follow() {
        guard !isStopped else { return }
        generation += 1
        let current = generation
        let drawing = withObservationTracking {
            read()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        draw(drawing)
    }

    private func read() -> Drawing {
        _ = CurrentDay.shared.start
        let ordered = book.ordered, selection = book.selection.map { NoteKey($0) }
        let keys = (ordered.pinned + ordered.recent).map { NoteKey($0.name) }
        if steps.hidesSome(of: keys.count) { steps.keep(Set(rows.keys), chosen: selection, in: keys) }
        func states(_ notes: [NoteSummary], isPinned: Bool, atMost limit: Int) -> [NoteRow.State] {
            notes.prefix(max(0, limit)).map { NoteRow.State($0, isPinned: isPinned, time: MailText.listTime($0.modified)) }
        }
        return Drawing(pinned: states(ordered.pinned, isPinned: true, atMost: steps.limit),
                       recent: states(ordered.recent, isPinned: false, atMost: steps.limit - ordered.pinned.count),
                       count: keys.count, selection: selection, hasListed: book.hasListed)
    }

    private func draw(_ next: Drawing) {
        guard next != drawn else { return }
        drawn = next
        topHeading.text = L10n.string(next.pinned.isEmpty ? "Recent" : "Pinned")
        ConnectorSetupParts.show(pinnedList.view, when: !next.pinned.isEmpty)
        ConnectorSetupParts.show(recentHeading, when: !next.pinned.isEmpty)
        ConnectorSetupParts.show(empty, when: next.hasListed && next.count == 0)
        drawRows(next)
    }

    private func drawRows(_ next: Drawing) {
        let all = next.rows.map(\.key)
        let made = Set(steps.pass(all, made: Set(rows.keys), atOnce: Self.rowsAtOnce))
        var kept: [NoteKey: NoteRow] = [:]
        names = [:]
        func filled(_ states: [NoteRow.State]) -> [SidebarList.Row] {
            states.filter { made.contains($0.key) }.map { state in
                let row = rows[state.key] ?? makeRow(), key = "note:" + state.name
                row.show(state)
                kept[state.key] = row
                names[key] = state.name
                return (key: key, item: row.entry)
            }
        }
        let plans = [(list: pinnedList, rows: filled(next.pinned)), (list: recentList, rows: filled(next.recent))]
        rows = kept
        let lists = lists, held = SidebarHeldRow(in: lists)
        let focused = held == nil ? nil : lists.flatMap(\.listed).first { $0.view.focusState != .unfocused }
        SidebarList.take(plans)
        choose()
        if let held, focused?.view.focusState == .unfocused {
            var isHeld = false
            content.holdStill { isHeld = held.restore(in: lists) != nil }
            if !isHeld, lists.allSatisfy(\.keys.isEmpty), let newButton { WindowKeyboard.give(to: newButton) }
        }
        growSoon(isDone: ListRowSteps.holdsAll(all, made: made))
    }

    private func makeRow() -> NoteRow {
        let book = book
        return NoteRow(actions: .init(togglePin: { book.togglePin($0) },
                                      reveal: { if let url = book.url(of: $0) { WindowsFileExplorer.reveal(url) } },
                                      remove: { book.moveToTrash($0) }))
    }

    private func growSoon(isDone: Bool) {
        growing?.cancel()
        growing = isDone || isStopped ? nil : Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled, let self, let drawn = self.drawn else { return }
            self.growing = nil
            self.drawRows(drawn)
        }
    }

    private func showMoreAtEnd() {
        guard !isStopped, growing == nil, let drawn, drawn.rows.count < drawn.count, scroller.actualHeight > 0,
              scroller.verticalOffset >= scroller.scrollableHeight - Self.nearEnd else { return }
        steps.showMore()
        follow()
    }

    private func reachMore(atEnd: Bool) -> Bool {
        guard !isStopped, let drawn, rows.count < drawn.count else { return false }
        if atEnd { steps.reachEnd(of: drawn.count) } else if drawn.rows.count < drawn.count { steps.showMore() }
        follow()
        if let drawn = self.drawn, rows.count < drawn.rows.count { drawRows(drawn) }
        try? scroller.updateLayout()
        return true
    }
}
