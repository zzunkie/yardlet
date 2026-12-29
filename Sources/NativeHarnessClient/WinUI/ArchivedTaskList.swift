import Foundation
import UWP
import WinUI

@MainActor
final class ArchivedTaskList {
    struct State: Equatable {
        var records: [ArchivedSessionRecord]?
        var projects: [UUID: String] = [:]
        var problem: String?
        var restoring: Set<UUID> = []
        var canRestore = true
        var isReadingOn = false
        var shown: UUID?
    }

    struct Row: Equatable {
        var title: String
        var harness: HarnessKind
        var project: String
        var folder: String?

        var place: String { "\(project) · \(HarnessCatalog.descriptor(for: harness)?.shortName ?? harness.displayName)" }
    }

    private static let step = 60

    let page: SidebarPage
    var onUnarchive: (ArchivedSessionRecord) -> Void = { _ in }
    private let onOpen: (@MainActor (ArchivedSessionRecord) -> Void)?
    private let search = TextBox()
    private let problem = ConversationStyle.prose("", size: 12, selectable: false)
    private var problemLine = Grid()
    private let loading = ConversationStyle.spinner(size: 14)
    private let status = ConversationStyle.prose("", size: 12, tone: .secondary, selectable: false)
    private var statusLine = Grid()
    private lazy var rows = KeyedRows<Row>(spacing: 1) { [unowned self] in self.make($0) }
    private var lines: [String: ArchivedTaskLine] = [:]
    private var order: [ArchivedSessionRecord] = []
    private var state = State()
    private(set) var query = ""
    var onSearch: () -> Void = {}
    private var limit = ArchivedTaskList.step
    private static let searchPause = Swift.Duration.milliseconds(120)
    private var searching: Task<Void, Never>?

    init(onOpen: (@MainActor (ArchivedSessionRecord) -> Void)? = nil) {
        self.onOpen = onOpen
        let stack = StackPanel()
        stack.margin = Thickness(left: 0, top: 16, right: 0, bottom: 12)
        page = SidebarPage(.archived, title: L10n.string("Archived tasks"), list: stack)
        page.search = search
        page.chosenRow = { [weak self] in
            self?.state.shown.flatMap { self?.lines[$0.uuidString]?.button }
        }
        page.onNearEnd = { [weak self] in self?.showMore() }
        let searchRow = SearchRow.style(search, words: L10n.string("Search archived tasks"),
                                        cornerRadius: SidebarStyle.rowCornerRadius, fill: WindowsTheme.searchFill)
        searchRow.margin = Thickness(left: SidebarStyle.rowInset, top: 8, right: SidebarStyle.rowInset, bottom: 0)
        search.textChanged.addHandler { [weak self] _, _ in self?.typed() }
        page.head.children.append(searchRow)

        problem.foreground = SidebarStyle.red.brush
        let warning = SidebarStyle.glyph(ConversationStyle.Glyph.warning, size: 12, color: SidebarStyle.red)
        problemLine = ConversationStyle.marked(warning, problem, spacing: 6)
        statusLine = ConversationStyle.marked(loading, status, spacing: 8)
        for line in [problemLine, statusLine] {
            line.margin = Thickness(left: SidebarStyle.labelLeading, top: 0, right: SidebarStyle.labelLeading, bottom: 8)
            line.visibility = .collapsed
            stack.children.append(line)
        }
        rows.view.margin = Thickness(left: SidebarStyle.rowInset, top: 0, right: SidebarStyle.rowInset, bottom: 0)
        rows.view.xyFocusKeyboardNavigation = .enabled
        try? AutomationProperties.setName(rows.view, L10n.string("Archived tasks"))
        stack.children.append(rows.view)
    }

    func show(_ next: State) {
        guard next != state || order.isEmpty else { return }
        state = next
        draw()
    }

    func clearSearch() {
        search.text = ""
        searchChanged()
    }

    private var typedWords: String { search.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func typed() {
        searching?.cancel()
        guard !typedWords.isEmpty else { return searchChanged() }
        searching = Task { [weak self] in
            try? await Task.sleep(for: Self.searchPause)
            if !Task.isCancelled { self?.searchChanged() }
        }
    }

    private func searchChanged() {
        searching?.cancel()
        let words = typedWords
        guard words != query else { return }
        query = words
        limit = Self.step
        draw()
        onSearch()
    }

    private func showMore() {
        guard limit < order.count else { return }
        limit += Self.step
        draw()
    }

    static func matches(_ archived: [ArchivedSessionRecord], query: String,
                        projectName: (SessionRecord) -> String) -> [ArchivedSessionRecord] {
        guard !query.isEmpty else { return archived }
        var shared: [String: Bool] = [:]
        func isIn(_ name: String) -> Bool {
            if let known = shared[name] { return known }
            let found = name.localizedCaseInsensitiveContains(query)
            shared[name] = found
            return found
        }
        return archived.filter { record in
            isIn(projectName(record.session)) || isIn(record.session.harness.displayName)
                || record.session.title.localizedCaseInsensitiveContains(query)
                || record.session.previousTitles.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private func draw() {
        let projects = state.projects
        let shown = Self.matches(state.records ?? [], query: query) { projects[$0.id] ?? "" }
        WholeWords.show(state.problem ?? "", in: problem)
        problemLine.visibility = state.problem == nil ? .collapsed : .visible
        let isLoading = state.records == nil ? state.problem == nil : state.isReadingOn && shown.isEmpty
        let words = isLoading ? L10n.string("Loading archived tasks…")
            : state.records == nil || !shown.isEmpty ? ""
            : L10n.string(query.isEmpty ? "No archived tasks." : "No matching archived tasks.")
        WholeWords.show(words, in: status)
        loading.isActive = isLoading
        loading.visibility = isLoading ? .visible : .collapsed
        statusLine.columnSpacing = isLoading ? 8 : 0
        statusLine.visibility = words.isEmpty ? .collapsed : .visible

        let focused = page.hasKeyboard ? order.enumerated().first { lines[$0.element.id.uuidString]?.hasFocus == true } : nil
        let old = focused.flatMap { lines[$0.element.id.uuidString] }
        order = shown
        if let index = shown.firstIndex(where: { $0.id == state.shown }) { limit = max(limit, index + 1) }
        let listed = shown.prefix(limit)
        rows.show(listed.map { KeyedRows<Row>.Entry(id: $0.id.uuidString, row: row($0)) })
        let kept = Set(listed.map(\.id.uuidString))
        lines = lines.filter { kept.contains($0.key) }
        for record in listed {
            lines[record.id.uuidString]?.show(isShown: record.id == state.shown, isRestoring: state.restoring.contains(record.id),
                                              canRestore: state.canRestore)
        }
        guard let focused, lines[focused.element.id.uuidString] !== old else { return }
        let next = lines[focused.element.id.uuidString]
            ?? (listed.isEmpty ? nil : lines[listed[min(focused.offset, listed.count - 1)].id.uuidString])
        try? page.view.updateLayout()
        if next?.focus() != true { page.focus() }
    }

    private func row(_ record: ArchivedSessionRecord) -> Row {
        let session = record.session
        return Row(title: session.title, harness: session.harness, project: state.projects[record.id] ?? "",
                   folder: onOpen == nil ? nil : session.workspaceURL.nativePath)
    }

    private func make(_ entry: KeyedRows<Row>.Entry) -> FrameworkElement {
        let id = entry.id
        var open: (@MainActor () -> Void)?
        if onOpen != nil { open = { [weak self] in self?.open(id) } }
        let line = ArchivedTaskLine(entry.row, open: open) { [weak self] in self?.unarchive(id) }
        SidePanelParts.offerMenu(on: line.view) { [weak self] in self?.menu(for: id) }
        lines[id] = line
        return line.view
    }

    private func record(_ id: String) -> ArchivedSessionRecord? { order.first { $0.id.uuidString == id } }

    private func open(_ id: String) {
        if let record = record(id) { onOpen?(record) }
    }

    private func unarchive(_ id: String) {
        guard let record = record(id), !state.restoring.contains(record.id) else { return }
        if lines[id]?.hasFocus == true, lines[id]?.focus() != true { page.focus() }
        onUnarchive(record)
    }

    private func menu(for id: String) -> MenuFlyout? {
        guard let record = record(id) else { return nil }
        let menu = MenuFlyout()
        if onOpen != nil { menu.items.append(TaskActions.item(L10n.string("Open")) { [weak self] in self?.open(id) }) }
        let restore = TaskActions.item(L10n.string("Unarchive")) { [weak self] in self?.unarchive(id) }
        restore.isEnabled = state.canRestore && !state.restoring.contains(record.id)
        menu.items.append(restore)
        return menu
    }
}

@MainActor
final class ArchivedTaskLine {
    let view = Grid()
    let button: Button?
    private let plate = Border()
    private let content = Grid()
    private var ring: ProgressRing?
    private let unarchive: Button
    private var isOver = false
    private var isFocusInside = false
    private var isShown = false
    private var isRestoring = false

    private static let inset: Double = 5

    init(_ row: ArchivedTaskList.Row, open: (@MainActor () -> Void)?, unarchive perform: @escaping @MainActor () -> Void) {
        content.columnSpacing = 8
        content.margin = Thickness(left: 9, top: 0, right: Self.inset, bottom: 0)
        SidebarStyle.columns(content, [SidebarStyle.pixels(16), SidebarStyle.star, SidebarStyle.auto])
        if let icon = HarnessIcon.element(for: row.harness, size: 16) {
            icon.verticalAlignment = .center
            content.children.append(icon)
        }
        let words = StackPanel()
        words.verticalAlignment = .center
        words.children.append(SidebarStyle.label(row.title, size: SidebarStyle.titleFontSize, color: WindowsTheme.text))
        words.children.append(SidebarStyle.label(row.place, size: 11))
        try? Grid.setColumn(words, 1)
        content.children.append(words)

        let label = SidebarStyle.label(L10n.string("Unarchive"), size: 11, color: WindowsTheme.text)
        label.fontWeight = UWP.FontWeight(weight: 500)
        unarchive = ConversationStyle.plainButton(label, name: L10n.format("Unarchive %@", row.title), action: perform)
        unarchive.background = WindowsTheme.hoverFill.brush
        SidebarStyle.least(22, of: unarchive)
        unarchive.padding = Thickness(left: 7, top: 0, right: 7, bottom: 0)
        unarchive.cornerRadius = ConversationStyle.corners(5)
        unarchive.horizontalAlignment = .right
        unarchive.verticalAlignment = .center
        unarchive.margin = Thickness(left: 0, top: 0, right: Self.inset, bottom: 0)

        plate.cornerRadius = ConversationStyle.corners(6)
        SidebarStyle.least(36, of: view)
        view.background = SidebarStyle.clear
        view.children.append(plate)
        if let open {
            let whole = Self.whole(content, open: open)
            try? AutomationProperties.setName(whole, "\(row.title), \(row.harness.displayName)")
            try? AutomationProperties.setHelpText(whole, row.project)
            view.children.append(whole)
            button = whole
        } else {
            view.children.append(content)
            button = nil
        }
        view.children.append(unarchive)
        try? ToolTipService.setToolTip(view, [row.title, row.harness.displayName, row.folder].compactMap(\.self)
            .joined(separator: "\n"))
        view.pointerEntered.addHandler { [weak self] _, args in
            guard args?.pointer?.pointerDeviceType != .touch else { return }
            self?.isOver = true
            self?.draw()
        }
        view.pointerExited.addHandler { [weak self] _, _ in
            self?.isOver = false
            self?.draw()
        }
        view.gotFocus.addHandler { [weak self] _, args in
            self?.isFocusInside = (args?.originalSource as? Control)?.focusState == .keyboard
            self?.draw()
        }
        view.lostFocus.addHandler { [weak self] _, _ in
            self?.isFocusInside = false
            self?.draw()
        }
        unarchive.sizeChanged.addHandler { [weak self] _, _ in self?.draw() }
        draw()
    }

    private static func whole(_ content: Grid, open: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        for part in ["Background", "BorderBrush"] {
            for state in ["", "PointerOver", "Pressed", "Disabled"] {
                _ = button.resources?.insert("Button\(part)\(state)", SidebarStyle.clear)
            }
        }
        button.background = SidebarStyle.clear
        button.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        SidebarStyle.least(36, of: button)
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.cornerRadius = ConversationStyle.corners(6)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.content = content
        button.click.addHandler { _, _ in open() }
        return button
    }

    var hasFocus: Bool { button?.focusState ?? .unfocused != .unfocused || unarchive.focusState != .unfocused }

    func focus() -> Bool { (try? button?.focus(.programmatic)) == true }

    func show(isShown: Bool, isRestoring: Bool, canRestore: Bool) {
        unarchive.isEnabled = canRestore
        guard isShown != self.isShown || isRestoring != self.isRestoring else { return }
        self.isShown = isShown
        self.isRestoring = isRestoring
        if let button { try? AutomationProperties.setItemStatus(button, isShown ? L10n.string("Selected") : "") }
        draw()
    }

    private func draw() {
        let isRevealed = (isOver || isFocusInside) && !isRestoring
        plate.background = isShown ? WindowsTheme.selectedFill.brush : isOver ? WindowsTheme.hoverFill.brush : SidebarStyle.clear
        if isRestoring, ring == nil {
            let ring = ConversationStyle.spinner(size: 14)
            try? Grid.setColumn(ring, 2)
            content.children.append(ring)
            self.ring = ring
        }
        ring?.isActive = isRestoring
        ring?.visibility = isRestoring ? .visible : .collapsed
        unarchive.visibility = isRestoring ? .collapsed : .visible
        unarchive.opacity = isRevealed ? 1 : 0
        unarchive.isHitTestVisible = isRevealed
        content.margin = Thickness(left: 9, top: 0, right: Self.inset + (isRevealed ? unarchive.actualWidth + 8 : 0), bottom: 0)
    }
}
