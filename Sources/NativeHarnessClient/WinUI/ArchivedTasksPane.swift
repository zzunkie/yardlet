import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ArchivedTasksPane {
    let view = Grid()
    var onUnarchived: (SessionRecord.ID) -> Void = { _ in }
    private let model: AppModel
    private let log: QAEventLog
    private let search = TextBox()
    private let list = SidebarList()
    private let status = TextBlock()
    private let timeline = ConversationTimeline()
    private let note = Border()
    private let noteWords = TextBlock()
    private let unarchive = Button()
    private var query = ""
    private var shownRows: [Row]?
    private var reading: ArchivedTaskReading?
    private var cache = ConversationProjectionCache()
    private var listGeneration = 0
    private var readingGeneration = 0

    private struct Row: Equatable {
        var record: ArchivedSessionRecord
        var project: String
        var isRestoring: Bool
    }

    init(model: AppModel, log: QAEventLog) {
        self.model = model
        self.log = log
        SidebarStyle.columns(view, [SidebarStyle.pixels(320), SidebarStyle.star])
        view.children.append(makeList())
        let preview = makePreview()
        try? Grid.setColumn(preview, 1)
        view.children.append(preview)
    }

    func show() {
        follow()
        Task {
            await model.loadArchivedTasks()
            log.write("archived tasks: \(model.store.archivedSessions?.count ?? 0)")
        }
    }

    private func makeList() -> FrameworkElement {
        let frame = Border()
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 0, top: 0, right: 1, bottom: 0)
        let column = Grid()
        for height in [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            column.rowDefinitions.append(row)
        }
        let title = TextBlock()
        title.text = L10n.string("Archived tasks")
        title.fontSize = 20
        title.fontWeight = UWP.FontWeight(weight: 600)
        title.foreground = WindowsTheme.text.brush
        title.margin = Thickness(left: 16, top: 20, right: 16, bottom: 10)
        column.children.append(title)
        search.placeholderText = L10n.string("Search archived tasks")
        try? AutomationProperties.setName(search, L10n.string("Search archived tasks"))
        search.margin = Thickness(left: 12, top: 0, right: 12, bottom: 8)
        search.textChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            let words = self.search.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard words != self.query else { return }
            self.query = words
            self.follow()
        }
        try? Grid.setRow(search, 1)
        column.children.append(search)
        let scroller = ScrollViewer()
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        let stack = StackPanel()
        stack.padding = Thickness(left: 4, top: 0, right: 4, bottom: 12)
        status.fontSize = 12
        status.foreground = WindowsTheme.secondaryText.brush
        status.textWrapping = .wrap
        status.margin = Thickness(left: 12, top: 4, right: 12, bottom: 8)
        stack.children.append(status)
        try? AutomationProperties.setName(list.view, L10n.string("Archived tasks"))
        list.onPick = { [weak self] key in self?.open(key) }
        stack.children.append(list.view)
        scroller.content = stack
        try? Grid.setRow(scroller, 2)
        column.children.append(scroller)
        frame.child = column
        return frame
    }

    private func makePreview() -> FrameworkElement {
        let column = Grid()
        for height in [SidebarStyle.star, SidebarStyle.auto] {
            let row = RowDefinition()
            row.height = height
            column.rowDefinitions.append(row)
        }
        column.children.append(timeline.view)
        note.borderBrush = WindowsTheme.separator.brush
        note.borderThickness = Thickness(left: 0, top: 1, right: 0, bottom: 0)
        note.padding = Thickness(left: 20, top: 12, right: 16, bottom: 12)
        let bar = Grid()
        bar.columnSpacing = 12
        SidebarStyle.columns(bar, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let mark = SidebarStyle.glyph("\u{E7B8}", size: 14, color: WindowsTheme.secondaryText)
        mark.verticalAlignment = .center
        bar.children.append(mark)
        noteWords.text = L10n.string("This task is archived. Unarchive it to keep working in it.")
        noteWords.fontSize = 13
        noteWords.foreground = WindowsTheme.text.brush
        noteWords.textWrapping = .wrap
        noteWords.verticalAlignment = .center
        try? Grid.setColumn(noteWords, 1)
        bar.children.append(noteWords)
        unarchive.content = L10n.string("Unarchive")
        unarchive.verticalAlignment = .center
        unarchive.click.addHandler { [weak self] _, _ in
            guard let record = self?.reading?.record else { return }
            self?.restore(record)
        }
        try? Grid.setColumn(unarchive, 2)
        bar.children.append(unarchive)
        note.child = bar
        note.visibility = .collapsed
        try? Grid.setRow(note, 1)
        column.children.append(note)
        timeline.show(nil, conversationID: nil, placeholder: L10n.string("Choose a task"))
        return column
    }

    private func follow() {
        listGeneration += 1
        let current = listGeneration
        let (archived, error, restoring) = withObservationTracking {
            (model.store.archivedSessions, model.archivedTaskError, model.unarchivingSessionIDs)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.listGeneration == current else { return }
                self.follow()
            }
        }
        let rows = Self.matches(archived ?? [], query: query, projectName: { model.projects.displayName(for: $0) })
            .map { Row(record: $0, project: model.projects.displayName(for: $0.session), isRestoring: restoring.contains($0.id)) }
        if let error {
            status.text = error
        } else if archived == nil {
            status.text = L10n.string("Loading archived tasks…")
        } else if rows.isEmpty {
            status.text = L10n.string(query.isEmpty ? "No archived tasks." : "No matching archived tasks.")
        } else {
            status.text = ""
        }
        status.visibility = status.text.isEmpty ? .collapsed : .visible
        if let reading {
            let isRestoring = restoring.contains(reading.record.id)
            unarchive.isEnabled = !isRestoring
            if archived?.contains(where: { $0.id == reading.record.id }) == false, !isRestoring { close() }
        }
        guard rows != shownRows else { return }
        shownRows = rows
        list.empty()
        list.fill(rows.map { (key: $0.record.id.uuidString, item: item($0)) })
        list.choose(reading?.record.id.uuidString)
    }

    static func matches(_ archived: [ArchivedSessionRecord], query: String,
                        projectName: (SessionRecord) -> String) -> [ArchivedSessionRecord] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return archived }
        return archived.filter { record in
            ([record.session.title, projectName(record.session), record.session.harness.displayName]
                + record.session.previousTitles)
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private func item(_ row: Row) -> SidebarItem {
        let session = row.record.session
        let grid = Grid()
        grid.height = 44
        grid.columnSpacing = 8
        SidebarStyle.columns(grid, [SidebarStyle.pixels(SidebarStyle.gutterWidth - 8), SidebarStyle.star, SidebarStyle.auto])
        let item = ListViewItem()
        let plate = SidebarList.shape(item, around: grid)
        if let icon = HarnessIcon.element(for: session.harness, size: 14) {
            icon.horizontalAlignment = .center
            icon.verticalAlignment = .center
            grid.children.append(icon)
        }
        let words = StackPanel()
        words.verticalAlignment = .center
        words.spacing = 1
        words.children.append(SidebarStyle.label(session.title, size: SidebarStyle.titleFontSize, color: WindowsTheme.text))
        words.children.append(SidebarStyle.label("\(row.project) · \(session.harness.displayName)", size: 11))
        try? Grid.setColumn(words, 1)
        grid.children.append(words)
        let end = row.isRestoring ? Self.ring() : unarchiveButton(for: row.record, on: item)
        end.verticalAlignment = .center
        try? Grid.setColumn(end, 2)
        grid.children.append(end)
        item.content = grid
        try? AutomationProperties.setName(item, "\(session.title), \(session.harness.displayName)")
        let help = [session.title, session.harness.displayName, session.workspaceURL.nativePath]
        try? ToolTipService.setToolTip(item, help.joined(separator: "\n"))
        SidePanelParts.offerMenu(on: item) { [weak self] in self?.menu(for: row.record) }
        return SidebarItem(view: item, plate: plate)
    }

    private static func ring() -> FrameworkElement {
        let ring = ProgressRing()
        ring.isActive = true
        ring.minWidth = 0
        ring.minHeight = 0
        ring.width = 14
        ring.height = 14
        return ring
    }

    private func unarchiveButton(for record: ArchivedSessionRecord, on item: ListViewItem) -> FrameworkElement {
        let button = ConversationStyle.grayButton(L10n.string("Unarchive")) { [weak self] in self?.restore(record) }
        button.fontSize = 11
        button.padding = Thickness(left: 7, top: 2, right: 7, bottom: 3)
        button.minHeight = 0
        button.visibility = .collapsed
        try? AutomationProperties.setName(button, L10n.format("Unarchive %@", record.session.title))
        item.pointerEntered.addHandler { _, _ in button.visibility = .visible }
        item.pointerExited.addHandler { _, _ in button.visibility = .collapsed }
        return button
    }

    private func menu(for record: ArchivedSessionRecord) -> MenuFlyout {
        let menu = MenuFlyout()
        menu.items.append(TaskActions.item(L10n.string("Open")) { [weak self] in
            let key = record.id.uuidString
            self?.open(key)
            self?.list.choose(key)
        })
        let restore = TaskActions.item(L10n.string("Unarchive")) { [weak self] in self?.restore(record) }
        restore.isEnabled = !model.unarchivingSessionIDs.contains(record.id)
        menu.items.append(restore)
        return menu
    }

    private func open(_ key: String) {
        guard let record = shownRows?.first(where: { $0.record.id.uuidString == key })?.record,
              reading?.record.id != record.id else { return }
        let reading = ArchivedTaskReading(record: record)
        self.reading = reading
        cache = ConversationProjectionCache()
        note.visibility = .visible
        unarchive.isEnabled = !model.unarchivingSessionIDs.contains(record.id)
        try? AutomationProperties.setName(unarchive, L10n.format("Unarchive %@", record.session.title))
        timeline.workspaceURL = record.session.workspaceURL
        log.write("archived task shown: \(record.session.title)")
        Task { await model.readArchivedConversation(reading) }
        followReading()
    }

    private func close() {
        reading = nil
        readingGeneration += 1
        note.visibility = .collapsed
        list.choose(nil)
        timeline.loadEarlier = nil
        timeline.show(nil, conversationID: nil, placeholder: L10n.string("Choose a task"))
    }

    private func followReading() {
        readingGeneration += 1
        let current = readingGeneration
        guard let reading else { return }
        let (outcome, transcript, codex, hasEarlier) = withObservationTracking {
            (reading.outcome, reading.transcript, reading.codexState, reading.hasEarlierHistory)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.readingGeneration == current else { return }
                self.followReading()
            }
        }
        let session = reading.session
        if hasEarlier {
            timeline.loadEarlier = { [weak self, weak reading] in
                guard let self, let reading else { return }
                Task { await self.model.readEarlierArchivedHistory(reading) }
            }
        } else {
            timeline.loadEarlier = nil
        }
        let id = "archived:" + session.id.uuidString
        switch outcome {
        case .unsupported:
            timeline.show(nil, conversationID: id, placeholder: L10n.format(
                "Yardlet can't show archived %@ conversations. Unarchive the task to open it.", session.harness.displayName))
        case .unavailable:
            timeline.show(nil, conversationID: id, placeholder: L10n.format(
                "This conversation could not be read from %@'s history.", session.harness.displayName))
        case .reading, .shown:
            let presentation = codex.map { cache.codex($0, workspaceURL: session.workspaceURL, historySelection: nil) }
                ?? cache.transcript(transcript, harness: session.harness, status: .ready,
                                    latestTurnIsComplete: session.completionState == .completed,
                                    latestTurnWasCutOff: session.completionState == .interrupted)
            timeline.show(presentation, conversationID: id,
                          placeholder: outcome == .reading ? L10n.string("Loading…") : nil)
        }
    }

    private func restore(_ record: ArchivedSessionRecord) {
        if reading?.record.id == record.id { unarchive.isEnabled = false }
        log.write("unarchive: \(record.session.title)")
        Task {
            await model.unarchive(record)
            let isShown = reading?.record.id == record.id
            guard model.store.sessions.contains(where: { $0.id == record.id }) else {
                if isShown { unarchive.isEnabled = true }
                return
            }
            log.write("unarchived: \(record.session.title)")
            guard isShown else { return }
            close()
            onUnarchived(record.id)
        }
    }
}
