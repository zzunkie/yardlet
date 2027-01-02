import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class MailListPane {
    struct Doors {
        var newMessage: @MainActor () -> Void
        var googleAccounts: @MainActor () -> [String] = { [] }
        var addGoogleAccounts: @MainActor () -> Void = {}
        var openConnectors: (@MainActor () -> Void)?
        var openInNewTab: (@MainActor (MailThreadKey) -> Void)?
        var print: @MainActor (WindowsMailPrint.Way) -> Void = { _ in }
    }

    private struct Drawing: Equatable {
        var search: String
        var folders: [MailFolderList.Entry]?
        var isBusy: Bool
        var title: String
        var glyph: String
        var isSetAside: Bool
        var account: String?
        var note: String?
        var failure: String?
        var rows: [MailThreadRow.State]
        var count: Int
        var selection: MailThreadKey?
        var empty: String?
        var hasMore: Bool
        var isStalled: Bool
        var google: [String]
        var canWrite: Bool
    }

    private struct Listed: Equatable {
        var mailbox: MailboxSelection
        var search: String
    }

    private static let headingButton: Double = 22
    private static let rowsAtOnce = 15

    let view = Grid()
    private let center: MailboxCenter
    private let window: MailWindowState
    private let doors: Doors
    private let search = TextBox()
    private let scroller = ScrollViewer()
    private let folders: MailFolderList
    private let threads = StackPanel()
    private let list = SidebarList()
    private let refresh: Button
    private let write: Button
    private let busy = Border()
    private let busyRing = ConversationStyle.spinner()
    private let mark = SidebarStyle.glyph(MailParts.Glyph.mail, size: 12, color: WindowsTheme.secondaryText)
    private let title = SidebarStyle.label("", size: 13, color: WindowsTheme.text, semibold: true)
    private let account = SidebarStyle.label("", size: 11)
    private let note = SidebarStyle.label("", size: 11)
    private let failure = SidebarStyle.label("", size: 12)
    private let empty = SidebarStyle.label("", size: 12)
    private let more = Border()
    private let moreRing = ConversationStyle.spinner()
    private lazy var loadMore = ConversationStyle.grayButton(L10n.string("Load more")) { [weak self] in
        guard let self else { return }
        let center = self.center, mailbox = self.window.mailbox
        Task { await center.loadMore(mailbox) }
    }
    private let google = StackPanel()
    private let googleWords = SidebarStyle.label("", size: 11)
    private var rows: [MailThreadKey: MailThreadRow] = [:]
    private var keys: [String: MailThreadKey] = [:]
    private var times: [MailThreadKey: (date: Date, words: String)] = [:]
    private var timesDay = Date.distantPast
    private var steps = ListRowSteps()
    private var listed: Listed?
    private var growing: Task<Void, Never>?
    private var typed = ""
    private var waiting: Task<Void, Never>?
    private var drawn: Drawing?
    private var generation = 0
    private var isStopped = true

    init(center: MailboxCenter, window: MailWindowState, doors: Doors) {
        self.center = center
        self.window = window
        self.doors = doors
        folders = MailFolderList(center: center, window: window, openConnectors: doors.openConnectors)
        refresh = MailParts.iconButton(MailParts.Glyph.refresh, name: L10n.string("Refresh mail"), size: 11,
                                        side: Self.headingButton) {}
        write = MailParts.iconButton(MailParts.Glyph.write, name: L10n.string("New message"), size: 11, side: Self.headingButton,
                                      action: doors.newMessage)
        for button in [refresh, write] {
            (button.content as? FontIcon)?.foreground = WindowsTheme.secondaryText.brush
        }
        layOut()
        listen()
    }

    func start() {
        guard isStopped else { return }
        isStopped = false
        drawn = nil
        times = [:]
        follow()
    }

    func stop() {
        isStopped = true
        generation += 1
        growing?.cancel()
        growing = nil
    }

    func writeNew() { doors.newMessage() }

    func focusSearch() {
        try? view.updateLayout()
        _ = try? search.focus(.programmatic)
        try? search.selectAll()
    }

    func focusChosen() {
        guard !WindowKeyboard.waits(for: view, { [weak self] in self?.focusChosen() }) else { return }
        guard let row = window.selection.flatMap({ rows[$0] }), (try? row.entry.view.focus(.programmatic)) == true else {
            return focusSearch()
        }
    }

    private func layOut() {
        view.background = WindowsTheme.innerRail.brush
        MailParts.rows(view, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        view.children.append(makeSearch())
        threads.children.append(makeHeading())
        list.view.margin = Thickness(left: -SidebarStyle.rowInset, top: 0, right: -SidebarStyle.rowInset, bottom: 0)
        try? AutomationProperties.setName(list.view, L10n.string("Mail"))
        threads.children.append(list.view)
        WholeWords.wrap(empty)
        empty.margin = Thickness(left: 10, top: 10, right: 10, bottom: 10)
        threads.children.append(empty)
        more.height = 32
        moreRing.horizontalAlignment = .center
        threads.children.append(more)
        let lists = Grid()
        lists.padding = Thickness(left: 6, top: 4, right: 6, bottom: 12)
        lists.children.append(threads)
        lists.children.append(folders.view)
        scroller.content = lists
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        try? Grid.setRow(scroller, 1)
        view.children.append(scroller)
        let foot = makeGoogleNote()
        try? Grid.setRow(foot, 2)
        view.children.append(foot)
    }

    private func makeSearch() -> Grid {
        let row = Grid()
        row.margin = Thickness(left: 8, top: 10, right: 8, bottom: 6)
        search.placeholderText = L10n.string("Search mail")
        try? AutomationProperties.setName(search, L10n.string("Search mail"))
        search.fontSize = SidebarStyle.titleFontSize
        search.minHeight = SidebarStyle.rowHeight
        search.padding = Thickness(left: SidebarStyle.gutterWidth, top: 6, right: 8, bottom: 5)
        SidebarStyle.styleSearch(search, cornerRadius: SidebarStyle.rowCornerRadius, fill: WindowsTheme.searchFill)
        row.children.append(search)
        let magnifier = SidebarStyle.glyph(MailParts.Glyph.search, size: 12, color: WindowsTheme.secondaryText)
        magnifier.width = SidebarStyle.gutterWidth
        magnifier.horizontalAlignment = .left
        magnifier.verticalAlignment = .center
        magnifier.isHitTestVisible = false
        row.children.append(magnifier)
        return row
    }

    private func makeHeading() -> StackPanel {
        let back = ConversationStyle.plainButton(
            ConnectorSetupParts.line(spacing: 4, [SidebarStyle.glyph("\u{E76B}", size: 10, color: WindowsTheme.secondaryText),
                                                  SidebarStyle.label(L10n.string("Mailboxes"), semibold: true)]),
            name: L10n.string("Mailboxes")) { [weak self] in self?.showFolders() }
        back.minHeight = Self.headingButton
        busy.minWidth = Self.headingButton
        busyRing.horizontalAlignment = .center
        busy.child = busyRing
        busy.isHitTestVisible = false
        let reading = Grid()
        reading.children.append(refresh)
        reading.children.append(busy)
        let top = ConnectorSetupParts.ending(back, [write, reading])
        top.columnSpacing = 0
        let name = Grid()
        name.columnSpacing = 6
        SidebarStyle.columns(name, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        for (column, element) in ([mark, title, account] as [FrameworkElement]).enumerated() {
            try? Grid.setColumn(element, Int32(column))
            name.children.append(element)
        }
        for words in [note, failure] {
            WholeWords.wrap(words)
        }
        let heading = StackPanel()
        heading.spacing = 4
        heading.margin = Thickness(left: 7, top: 0, right: 9, bottom: 6)
        for line in [name, note, failure] as [FrameworkElement] { line.margin = Thickness(left: 2, top: 0, right: 0, bottom: 0) }
        for part in [top, name, note, failure] as [UIElement] { heading.children.append(part) }
        return heading
    }

    private func makeGoogleNote() -> StackPanel {
        google.spacing = 4
        google.margin = Thickness(left: 12, top: 0, right: 12, bottom: 10)
        let line = SidePanelParts.rule()
        line.margin = Thickness(left: -12, top: 0, right: -12, bottom: 4)
        WholeWords.wrap(googleWords, lines: 2)
        google.children.append(line)
        google.children.append(googleWords)
        let add = ConnectorSetupParts.link(L10n.string("Add to Mail…")) { [doors] in doors.addGoogleAccounts() }
        add.fontSize = 11.5
        add.fontWeight = UWP.FontWeight(weight: 500)
        google.children.append(add)
        google.visibility = .collapsed
        return google
    }

    private func listen() {
        search.textChanged.addHandler { [weak self] _, _ in self?.searched() }
        search.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, args.key == .enter else { return }
            args.handled = true
            self.searched()
            self.waiting?.cancel()
            self.window.showsFolders = false
            self.window.runSearch(in: self.center)
        }
        refresh.click.addHandler { [weak self] _, _ in self?.reload() }
        list.onPick = { [weak self] key in
            guard let self, let thread = self.keys[key] else { return }
            self.window.select(thread, in: self.center)
        }
        list.view.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, args.key == .end, !TaskKeys.isControlDown, !TaskKeys.isShiftDown, !TaskKeys.isAltDown
            else { return }
            if self.goToEnd() { args.handled = true }
        }
        scroller.viewChanged.addHandler { [weak self] _, _ in self?.loadMoreAtEnd() }
        scroller.sizeChanged.addHandler { [weak self] _, _ in self?.loadMoreAtEnd() }
    }

    private func searched() {
        let text = search.text
        guard text != typed else { return }
        typed = text
        window.searchText = text
        waiting?.cancel()
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return window.clearSearch() }
        window.showsFolders = false
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.window.runSearch(in: self.center)
        }
    }

    private func showFolders() {
        window.showsFolders = true
        _ = try? scroller.changeView(nil, 0, nil, true)
    }

    private func reload() {
        guard drawn?.isBusy != true else { return }
        let center = center, mailbox = window.mailbox
        Task { await center.refresh() }
        Task { await center.load(mailbox) }
    }

    private func loadMoreAtEnd() {
        guard !isStopped, let drawn, drawn.folders == nil, growing == nil, scroller.actualHeight > 0,
              scroller.verticalOffset >= scroller.scrollableHeight - 240 else { return }
        guard drawn.rows.count == drawn.count else {
            steps.showMore()
            return follow()
        }
        guard drawn.hasMore, !drawn.isStalled else { return }
        let center = center, mailbox = window.mailbox
        Task { await center.loadMore(mailbox) }
    }

    private func goToEnd() -> Bool {
        guard !isStopped, let drawn, drawn.folders == nil, list.keys.count < drawn.count else { return false }
        steps.reachEnd(of: drawn.count)
        follow()
        if let last = self.drawn?.rows.last, rows[last.thread.id] == nil { growRows() }
        try? scroller.updateLayout()
        _ = try? scroller.changeView(nil, scroller.scrollableHeight, nil, true)
        list.step(to: list.keys.count - 1)
        return true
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
        let mailbox = window.mailbox, folder = center.folder(mailbox), results = window.searchResults
        let showsFolders = window.showsFolders
        let showsAccount = mailbox == .allInboxes && center.accounts.count > 1
        let isSetAside = folder?.role.isSetAside == true
        var listed: Set<MailThreadKey> = []
        let threads = showsFolders ? [] : window.rows(in: center).filter { listed.insert($0.id).inserted }
        let owner = mailbox.accountID.flatMap(center.account), selection = window.selection
        let shown = showsFolders ? threads : reached(threads, chosen: selection)
        let isStalled = center.stalledMore.contains(mailbox)
        return Drawing(
            search: window.searchText, folders: showsFolders ? MailFolderList.entries(in: center, window: window) : nil,
            isBusy: center.isLoading || window.isSearching || center.loadingFolders.contains(mailbox),
            title: MailListText.title(in: center, window: window),
            glyph: MailParts.glyph(of: results != nil ? nil : folder?.role, all: results == nil && mailbox == .allInboxes,
                                   provider: owner?.provider),
            isSetAside: isSetAside, account: owner?.shortName,
            note: results == nil && isSetAside
                ? owner.map { MailListText.note(on: folder?.role ?? .trash, provider: $0.provider) } : nil,
            failure: MailListText.failure(in: center, window: window),
            rows: shown.map { thread in
                let account = center.account(thread.id.accountID)
                return MailThreadRow.State(thread: thread, me: account?.address, account: showsAccount ? account : nil,
                                           isSetAside: isSetAside, time: time(of: thread))
            },
            count: threads.count, selection: selection,
            empty: showsFolders ? nil
                : threads.isEmpty ? MailListText.empty(in: center, window: window) : MailListText.ending(in: center, window: window),
            hasMore: (!threads.isEmpty || isStalled) && results == nil && window.searchText.isEmpty && center.hasMore(mailbox),
            isStalled: isStalled,
            google: doors.googleAccounts(), canWrite: !window.isLeaving)
    }

    private func reached(_ threads: [MailThreadSummary], chosen: MailThreadKey?) -> [MailThreadSummary] {
        let place = Listed(mailbox: window.mailbox, search: window.searchText)
        if place == listed {
            if steps.hidesSome(of: threads.count) { steps.keep(Set(rows.keys), chosen: chosen, in: threads.map(\.id)) }
        } else {
            listed = place
            times = [:]
            steps = ListRowSteps()
            steps.keep([], chosen: chosen, in: threads.map(\.id))
        }
        return Array(threads.prefix(steps.limit))
    }

    private func time(of thread: MailThreadSummary) -> String {
        let day = Calendar.current.startOfDay(for: .now)
        if day != timesDay {
            timesDay = day
            times = [:]
        }
        if let known = times[thread.id], known.date == thread.date { return known.words }
        let words = MailText.listTime(thread.date)
        times[thread.id] = (thread.date, words)
        return words
    }

    private func draw(_ next: Drawing) {
        guard next != drawn else { return }
        let held = heldRow(in: next)
        drawn = next
        if next.search != typed {
            typed = next.search
            search.text = next.search
            waiting?.cancel()
        }
        ConnectorSetupParts.show(folders.view, when: next.folders != nil)
        ConnectorSetupParts.show(threads, when: next.folders == nil)
        if let entries = next.folders { folders.show(entries) }
        ConnectorSetupParts.show(busy, when: next.isBusy)
        busyRing.isActive = next.isBusy
        PressUnderWay.show(next.isBusy, on: refresh, as: L10n.string("Loading mail…"))
        (refresh.content as? FontIcon)?.opacity = next.isBusy ? 0 : 1
        ConnectorSetupParts.enable(write, next.canWrite)
        mark.glyph = next.glyph
        mark.foreground = (next.isSetAside ? SidebarStyle.red : WindowsTheme.secondaryText).brush
        title.text = next.title
        account.text = next.account ?? ""
        ConnectorSetupParts.show(next.note, in: note)
        ConnectorSetupParts.show(next.failure, in: failure)
        ConnectorSetupParts.show(next.rows.count < next.count ? nil : next.empty, in: empty)
        drawMore(next)
        ConnectorSetupParts.show(google, when: !next.google.isEmpty)
        if !next.google.isEmpty {
            WholeWords.show(MailListText.missingGoogleAccounts(next.google), in: googleWords)
            try? ToolTipService.setToolTip(googleWords, next.google.joined(separator: ", "))
        }
        if next.folders == nil { drawRows(next) }
        if let held { hold(held) }
        guard next.hasMore || next.rows.count < next.count, growing == nil else { return }
        try? scroller.updateLayout()
        loadMoreAtEnd()
    }

    private func drawMore(_ next: Drawing) {
        ConnectorSetupParts.show(more, when: next.hasMore)
        moreRing.isActive = next.hasMore && next.isBusy && !next.isStalled
        guard more.child == nil || (more.child as? Button == nil) == next.isStalled else { return }
        if !next.isStalled, more.child != nil, KeptKeyboard(in: more) != nil { focusChosen() }
        loadMore.horizontalAlignment = .center
        more.child = next.isStalled ? loadMore : moreRing
        try? AutomationProperties.setName(more, next.isStalled ? "" : L10n.string("Loading mail…"))
    }

    private func heldRow(in next: Drawing) -> (row: MailThreadRow, place: Double)? {
        guard let drawn, drawn.folders == nil, next.folders == nil, drawn.title == next.title, drawn.account == next.account,
              drawn.search == next.search, let first = drawn.rows.first.flatMap({ rows[$0.thread.id] }),
              let start = top(of: first, in: scroller), start < 0 else { return nil }
        let stays = Set(next.rows.map(\.thread.id))
        for state in drawn.rows where stays.contains(state.thread.id) {
            guard let row = rows[state.thread.id], let top = top(of: row, in: scroller),
                  top + row.entry.view.actualHeight > 0 else { continue }
            guard top < scroller.viewportHeight, let place = place(of: row) else { return nil }
            return (row, place)
        }
        return nil
    }

    private func top(of row: MailThreadRow, in part: UIElement) -> Double? {
        guard row.entry.view.actualHeight > 0 else { return nil }
        return (try? row.entry.view.transformToVisual(part)?.transformPoint(Point(x: 0, y: 0)).y).map(Double.init)
    }

    private func place(of row: MailThreadRow) -> Double? {
        (scroller.content as? UIElement).flatMap { top(of: row, in: $0) }
    }

    private func hold(_ held: (row: MailThreadRow, place: Double)) {
        try? scroller.updateLayout()
        guard let place = place(of: held.row), abs(place - held.place) > 1 else { return }
        _ = try? scroller.changeView(nil, max(0, scroller.verticalOffset + place - held.place), nil, true)
        try? scroller.updateLayout()
    }

    private func drawRows(_ next: Drawing) {
        let made = Set(steps.pass(next.rows.map(\.thread.id), made: Set(rows.keys), atOnce: Self.rowsAtOnce))
        var kept: [MailThreadKey: MailThreadRow] = [:]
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
        let held = SidebarHeldRow(in: [list])
        let focused = held == nil ? nil : list.listed.first { $0.view.focusState != .unfocused }
        if !list.keys.isEmpty, !list.keys.contains(where: { keys[$0] != nil }) { list.empty() }
        list.take(filled)
        list.choose(window.selection.map(Self.key))
        if let held, focused?.view.focusState == .unfocused { threads.holdStill { _ = held.restore(in: [list]) } }
        growSoon(isDone: ListRowSteps.holdsAll(next.rows.map(\.thread.id), made: made))
    }

    private func makeRow(_ id: MailThreadKey) -> MailThreadRow {
        let row = MailThreadRow()
        guard let openInNewTab = doors.openInNewTab else { return row }
        let menu = MenuFlyout()
        menu.items.append(TaskActions.item(L10n.string("Open in New Tab")) { openInNewTab(id) })
        DesignMenus.dress(menu, of: .mail)
        row.entry.view.contextFlyout = menu
        return row
    }

    private func growSoon(isDone: Bool) {
        growing?.cancel()
        growing = isDone || isStopped ? nil : Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled, let self else { return }
            self.growing = nil
            self.growRows()
            guard self.growing == nil else { return }
            try? self.scroller.updateLayout()
            self.loadMoreAtEnd()
        }
    }

    private func growRows() {
        guard !isStopped, let drawn, drawn.folders == nil else { return }
        let held = heldRow(in: drawn)
        drawRows(drawn)
        if let held { hold(held) }
    }

    private static func key(_ id: MailThreadKey) -> String { "\(id.accountID.uuidString)/\(id.threadID)" }
}
