import Foundation
import UWP
import WinUI

@MainActor
final class MailNextFolderPanel {
    struct State: Equatable {
        var lines: [MailFolderPanelLine]
        var chosen: MailboxSelection?
        var offersSearch: Bool
        var query: String
        var stars: Set<MailFavorite.ID>?
        var order: [UUID]
        var unable: Set<UUID>
    }

    private enum Element {
        case row(MailNextFolderRow)
        case plain(FrameworkElement)

        @MainActor var view: FrameworkElement {
            switch self {
            case let .row(row): row.view
            case let .plain(view): view
            }
        }
    }

    let view: Grid
    private let panel: DesignPanel
    private let questions: MailFolderQuestions
    private let openLink: @MainActor (URL) -> Void
    private let openConnectors: (@MainActor () -> Void)?
    private let search = DesignEntry(L10n.string("Find a mailbox"), kind: .search)
    private let scroller = ScrollViewer()
    private let list = StackPanel()
    private let menu = MenuFlyout()
    private let dragScroll: SidebarDragScroll
    private var drawn: State?
    private var shown: [(line: MailFolderPanelLine, element: Element)] = []
    private var limit = WindowsMailList.rowsAtOnce
    private var growing: Task<Void, Never>?
    private var isComposing = false

    private var center: MailboxCenter { questions.center }
    private var window: MailWindowState { questions.window }

    init(questions: MailFolderQuestions, openLink: @escaping @MainActor (URL) -> Void, openConnectors: (@MainActor () -> Void)?) {
        self.questions = questions
        self.openLink = openLink
        self.openConnectors = openConnectors
        dragScroll = SidebarDragScroll(in: scroller)
        let content = Grid()
        content.rowSpacing = 4
        MailParts.rows(content, [SidebarStyle.auto, SidebarStyle.star])
        content.children.append(search.view)
        scroller.content = list
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        try? Grid.setRow(scroller, 1)
        content.children.append(scroller)
        panel = DesignPanel(.floatingPlate, content, radius: Double(DesignMailMetrics.panelRadius))
        panel.padding = DesignParts.even(Double(DesignMenuPanelMetrics.padding))
        view = panel.view
        view.verticalAlignment = .top
        view.visibility = .collapsed
        try? AutomationProperties.setName(view, L10n.string("Mailboxes"))
        listen()
    }

    private func listen() {
        search.onChange = { [weak self] text in
            guard let self, self.window.showsFolders, self.window.folds.query != text else { return }
            self.window.folds.query = text
        }
        if let box = search.input as? TextBox {
            box.textCompositionStarted.addHandler { [weak self] _, _ in self?.isComposing = true }
            box.textCompositionEnded.addHandler { [weak self] _, _ in self?.isComposing = false }
        }
        search.input.previewKeyDown.addHandler { [weak self] _, args in
            if let args { self?.takeInSearch(args) }
        }
        list.previewKeyDown.addHandler { [weak self] _, args in
            if let args { self?.take(args) }
        }
    }

    static func read(in center: MailboxCenter, window: MailWindowState) -> State {
        State(lines: MailFolderPanelLine.lines(in: center, window: window),
              chosen: window.searchResults == nil && window.person == nil ? window.mailbox : nil,
              offersSearch: MailFolderPanelLine.offersSearch(in: center), query: window.folds.query,
              stars: center.keepsFavoritesHere ? Set(center.favorites.map(\.id)) : nil, order: center.accounts.map(\.id),
              unable: Set(center.accounts.filter { $0.needsSignIn == true }.map(\.id)))
    }

    var hasKeyboard: Bool { KeptKeyboard(in: view) != nil }

    func show(_ next: State) {
        guard next != drawn else { return }
        let last = drawn
        drawn = next
        if last == nil || last?.query != next.query {
            limit = WindowsMailList.rowsAtOnce
            _ = try? scroller.changeView(nil, 0, nil, true)
        }
        ConnectorSetupParts.show(search.view, when: next.offersSearch)
        if search.text != next.query { search.text = next.query }
        draw()
        if next.lines == [.nothingFound], last?.lines != next.lines {
            ScreenReader.say(L10n.string("No mailboxes found"), from: search.input)
        }
    }

    func open() {
        view.visibility = .visible
        _ = try? scroller.changeView(nil, 0, nil, true)
        growSoon()
    }

    func takeKeyboard() {
        try? view.updateLayout()
        if drawn?.offersSearch == true { return _ = WindowKeyboard.give(.programmatic, to: search.input) }
        let chosen = rows.first { $0.row.isChosen } ?? rows.first
        if let chosen { WindowKeyboard.give(.programmatic, to: chosen.row.button) }
    }

    func close() {
        view.visibility = .collapsed
        growing?.cancel()
        growing = nil
        limit = WindowsMailList.rowsAtOnce
        isComposing = false
        if !window.folds.query.isEmpty { window.folds.query = "" }
        search.text = ""
    }

    private var rows: [(line: MailFolderPanelLine, row: MailNextFolderRow)] {
        shown.compactMap { line, element in
            if case let .row(row) = element { (line, row) } else { nil }
        }
    }

    private func draw() {
        guard let drawn else { return }
        let old = shown, kept = Dictionary(old.map { ($0.line.id, $0) }, uniquingKeysWith: { first, _ in first })
        let held = rows.firstIndex { $0.row.hasKeyboard }.map { ($0, rows[$0].line.id) }
        var seen: Set<String> = []
        let next = drawn.lines.prefix(limit).filter { seen.insert($0.id).inserted }.map { line in
            guard let before = kept[line.id] else { return (line: line, element: make(line, in: drawn)) }
            if case let .row(row) = before.element, let state = state(of: line, in: drawn) {
                row.show(state)
                return (line: line, element: before.element)
            }
            return before.line == line ? before : (line: line, element: make(line, in: drawn))
        }
        list.keepChildren(next.map(\.element.view), shown: old.map(\.element.view))
        shown = next
        growSoon()
        guard let held, !rows.contains(where: { $0.row.hasKeyboard }) else { return }
        guard !rows.isEmpty else {
            if drawn.offersSearch { WindowKeyboard.give(.keyboard, to: search.input) }
            return
        }
        let row = rows.first { $0.line.id == held.1 } ?? rows[min(held.0, rows.count - 1)]
        try? list.updateLayout()
        WindowKeyboard.give(.keyboard, to: row.row.button)
    }

    private func growSoon() {
        guard growing == nil, view.visibility == .visible, let drawn, drawn.lines.count > limit else { return }
        growing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled, let self else { return }
            self.growing = nil
            self.limit += WindowsMailList.rowsAtOnce
            self.draw()
        }
    }

    private func make(_ line: MailFolderPanelLine, in drawn: State) -> Element {
        guard let state = state(of: line, in: drawn) else { return .plain(plain(line, in: drawn)) }
        let id = line.id
        let row = MailNextFolderRow(state, doors: .init(
            press: { [weak self] in self?.act(id) { $0.press($1) } },
            fold: { [weak self] in self?.act(id) { $1.toggle(&$0.window.folds) } },
            star: { [weak self] in self?.act(id) { $0.star($1) } }))
        KeptKeyboard.name(row.button, "mailbox/\(id)")
        SidePanelParts.offerMenu(on: row.view) { [weak self] in self?.fillMenu(of: id) }
        return .row(row)
    }

    private func act(_ id: String, _ action: (MailNextFolderPanel, MailFolderPanelLine) -> Void) {
        if let line = line(id) { action(self, line) }
    }

    private func line(_ id: String) -> MailFolderPanelLine? { drawn?.lines.first { $0.id == id } }

    private func state(of line: MailFolderPanelLine, in drawn: State) -> MailNextFolderRow.State? {
        let isChosen = line.place != nil && line.place == drawn.chosen
        switch line {
        case let .all(unread):
            return .init(glyph: MailParts.Glyph.allInboxes, title: L10n.string("All inboxes"), count: unread, isTall: true,
                         isChosen: isChosen)
        case let .promotions(unread):
            return .init(glyph: "\u{E789}", title: L10n.string("Promotions & news"), count: unread, isChosen: isChosen)
        case let .favorite(favorite, parent, unread):
            return .init(glyph: glyph(of: favorite), title: MailFavoriteStrip.name(of: favorite, in: center), detail: parent,
                         count: unread ?? 0)
        case let .account(account, unread, isOpen):
            return .init(tint: drawn.order.firstIndex(of: account.id) ?? 0, title: account.address, count: unread ?? 0,
                         isTall: true, isOpen: isOpen)
        case let .folder(folder, account, level, parent, isOpen):
            return .init(glyph: MailParts.glyph(of: folder.role, all: false, provider: account.provider), title: folder.name,
                         detail: parent, count: folder.unreadCount ?? 0, level: level, isOpen: isOpen, foldsApart: true,
                         isChosen: isChosen,
                         star: drawn.stars.map { $0.contains(MailFavorite.folder(folder.id, of: account.id, named: folder.name).id) })
        case let .strip(_, title, isOpen):
            return .init(glyph: "\u{E712}", title: title, level: 1, isOpen: isOpen)
        case .favoritesHeading, .rule, .failure, .nothingFound: return nil
        }
    }

    private func glyph(of favorite: MailFavorite) -> String {
        guard favorite.kind == .folder else { return "\u{E77B}" }
        let provider = favorite.accountID.flatMap(center.account)?.provider
        return MailParts.glyph(of: favorite.selection.flatMap(center.folder)?.role ?? .label, all: false, provider: provider)
    }

    private func plain(_ line: MailFolderPanelLine, in drawn: State) -> FrameworkElement {
        switch line {
        case .rule:
            let rule = DesignParts.rule()
            rule.margin = DesignParts.sides(10, 5)
            return rule
        case .favoritesHeading:
            let words = ComposerParts.label(L10n.string("Favorites"), size: DesignParts.captionSize)
            words.margin = DesignParts.sides(11, 9, 11, 3)
            try? AutomationProperties.setHeadingLevel(words, .level3)
            return words
        case let .failure(account, message):
            let words = note(message)
            guard drawn.unable.contains(account.id), let openConnectors else { return words }
            let button = Button()
            ComposerParts.styleFlat(button, radius: MailNextFolderRow.radius)
            button.horizontalAlignment = .stretch
            button.horizontalContentAlignment = .left
            button.padding = DesignParts.even(0)
            button.content = words
            try? AutomationProperties.setName(button, message)
            try? AutomationProperties.setHelpText(button, L10n.string("Opens Settings › Connectors"))
            button.click.addHandler { _, _ in openConnectors() }
            return button
        default: return note(L10n.string("No mailboxes found"))
        }
    }

    private func note(_ text: String) -> TextBlock {
        let words = SidebarStyle.label("", size: DesignParts.captionSize)
        WholeWords.wrap(words)
        WholeWords.show(text, in: words)
        words.margin = DesignParts.sides(11, 6)
        return words
    }

    private func press(_ line: MailFolderPanelLine) {
        switch line {
        case .account, .strip: line.toggle(&window.folds)
        case let .favorite(favorite, _, _): MailFavoriteStrip.open(favorite, in: window, center: center)
        default: if let place = line.place { window.show(place, in: center) }
        }
    }

    private func star(_ line: MailFolderPanelLine) {
        if case let .folder(folder, account, _, _, _) = line {
            questions.toggleFavorite(.folder(folder.id, of: account.id, named: folder.name))
        }
    }

    private func fillMenu(of id: String) -> MenuFlyout? {
        guard let line = line(id) else { return nil }
        menu.items.clear()
        switch line {
        case let .account(account, _, _):
            guard center.abilities(of: account.id).managesFolders else { return nil }
            menu.items.append(TaskActions.item(L10n.string("New mailbox…")) { [questions] in questions.create(in: account.id) })
            DesignMenus.dress(menu, of: .mail)
        case let .favorite(favorite, _, _) where favorite.selection == nil:
            menu.items.append(TaskActions.item(L10n.string("Remove from favorites")) { [questions] in
                questions.attempt { [center = questions.center] in try await center.removeFavorite(favorite) }
            })
            DesignMenus.dress(menu, of: .mail)
        case .folder, .favorite:
            if let place = line.place { questions.fill(menu, for: place, openLink: openLink) }
        default: return nil
        }
        return menu.items.size > 0 ? menu : nil
    }

    private func takeInSearch(_ args: KeyRoutedEventArgs) {
        guard !isComposing, !TaskKeys.isControlDown, !TaskKeys.isShiftDown, !TaskKeys.isAltDown else { return }
        switch args.key {
        case .escape:
            args.handled = true
            if search.text.isEmpty { window.showsFolders = false } else { search.text = "" }
        case .down:
            guard let first = rows.first else { return }
            args.handled = true
            WindowKeyboard.give(.keyboard, to: first.row.button)
        case .enter:
            args.handled = true
            guard !args.keyStatus.wasKeyDown, !search.text.isEmpty else { return }
            if window.folds.query != search.text {
                window.folds.query = search.text
                show(Self.read(in: center, window: window))
            }
            if let first = rows.first { press(first.line) }
        default: break
        }
    }

    private func take(_ args: KeyRoutedEventArgs) {
        guard !TaskKeys.isControlDown, !TaskKeys.isShiftDown, !TaskKeys.isAltDown else { return }
        if args.key == .end, let drawn, limit < drawn.lines.count {
            limit = drawn.lines.count
            draw()
        }
        let rows = rows
        guard let index = rows.firstIndex(where: { $0.row.hasKeyboard }) else { return }
        switch args.key {
        case .up where index == 0 && drawn?.offersSearch == true: WindowKeyboard.give(.keyboard, to: search.input)
        case .up: step(to: index - 1, in: rows)
        case .down: step(to: index + 1, in: rows)
        case .home: step(to: 0, in: rows)
        case .end: step(to: rows.count - 1, in: rows)
        case .left where rows[index].line.isOpen == true, .right where rows[index].line.isOpen == false:
            rows[index].line.toggle(&window.folds)
        default: return
        }
        args.handled = true
    }

    private func step(to index: Int, in rows: [(line: MailFolderPanelLine, row: MailNextFolderRow)]) {
        if rows.indices.contains(index) { WindowKeyboard.give(.keyboard, to: rows[index].row.button) }
    }

    func scroll(at point: CGPoint, in root: UIElement, seconds: Double) -> Bool {
        dragScroll.move(at: point, in: root, seconds: seconds)
    }

    func spring(_ opener: WindowsMailOpener) {
        if let line = drawn?.lines.first(where: { $0.opener == opener }) { line.toggle(&window.folds) }
    }

    func contains(_ point: CGPoint, in root: UIElement) -> Bool {
        TaskDrag.frame(of: view, in: root)?.contains(point) == true
    }

    func target(at point: CGPoint, in root: UIElement) -> MailNextTarget? {
        guard let area = TaskDrag.frame(of: scroller, in: root), area.contains(point) else { return nil }
        for (line, row) in rows {
            guard let frame = TaskDrag.frame(of: row.view, in: root), frame.contains(point) else { continue }
            return MailNextTarget(frame: frame.intersection(area), radius: MailNextFolderRow.radius, place: line.place,
                                  opener: line.opener)
        }
        return nil
    }
}
