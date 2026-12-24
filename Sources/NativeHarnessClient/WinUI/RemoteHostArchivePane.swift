import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class RemoteHostArchivePane {
    let view = ScrollViewer()
    private let model: RemoteHostModel
    private let log: QAEventLog
    private let search = TextBox()
    private let problem = ConversationStyle.text("", size: 12)
    private let status = ConversationStyle.text("", size: 12, tone: .secondary)
    private let list = StackPanel()
    private var more = Button()
    private var query = ""
    private var lines: [UUID: Line] = [:]
    private var order: [UUID] = []
    private var listedTasks: Set<String>?
    private var wasConnected = false
    private var needsReading = false
    private var isShown = false
    private var generation = 0

    private struct Row: Equatable {
        var title: String
        var project: String
        var harness: HarnessKind
    }

    private struct Line {
        let row: Row
        let view: FrameworkElement
        let unarchive: Button
    }

    init(model: RemoteHostModel, log: QAEventLog) {
        self.model = model
        self.log = log
        let column = StackPanel()
        column.maxWidth = 760
        column.padding = Thickness(left: 24, top: 20, right: 24, bottom: 24)
        let title = SidebarStyle.label(L10n.string("Archived tasks"), size: 20, color: WindowsTheme.text, semibold: true)
        title.margin = Thickness(left: 0, top: 0, right: 0, bottom: 12)
        try? AutomationProperties.setHeadingLevel(title, .level1)
        column.children.append(title)
        search.placeholderText = L10n.string("Search archived tasks")
        try? AutomationProperties.setName(search, L10n.string("Search archived tasks"))
        search.margin = Thickness(left: 0, top: 0, right: 0, bottom: 12)
        search.textChanged.addHandler { [weak self] _, _ in self?.searchChanged() }
        column.children.append(search)
        problem.foreground = ComposerParts.orange.brush
        for words in [problem, status] {
            words.margin = Thickness(left: 0, top: 0, right: 0, bottom: 8)
            words.visibility = .collapsed
            column.children.append(words)
        }
        try? AutomationProperties.setName(list, L10n.string("Archived tasks"))
        list.spacing = 2
        column.children.append(list)
        more = ConversationStyle.grayButton(L10n.string("Load more")) { [weak self] in self?.readMore() }
        more.horizontalAlignment = .center
        more.margin = Thickness(left: 0, top: 12, right: 0, bottom: 0)
        more.visibility = .collapsed
        column.children.append(more)
        view.content = column
        view.verticalScrollBarVisibility = .auto
        view.horizontalScrollBarVisibility = .disabled
    }

    func show() {
        guard !isShown else { return }
        isShown = true
        model.commandError = nil
        listedTasks = nil
        wasConnected = false
        needsReading = false
        follow()
    }

    func hide() {
        isShown = false
        generation += 1
    }

    func focusSearch() { _ = try? search.focus(.programmatic) }

    private func searchChanged() {
        let words = search.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words != query else { return }
        query = words
        if isShown { follow() }
    }

    private func follow() {
        generation += 1
        let current = generation
        let (archived, projects, restoring, refusal, isReading, hasMore, isConnected, tasks) = withObservationTracking {
            (model.archivedTasks, model.archiveProjectNames, model.restoringArchived, model.commandError,
             model.readingArchive, model.archiveCursor != nil, model.isConnected, Set(model.tasks.map(\.id)))
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.isShown, self.generation == current else { return }
                self.follow()
            }
        }
        let projectName: (SessionRecord) -> String = { projects[$0.id] ?? L10n.string("Chats") }
        let shown = ArchivedTasksPane.matches(archived ?? [], query: query, projectName: projectName)
        write(refusal ?? "", to: problem)
        write(archived == nil ? (refusal == nil ? L10n.string("Loading archived tasks…") : "")
            : shown.isEmpty ? L10n.string(query.isEmpty ? "No archived tasks." : "No matching archived tasks.") : "", to: status)
        draw(shown, projectName: projectName)
        for (id, line) in lines { line.unarchive.isEnabled = isConnected && !restoring.contains(id) }
        more.visibility = hasMore ? .visible : .collapsed
        more.isEnabled = isConnected && !isReading

        if isConnected, !wasConnected || listedTasks != tasks { needsReading = true }
        wasConnected = isConnected
        listedTasks = tasks
        if needsReading, isConnected, !isReading {
            needsReading = false
            read()
        }
    }

    private func write(_ words: String, to block: TextBlock) {
        block.text = words
        block.visibility = words.isEmpty ? .collapsed : .visible
    }

    private func read() {
        Task { [weak self, model, log] in
            await model.loadArchivedTasks()
            guard self?.isShown == true else { return }
            log.write("host archived tasks: \(model.archivedTasks?.count ?? 0)\(model.archiveCursor == nil ? "" : ", more")")
        }
    }

    private func readMore() {
        Task { [model, log] in
            await model.loadArchivedTasks(reset: false)
            log.write("host archived tasks: \(model.archivedTasks?.count ?? 0)\(model.archiveCursor == nil ? "" : ", more")")
        }
    }

    private func draw(_ records: [ArchivedSessionRecord], projectName: (SessionRecord) -> String) {
        let rows = records.map { record in
            (record, Row(title: record.session.title, project: projectName(record.session), harness: record.session.harness))
        }
        let ids = rows.map(\.0.id)
        guard ids != order || rows.contains(where: { lines[$0.0.id]?.row != $0.1 }) else { return }
        let wanted = Dictionary(rows.map { ($0.0.id, $0.1) }, uniquingKeysWith: { first, _ in first })
        for (id, line) in lines where wanted[id] != line.row {
            remove(line.view)
            lines[id] = nil
        }
        for (index, (record, row)) in rows.enumerated() {
            let line = lines[record.id] ?? make(record, row)
            lines[record.id] = line
            var place: UInt32 = 0
            if list.children.indexOf(line.view, &place) {
                if place == UInt32(index) { continue }
                list.children.removeAt(place)
            }
            list.children.insertAt(UInt32(index), line.view)
        }
        order = ids
    }

    private func remove(_ line: FrameworkElement) {
        var place: UInt32 = 0
        if list.children.indexOf(line, &place) { list.children.removeAt(place) }
    }

    private func make(_ record: ArchivedSessionRecord, _ row: Row) -> Line {
        let grid = Grid()
        grid.minHeight = 48
        grid.columnSpacing = 10
        SidebarStyle.columns(grid, [SidebarStyle.pixels(20), SidebarStyle.star, SidebarStyle.auto])
        if let icon = HarnessIcon.element(for: row.harness, size: 16) {
            icon.horizontalAlignment = .center
            icon.verticalAlignment = .center
            grid.children.append(icon)
        }
        let words = StackPanel()
        words.verticalAlignment = .center
        words.spacing = 1
        words.children.append(SidebarStyle.label(row.title, size: SidebarStyle.titleFontSize, color: WindowsTheme.text))
        words.children.append(SidebarStyle.label("\(row.project) · \(row.harness.displayName)", size: 11))
        try? Grid.setColumn(words, 1)
        grid.children.append(words)
        let unarchive = ConversationStyle.grayButton(L10n.string("Unarchive")) { [weak self] in self?.restore(record) }
        unarchive.fontSize = 12
        unarchive.padding = Thickness(left: 10, top: 3, right: 10, bottom: 4)
        unarchive.verticalAlignment = .center
        try? AutomationProperties.setName(unarchive, L10n.format("Unarchive %@", row.title))
        try? Grid.setColumn(unarchive, 2)
        grid.children.append(unarchive)
        grid.background = SidebarStyle.clear
        SidePanelParts.offerMenu(on: grid) { [weak self] in self?.menu(for: record) }
        return Line(row: row, view: grid, unarchive: unarchive)
    }

    private func menu(for record: ArchivedSessionRecord) -> MenuFlyout {
        let menu = MenuFlyout()
        let restore = TaskActions.item(L10n.string("Unarchive")) { [weak self] in self?.restore(record) }
        restore.isEnabled = lines[record.id]?.unarchive.isEnabled == true
        menu.items.append(restore)
        return menu
    }

    private func restore(_ record: ArchivedSessionRecord) {
        log.write("host unarchive: \(record.session.title)")
        model.commandError = nil
        Task { [model] in await model.restoreTask(record) }
    }
}
