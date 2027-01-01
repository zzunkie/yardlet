import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class MailNextList: MailListing {
    private struct Drawing: Equatable {
        var search: String
        var title: MailNextTitle.State
        var favorites: [MailNextFavorites.Entry]
        var panel: MailNextFolderPanel.State?
        var rows: MailNextRows.State
        var google: [String]
        var place: String
        var isPicking: Bool
        var picked: Int
    }

    let view = Grid()
    private let center: MailboxCenter
    private let window: MailWindowState
    private let doors: MailListPane.Doors
    private let isInSidebar: Bool
    private let openLink: @MainActor (URL) -> Void
    private let log: QAEventLog
    private let search = DesignEntry(L10n.string("Search mail"), kind: .search)
    private let beside = Border()
    private let covering = Grid()
    private let google = StackPanel()
    private let googleWords = SidebarStyle.label("", size: DesignParts.captionSize)
    private lazy var questions = MailFolderQuestions(center: center, window: window) { [weak self] in self?.view }
    private lazy var title = MailNextTitle(center: center, window: window, doors: .init(
        refresh: { [weak self] in self?.reload() }, newMessage: isInSidebar ? nil : doors.newMessage,
        toRows: { [weak self] in self?.giveRows() }), log: log)
    private lazy var favorites = MailNextFavorites(
        questions: questions, isInSidebar: isInSidebar, drag: { [unowned self] in self.drag },
        takeKeyboard: { [weak self] in self?.title.takeKeyboard() })
    private lazy var rows = MailNextRows(questions: questions, doors: .init(
        openInNewTab: doors.openInNewTab, openLink: openLink, drag: { [unowned self] in self.drag },
        takeKeyboard: { [weak self] in self?.title.takeKeyboard() }), log: log)
    private lazy var panel: MailNextFolderPanel = {
        let panel = MailNextFolderPanel(questions: questions, openLink: openLink, openConnectors: doors.openConnectors)
        panel.view.margin = DesignParts.sides(6, 0, 6, 8)
        covering.children.append(panel.view)
        return panel
    }()
    private lazy var drag = MailNextDrag(questions: questions, doors: .init(
        target: { [weak self] in self?.target(at: $0, in: $1) }, open: { [weak self] in self?.spring($0) },
        scroll: { [weak self] in
            guard let self, self.window.showsFolders else { return false }
            return self.panel.scroll(at: $0, in: $1, seconds: $2)
        }), log: log)
    private var typed = ""
    private var waiting: Task<Void, Never>?
    private var drawn: Drawing?
    private var generation = 0
    private var isStopped = true

    init(center: MailboxCenter, window: MailWindowState, doors: MailListPane.Doors, isInSidebar: Bool,
         openLink: @escaping @MainActor (URL) -> Void, log: QAEventLog) {
        self.center = center
        self.window = window
        self.doors = doors
        self.isInSidebar = isInSidebar
        self.openLink = openLink
        self.log = log
        layOut()
        listen()
    }

    func start() {
        guard isStopped else { return }
        isStopped = false
        drawn = nil
        rows.start()
        follow()
    }

    func stop() {
        isStopped = true
        generation += 1
        rows.stop()
    }

    func writeNew() { doors.newMessage() }

    func focusSearch() {
        try? view.updateLayout()
        WindowKeyboard.give(.programmatic, to: search.input)
        try? (search.input as? TextBox)?.selectAll()
    }

    func focusChosen() {
        guard !WindowKeyboard.waits(for: view, { [weak self] in self?.focusChosen() }) else { return }
        if window.showsFolders { return panel.takeKeyboard() }
        if !rows.hasChosen || !rows.focusChosen() { focusSearch() }
    }

    private func giveRows() {
        if !rows.focusChosen() { title.takeKeyboard() }
    }

    private func layOut() {
        view.background = WindowsTheme.innerRail.brush
        MailParts.rows(view, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        search.view.margin = DesignParts.sides(8, 10, 8, 6)
        view.children.append(search.view)
        try? Grid.setRow(title.view, 1)
        view.children.append(title.view)
        let listed = Grid()
        MailParts.rows(listed, [SidebarStyle.auto, SidebarStyle.star])
        listed.children.append(favorites.view)
        try? Grid.setRow(rows.view, 1)
        listed.children.append(rows.view)
        beside.background = SidebarStyle.clear
        try? AutomationProperties.setAccessibilityView(beside, .raw)
        covering.children.append(beside)
        covering.visibility = .collapsed
        let stage = Grid()
        stage.children.append(listed)
        stage.children.append(covering)
        try? Grid.setRow(stage, 2)
        view.children.append(stage)
        makeGoogleNote()
        try? Grid.setRow(google, 3)
        view.children.append(google)
        listed.gotFocus.addHandler { [weak self] _, args in
            guard let self, self.window.showsFolders, self.covering.visibility == .visible,
                  (args?.originalSource as? WinUI.Control)?.focusState == .keyboard else { return }
            self.window.showsFolders = false
        }
    }

    private func makeGoogleNote() {
        google.spacing = 4
        google.margin = DesignParts.sides(12, 0, 12, 10)
        let line = DesignParts.rule()
        line.margin = DesignParts.sides(-12, 0, -12, 4)
        WholeWords.wrap(googleWords, lines: 2)
        let add = ConnectorSetupParts.link(L10n.string("Add to Mail…")) { [doors] in doors.addGoogleAccounts() }
        add.fontSize = DesignParts.captionSize
        add.fontWeight = UWP.FontWeight(weight: 500)
        for part in [line, googleWords, add] as [UIElement] { google.children.append(part) }
        google.visibility = .collapsed
    }

    private func listen() {
        search.onChange = { [weak self] _ in self?.searched() }
        search.input.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, !TaskKeys.isControlDown, !TaskKeys.isShiftDown, !TaskKeys.isAltDown else { return }
            switch args.key {
            case .enter:
                args.handled = true
                self.searched()
                self.waiting?.cancel()
                self.window.showsFolders = false
                self.window.runSearch(in: self.center)
            case .escape where !self.search.text.isEmpty:
                args.handled = true
                self.search.text = ""
            case .escape where self.window.showsFolders:
                args.handled = true
                self.window.showsFolders = false
            default: break
            }
        }
        beside.pointerPressed.addHandler { [weak self] _, args in
            args?.handled = true
            self?.window.showsFolders = false
        }
    }

    private func searched() {
        let text = search.text
        guard text != typed else { return }
        typed = text
        window.searchText = text
        waiting?.cancel()
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else {
            if window.person == nil { window.clearSearch() }
            return
        }
        window.showsFolders = false
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.window.runSearch(in: self.center)
        }
    }

    private func reload() {
        guard drawn?.title.isBusy != true else { return }
        let center = center
        Task { await center.refresh() }
        window.reload(in: center)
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
        let isBusy = center.isLoading || window.isSearching || center.loadingFolders.contains(window.mailbox)
        let picks = window.picks
        return Drawing(
            search: window.searchText,
            title: .init(title: .shown(in: center, window: window), isOpen: window.showsFolders, isBusy: isBusy,
                         isFiltered: window.filter.isActive, canWrite: !window.isLeaving),
            favorites: MailNextFavorites.entries(in: center, window: window),
            panel: window.showsFolders ? MailNextFolderPanel.read(in: center, window: window) : nil,
            rows: rows.read(isBusy: isBusy), google: doors.googleAccounts(),
            place: WindowsMailList.logWords(for: window, in: center), isPicking: picks.isActive,
            picked: window.picked(in: center).count)
    }

    private func draw(_ next: Drawing) {
        guard next != drawn else { return }
        let last = drawn
        drawn = next
        if next.search != typed {
            typed = next.search
            search.text = next.search
            waiting?.cancel()
        }
        title.show(next.title)
        favorites.show(next.favorites)
        showFolders(next.panel, was: last?.panel != nil)
        rows.draw(next.rows)
        ConnectorSetupParts.show(google, when: !next.google.isEmpty)
        if !next.google.isEmpty, next.google != last?.google {
            WholeWords.show(MailListText.missingGoogleAccounts(next.google), in: googleWords)
            try? ToolTipService.setToolTip(googleWords, next.google.joined(separator: ", "))
        }
        tell(next, after: last)
    }

    private func showFolders(_ state: MailNextFolderPanel.State?, was isOpen: Bool) {
        guard let state else {
            guard isOpen || covering.visibility == .visible else { return }
            if panel.hasKeyboard { title.takeKeyboard() }
            panel.close()
            covering.visibility = .collapsed
            return log.write("mail list: folders closed")
        }
        panel.show(state)
        guard covering.visibility != .visible else { return }
        covering.visibility = .visible
        panel.open()
        log.write("mail list: folders open")
        if TaskDrag.inWindow(of: view)?.isDragging != true { panel.takeKeyboard() }
    }

    private func tell(_ next: Drawing, after last: Drawing?) {
        if last?.place != next.place { log.write("mail list: shows \(next.place)") }
        if (last?.isPicking ?? false) != next.isPicking { log.write("mail list: picking \(next.isPicking ? "on" : "off")") }
        guard (last?.picked ?? 0) != next.picked || (last?.isPicking ?? false) != next.isPicking, next.isPicking else { return }
        log.write("mail list: \(next.picked) picked")
        if last != nil { ScreenReader.say(WindowsMailList.picked(next.picked), from: view) }
    }

    private func target(at point: CGPoint, in root: UIElement) -> MailNextTarget? {
        if window.showsFolders, panel.contains(point, in: root) { return panel.target(at: point, in: root) }
        return title.target(at: point, in: root) ?? (window.showsFolders ? nil : favorites.target(at: point, in: root))
    }

    private func spring(_ opener: WindowsMailOpener) {
        if opener == .folders { window.showsFolders = true } else { panel.spring(opener) }
    }
}
