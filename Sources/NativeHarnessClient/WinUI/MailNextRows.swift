import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class MailNextRows {
    struct Doors {
        var openInNewTab: (@MainActor (MailThreadKey) -> Void)?
        var openLink: @MainActor (URL) -> Void
        var drag: @MainActor () -> MailNextDrag
        var takeKeyboard: @MainActor () -> Void
        var print: @MainActor (WindowsMailPrint.Way) -> Void
    }

    struct Place: Equatable {
        var mailbox: MailboxSelection
        var search: String
        var person: MailFavorite.ID?
        var filter: MailListFilter
    }

    struct State: Equatable {
        enum More { case none, scrolls, button }

        var place: Place
        var note: String?
        var failure: String?
        var promotions: MailPromotionsLine?
        var rows: [MailNextThreadRow.State]
        var count: Int
        var selection: MailThreadKey?
        var isPicking: Bool
        var ending: String?
        var more: More
        var isBusy: Bool
    }

    private static let rowsAtOnce = 15

    let view = ScrollViewer()
    private let center: MailboxCenter
    private let window: MailWindowState
    private let doors: Doors
    private let log: QAEventLog
    private let content = StackPanel()
    private let list = SidebarList()
    private let note = SidebarStyle.label("", size: DesignParts.captionSize)
    private let failure = SidebarStyle.label("", size: DesignParts.captionSize)
    private let ending = SidebarStyle.label("", size: DesignParts.captionSize)
    private let more = Border()
    private let promotions = MailNextPromotionsRow()
    private let flyout: MailThreadFlyout
    private let menuThread: MenuThread
    private lazy var loadMore = DesignWaitingButton(L10n.string("Load more"), as: .quiet, size: .small) { [weak self] in
        self?.loadByButton()
    }
    private lazy var quick = MailNextQuickActions { [weak self] key, change in
        guard let self else { return }
        self.window.apply(change, to: [key], in: self.center)
    }
    private var rows: [MailThreadKey: MailNextThreadRow] = [:]
    private var keys: [String: MailThreadKey] = [:]
    private var times: [MailThreadKey: (date: Date, words: String)] = [:]
    private var timesDay = Date.distantPast
    private var steps = ListRowSteps()
    private var listed: Place?
    private var growing: Task<Void, Never>?
    private var drawn: State?
    private var isStopped = true
    private weak var taskDrag: TaskDrag?
    private var dragged: Set<MailThreadKey> = []

    @MainActor
    private final class MenuThread {
        var key: MailThreadKey?
        var row: FrameworkElement?
    }

    init(questions: MailFolderQuestions, doors: Doors, log: QAEventLog) {
        let center = questions.center, window = questions.window, menuThread = MenuThread()
        self.center = center
        self.window = window
        self.doors = doors
        self.log = log
        self.menuThread = menuThread
        flyout = MailThreadFlyout(
            questions: questions, move: MailMoveFlyout(center: center, window: window),
            doors: .init(threads: {
                let thread = menuThread.key.flatMap { key in window.rows(in: center).first { $0.id == key } }
                return thread.map { window.targets(of: $0, in: center) } ?? []
            }, anchor: { menuThread.row }, openInNewTab: doors.openInNewTab,
            openLink: doors.openLink, print: doors.print))
        layOut()
        listen()
    }

    func start() {
        isStopped = false
        drawn = nil
        times = [:]
    }

    func stop() {
        isStopped = true
        growing?.cancel()
        growing = nil
        quick.hide()
    }

    func focusChosen() -> Bool {
        guard let row = window.selection.flatMap({ rows[$0] })?.entry.view ?? list.listed.first?.view else { return false }
        return WindowKeyboard.give(.programmatic, to: row)
    }

    var hasChosen: Bool { window.selection.map { rows[$0] != nil } ?? false }

    private func layOut() {
        try? AutomationProperties.setName(list.view, L10n.string("Mail"))
        list.view.margin = DesignParts.sides(-SidebarStyle.rowInset)
        let side = Double(DesignSpaceMetrics.s8)
        for words in [note, failure, ending] {
            WholeWords.wrap(words)
            words.margin = DesignParts.sides(11, 6)
            words.visibility = .collapsed
        }
        promotions.view.visibility = .collapsed
        promotions.view.margin = DesignParts.sides(0, 0, 0, 2)
        more.minHeight = 32
        more.visibility = .collapsed
        for part in [note, failure, promotions.view, list.view, ending, more] as [UIElement] { content.children.append(part) }
        content.margin = DesignParts.sides(side - 2, 0, side - 2, 12)
        view.content = content
        view.verticalScrollBarVisibility = .auto
        view.horizontalScrollBarVisibility = .disabled
    }

    private func listen() {
        promotions.onOpen = { [weak self] in
            guard let self else { return }
            self.window.show(.promotions, in: self.center)
        }
        list.onPick = { [weak self] key in
            guard let self, let thread = self.keys[key] else { return }
            self.click(thread, as: .open)
        }
        list.view.previewKeyDown.addHandler { [weak self] _, args in
            if let args { self?.take(args) }
        }
        view.viewChanged.addHandler { [weak self] _, _ in self?.loadMoreAtEnd() }
        view.sizeChanged.addHandler { [weak self] _, _ in self?.loadMoreAtEnd() }
        view.loaded.addHandler { [weak self] _, _ in self?.offerDrags() }
    }

    private func click(_ key: MailThreadKey, as click: MailListClick) {
        window.click(key, as: click, in: center)
        if window.picks.isActive { list.choose(nil) }
    }

    private func take(_ args: KeyRoutedEventArgs) {
        guard !TaskKeys.isAltDown, let row = args.originalSource as? ListViewItem, let place = list.index(of: row) else { return }
        let isControlDown = TaskKeys.isControlDown, isShiftDown = TaskKeys.isShiftDown, isPicking = window.picks.isActive
        switch args.key {
        case .space:
            guard let click = WindowsMailList.space(isControlDown: isControlDown, isShiftDown: isShiftDown, isPicking: isPicking)
            else { return }
            args.handled = true
            if !args.keyStatus.wasKeyDown, let key = keys[list.keys[place]] { self.click(key, as: click) }
        case .enter where isPicking && !isControlDown && !isShiftDown:
            args.handled = true
            if !args.keyStatus.wasKeyDown, let key = keys[list.keys[place]] { click(key, as: .open) }
        case .end where !isControlDown && !isShiftDown:
            if goToEnd() { args.handled = true }
        default: break
        }
    }

    private func loadByButton() {
        guard !loadMore.isWaiting else { return }
        loadMore.isWaiting = true
        let center = center, mailbox = window.mailbox
        Task { [weak self] in
            await center.loadMore(mailbox)
            self?.loadMore.isWaiting = false
        }
    }

    private func loadMoreAtEnd() {
        guard !isStopped, let drawn, growing == nil, view.actualHeight > 0,
              view.verticalOffset >= view.scrollableHeight - 240 else { return }
        guard drawn.rows.count == drawn.count else {
            steps.showMore()
            return redraw()
        }
        guard drawn.more == .scrolls else { return }
        let center = center, mailbox = window.mailbox
        Task { await center.loadMore(mailbox) }
    }

    private func redraw() {
        if let drawn { draw(read(isBusy: drawn.isBusy)) }
    }

    private func goToEnd() -> Bool {
        guard !isStopped, let drawn, list.keys.count < drawn.count else { return false }
        steps.reachEnd(of: drawn.count)
        redraw()
        if let last = self.drawn?.rows.last, rows[last.thread.id] == nil { growRows() }
        try? view.updateLayout()
        _ = try? view.changeView(nil, view.scrollableHeight, nil, true)
        guard let last = list.listed.last else { return true }
        if window.picks.isActive { _ = try? last.view.focus(.keyboard) } else { list.step(to: list.keys.count - 1) }
        return true
    }

    func read(isBusy: Bool) -> State {
        _ = CurrentDay.shared.start
        let mailbox = window.mailbox, results = window.searchResults, filter = window.filter
        let role = results == nil ? window.role(in: center) : nil, picks = window.picks
        let showsAccount = center.accounts.count > 1 && mailbox.accountID == nil
        var seen: Set<MailThreadKey> = []
        let threads = window.rows(in: center).filter { seen.insert($0.id).inserted }
        let place = Place(mailbox: mailbox, search: window.searchText, person: window.person?.id, filter: filter)
        let owner = mailbox.accountID.flatMap(center.account), folder = results == nil ? center.folder(mailbox) : nil
        let accounts = Dictionary(center.accounts.enumerated().map { ($1.id, (index: $0, account: $1)) },
                                  uniquingKeysWith: { first, _ in first })
        let canRead = results == nil && window.searchText.isEmpty && center.hasMore(mailbox)
        let day = Calendar.current.startOfDay(for: .now)
        if day != timesDay {
            timesDay = day
            times = [:]
        }
        return State(
            place: place,
            note: folder.flatMap { folder in
                folder.role.isSetAside ? owner.map { MailListText.note(on: folder.role, provider: $0.provider) } : nil
            },
            failure: MailListText.failure(in: center, window: window),
            promotions: MailPromotionsLine.line(in: center, window: window),
            rows: reached(threads, at: place).map { thread in
                let account = accounts[thread.id.accountID], place = role ?? window.role(of: thread, in: center)
                return MailNextThreadRow.State(
                    thread: thread, me: account?.account.address, account: showsAccount ? account?.account : nil,
                    tint: account?.index ?? 0, isSetAside: place?.isSetAside == true, time: time(of: thread),
                    isPicked: picks.isActive ? picks.contains(thread.id) : nil)
            },
            count: threads.count, selection: window.selection, isPicking: picks.isActive,
            ending: !threads.isEmpty ? MailListText.ending(in: center, window: window)
                : filter.isActive && !center.isLoading ? L10n.string("No messages found")
                : MailListText.empty(in: center, window: window),
            more: !canRead ? .none : filter.isActive || center.stalledMore.contains(mailbox) ? .button
                : threads.isEmpty ? .none : .scrolls,
            isBusy: isBusy)
    }

    private func reached(_ threads: [MailThreadSummary], at place: Place) -> [MailThreadSummary] {
        if place == listed {
            if steps.hidesSome(of: threads.count) { steps.keep(Set(rows.keys), chosen: window.selection, in: threads.map(\.id)) }
        } else {
            listed = place
            times = [:]
            steps = ListRowSteps()
            steps.keep([], chosen: window.selection, in: threads.map(\.id))
        }
        return Array(threads.prefix(steps.limit))
    }

    private func time(of thread: MailThreadSummary) -> String {
        if let known = times[thread.id], known.date == thread.date { return known.words }
        let words = MailText.listTime(thread.date)
        times[thread.id] = (thread.date, words)
        return words
    }

    func draw(_ next: State) {
        guard !isStopped, next != drawn else { return }
        let last = drawn
        let keepsRows = last.map { $0.place == next.place && $0.rows == next.rows && $0.isPicking == next.isPicking } ?? false
        let keepsHead = last?.note == next.note && last?.failure == next.failure && last?.promotions == next.promotions
        let held = keepsRows && keepsHead ? nil : heldRow(in: next)
        drawn = next
        ConnectorSetupParts.show(next.note, in: note)
        ConnectorSetupParts.show(next.failure, in: failure)
        if next.promotions == nil, KeptKeyboard(in: promotions.view) != nil { doors.takeKeyboard() }
        promotions.show(next.promotions)
        ConnectorSetupParts.show(next.rows.count < next.count ? nil : next.ending, in: ending)
        drawMore(next)
        if keepsRows { list.choose(next.isPicking ? nil : next.selection.map(Self.key)) } else { drawRows(next) }
        if let held { hold(held) }
        if let last, last.place != next.place { _ = try? view.changeView(nil, 0, nil, true) }
        if last?.count != next.count { log.write("mail list: \(next.count) rows") }
        guard next.more == .scrolls || next.rows.count < next.count, growing == nil else { return }
        try? view.updateLayout()
        loadMoreAtEnd()
    }

    private func drawMore(_ next: State) {
        if next.more != .button, more.child != nil, KeptKeyboard(in: more) != nil { doors.takeKeyboard() }
        ConnectorSetupParts.show(more, when: next.more != .none)
        switch next.more {
        case .none: more.child = nil
        case .button:
            loadMore.view.horizontalAlignment = .center
            loadMore.view.margin = DesignParts.sides(0, 4)
            if (more.child as? Button) == nil { more.child = loadMore.view }
        case .scrolls:
            guard (more.child as? Grid) == nil else { return }
            let ring = DesignProgressParts.spinner(named: L10n.string("Loading mail…"), isLarge: true)
            ring.horizontalAlignment = .center
            more.child = ring
        }
    }

    private func heldRow(in next: State) -> (row: MailNextThreadRow, place: Double)? {
        guard let drawn, drawn.place == next.place, view.verticalOffset > 0 else { return nil }
        let made = drawn.rows.compactMap { state in rows[state.thread.id].map { (id: state.thread.id, row: $0) } }
        guard let first = made.first, let start = top(of: first.row, in: view), start < 0 else { return nil }
        let stays = Set(next.rows.map(\.thread.id))
        let shown = WindowsMailList.first(of: made.count) { place in
            let row = made[place].row
            return top(of: row, in: view).map { $0 + row.entry.view.actualHeight > 0 } ?? true
        }
        for (id, row) in made[shown...] where stays.contains(id) {
            guard let top = top(of: row, in: view), top + row.entry.view.actualHeight > 0 else { continue }
            guard top < view.viewportHeight, let place = self.top(of: row, in: content) else { return nil }
            return (row, place)
        }
        return nil
    }

    private func top(of row: MailNextThreadRow, in part: UIElement) -> Double? {
        guard row.entry.view.actualHeight > 0 else { return nil }
        return (try? row.entry.view.transformToVisual(part)?.transformPoint(Point(x: 0, y: 0)).y).map(Double.init)
    }

    private func hold(_ held: (row: MailNextThreadRow, place: Double)) {
        try? view.updateLayout()
        guard let place = top(of: held.row, in: content), abs(place - held.place) > 1 else { return }
        _ = try? view.changeView(nil, max(0, view.verticalOffset + place - held.place), nil, true)
        try? view.updateLayout()
    }

    private func drawRows(_ next: State) {
        let made = Set(steps.pass(next.rows.map(\.thread.id), made: Set(rows.keys), atOnce: Self.rowsAtOnce))
        var kept: [MailThreadKey: MailNextThreadRow] = [:]
        keys = [:]
        let filled = next.rows.filter { made.contains($0.thread.id) }.map { state in
            let id = state.thread.id, row = rows[id] ?? makeRow(id)
            row.show(state)
            kept[id] = row
            let key = Self.key(id)
            keys[key] = id
            return (key: key, item: row.entry)
        }
        rows = kept
        dragged.formIntersection(kept.keys)
        showQuick()
        let held = SidebarHeldRow(in: [list])
        let focused = held == nil ? nil : list.listed.first { $0.view.focusState != .unfocused }
        if !list.keys.isEmpty, !list.keys.contains(where: { keys[$0] != nil }) { list.empty() }
        list.take(filled)
        if list.view.singleSelectionFollowsFocus == next.isPicking { list.view.singleSelectionFollowsFocus = !next.isPicking }
        list.choose(next.isPicking ? nil : window.selection.map(Self.key))
        if let held, focused?.view.focusState == .unfocused {
            if filled.isEmpty { doors.takeKeyboard() } else { content.holdStill { _ = held.restore(in: [list]) } }
        }
        offerDrags()
        growSoon(isDone: ListRowSteps.holdsAll(next.rows.map(\.thread.id), made: made))
    }

    private func makeRow(_ id: MailThreadKey) -> MailNextThreadRow {
        let row = MailNextThreadRow(), menuThread = menuThread, menu = flyout.menu
        row.entry.view.pointerEntered.addHandler { [weak self] _, args in
            if args?.pointer?.pointerDeviceType != .touch { self?.point(at: id) }
        }
        row.entry.view.pointerExited.addHandler { [weak self] _, _ in
            if self?.quick.key == id { self?.quick.hide() }
        }
        row.grid.pointerPressed.addHandler { [weak self] sender, args in
            guard let self, let args, let grid = sender as? Grid,
                  (try? args.getCurrentPoint(grid).properties)?.isLeftButtonPressed == true else { return }
            let click = WindowsMailList.click(isControlDown: TaskKeys.isControlDown, isShiftDown: TaskKeys.isShiftDown)
            guard click != .open else { return }
            args.handled = true
            self.click(id, as: click)
            if let row = self.rows[id] { WindowKeyboard.give(.pointer, to: row.entry.view) }
        }
        SidePanelParts.offerMenu(on: row.entry.view) { [weak self] in
            guard let self else { return nil }
            menuThread.key = id
            menuThread.row = self.rows[id]?.entry.view
            return menu
        }
        return row
    }

    private func point(at id: MailThreadKey) {
        guard let row = rows[id], let state = row.drawn, state.isPicked == nil else { return quick.hide() }
        let menu = MailThreadMenu([state.thread], in: window, center)
        quick.show(WindowsMailQuickAction.offered(menu), on: row, of: id)
    }

    private func showQuick() {
        guard let key = quick.key else { return }
        if rows[key] == nil { quick.hide() } else { point(at: key) }
    }

    private func offerDrags() {
        if taskDrag == nil { taskDrag = TaskDrag.inWindow(of: view) }
        guard let taskDrag else { return }
        for (id, row) in rows where dragged.insert(id).inserted {
            taskDrag.offer(on: row.grid, within: row.entry.view) { [weak self] in
                self?.rows[id]?.drawn.flatMap { self?.doors.drag().start(of: $0.thread) }
            }
        }
    }

    private func growSoon(isDone: Bool) {
        growing?.cancel()
        growing = isDone || isStopped ? nil : Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled, let self else { return }
            self.growing = nil
            self.growRows()
            guard self.growing == nil else { return }
            try? self.view.updateLayout()
            self.loadMoreAtEnd()
        }
    }

    private func growRows() {
        guard !isStopped, let drawn else { return }
        let held = heldRow(in: drawn)
        drawRows(drawn)
        if let held { hold(held) }
    }

    private static func key(_ id: MailThreadKey) -> String { "\(id.accountID.uuidString)/\(id.threadID)" }
}

@MainActor
final class MailNextPromotionsRow {
    let view = Button()
    var onOpen: @MainActor () -> Void = {}
    private let names = ComposerParts.label("", size: DesignParts.captionSize, weight: 400)
    private let count = ConversationStyle.steady(ComposerParts.label("", size: DesignParts.wordSize, weight: 400))
    private var drawn: MailPromotionsLine?

    init() {
        let title = L10n.string("Promotions & news")
        ComposerParts.styleFlat(view, radius: Double(DesignRadiusMetrics.row) + 2)
        DesignParts.ring(around: view)
        view.horizontalAlignment = .stretch
        view.horizontalContentAlignment = .stretch
        view.padding = DesignParts.sides(11, 4)
        view.minHeight = Double(DesignMailMetrics.promotions)
        let line = Grid()
        line.columnSpacing = 10
        SidebarStyle.columns(line, [SidebarStyle.sign(20, size: 14), SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        let words = ConnectorSetupParts.column(spacing: 2, [
            ComposerParts.label(title, size: DesignParts.wordSize, color: WindowsTheme.text, weight: 500), names,
        ])
        words.verticalAlignment = .center
        let parts: [FrameworkElement] = [ComposerParts.glyph("\u{E789}", size: 14), words, count,
                                         ComposerParts.glyph("\u{E76C}", size: 9)]
        for (column, part) in parts.enumerated() {
            try? Grid.setColumn(part, Int32(column))
            line.children.append(part)
        }
        view.content = line
        view.click.addHandler { [weak self] _, _ in self?.onOpen() }
    }

    func show(_ line: MailPromotionsLine?) {
        guard line != drawn else { return }
        drawn = line
        view.visibility = line == nil ? .collapsed : .visible
        guard let line else { return }
        names.text = line.names
        count.text = "\(line.count)"
        let words = [L10n.string("Promotions & news"), L10n.format("%lld unread", line.count), line.names]
        try? AutomationProperties.setName(view, words.joined(separator: ", "))
    }
}
