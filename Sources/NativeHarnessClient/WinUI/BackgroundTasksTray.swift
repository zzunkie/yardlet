import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class BackgroundTasksTray {
    struct Line: Equatable {
        let id: String
        let title: String
        let model: String?
        let depth: Int
        let startedAt: Date
        let opensConversation: Bool
        let canStop: Bool
        let isStopping: Bool
        let error: String?

        init(_ row: BackgroundTasksProjection.Row, names: HarnessModelNames?, controls: HarnessActivityControlState, stops: Bool) {
            id = row.id
            title = row.title
            model = row.showsHarnessModel ? names?.label(model: row.activity.subtask?.model) : nil
            depth = row.depth
            startedAt = row.startedAt
            opensConversation = row.opensConversation
            canStop = stops && row.canStop
            isStopping = controls.stopping.contains(row.id)
            error = controls.errors[row.id]
        }
    }

    private static let pause = Duration.milliseconds(500)
    private static let listHeight: Double = 96

    let view = Border()
    var railLists: @MainActor (SessionRailCardKind) -> Bool = { _ in false }
    var controls: @MainActor () -> HarnessActivityControlState = { HarnessActivityControlState() }
    var open: (@MainActor (TaskSideDetail) -> Void)?
    var stop: (@MainActor (HarnessActivity) -> Void)?
    var stopAll: (@MainActor (_ stop: @escaping @MainActor () -> Void) -> Void)?
    private let model: AppModel
    private let log: QAEventLog
    private let head = Grid()
    private let list = StackPanel()
    private let scroller = ScrollViewer()
    private let count = ComposerParts.label("", size: ConversationStyle.captionSize + 1, color: WindowsTheme.secondaryText,
                                            weight: 400)
    private let chevron = ConversationStyle.icon("\u{E70D}", size: 9)
    private let toggle = Button()
    private lazy var stopEverything = ComposerTray.button(L10n.string("Stop all"), color: WindowsTheme.secondaryText) {
        [weak self] in self?.askToStopAll()
    }
    private var sessionID: SessionRecord.ID?
    private var expanded: Set<SessionRecord.ID> = []
    private var projection = BackgroundTasksProjection(entries: [])
    private var lines: [Line] = []
    private var clocks: [(label: TextBlock, start: Date)] = []
    private var clock: Task<Void, Never>?
    private var generation = 0
    private var readAt: ContinuousClock.Instant?
    private var waiting: Task<Void, Never>?

    init(model: AppModel, log: QAEventLog) {
        self.model = model
        self.log = log
        make()
    }

    func show(_ id: SessionRecord.ID?) {
        guard id != sessionID else { return }
        sessionID = id
        generation += 1
        waiting?.cancel()
        waiting = nil
        draw(BackgroundTasksProjection(entries: []), HarnessActivityControlState(), stops: false)
        read()
    }

    func read() {
        waiting?.cancel()
        waiting = nil
        generation += 1
        guard let sessionID else { return }
        let current = generation
        readAt = .now
        let (projection, controls, stops) = withObservationTracking {
            let agents = !railLists(.agents), tasks = !railLists(.backgroundTasks)
            let entries = agents || tasks ? model.railEntries(for: sessionID) : []
            return (BackgroundTasksProjection(entries: entries, includesAgents: agents, includesTasks: tasks),
                    controls(), stop != nil && model.isAttached(sessionID))
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.readSoon()
            }
        }
        draw(projection, controls, stops: stops)
    }

    private func readSoon() {
        guard waiting == nil else { return }
        let left = readAt.map { Self.pause - (ContinuousClock.now - $0) } ?? .zero
        guard left > .zero else { return read() }
        waiting = Task { [weak self] in
            try? await Task.sleep(for: left)
            guard !Task.isCancelled else { return }
            self?.waiting = nil
            self?.read()
        }
    }

    private func make() {
        SidebarStyle.columns(head, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        head.columnSpacing = 6
        head.minHeight = 30
        let icon = ComposerParts.glyph("\u{E716}", size: 12)
        icon.verticalAlignment = .center
        count.verticalAlignment = .center
        toggle.content = ConversationStyle.row([icon, count], shortening: 1, spacing: 7)
        ComposerParts.styleFlat(toggle)
        toggle.padding = Thickness(left: 6, top: 3, right: 6, bottom: 3)
        toggle.horizontalAlignment = .stretch
        toggle.horizontalContentAlignment = .left
        toggle.click.addHandler { [weak self] _, _ in self?.turn() }
        head.children.append(toggle)
        try? Grid.setColumn(stopEverything, 1)
        head.children.append(stopEverything)
        let fold = Button()
        ComposerParts.styleFlat(fold)
        fold.width = 24
        fold.height = 24
        fold.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        fold.content = chevron
        fold.verticalAlignment = .center
        try? AutomationProperties.setName(fold, L10n.string("Background tasks"))
        fold.click.addHandler { [weak self] _, _ in self?.turn() }
        try? Grid.setColumn(fold, 2)
        head.children.append(fold)

        list.padding = Thickness(left: 24, top: 0, right: 10, bottom: 6)
        scroller.content = list
        scroller.maxHeight = Self.listHeight
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        try? AutomationProperties.setName(scroller, L10n.string("Background tasks"))
        let content = RailCards.stack([head, scroller], spacing: 0)
        content.margin = Thickness(left: 6, top: 0, right: 4, bottom: 0)
        view.child = content
        ComposerTray.style(view)
        view.visibility = .collapsed
        view.loaded.addHandler { [weak self] _, _ in self?.runClock() }
        view.unloaded.addHandler { [weak self] _, _ in self?.runClock() }
    }

    private var isExpanded: Bool { sessionID.map(expanded.contains) ?? false }

    private func turn() {
        guard let sessionID else { return }
        if expanded.remove(sessionID) == nil { expanded.insert(sessionID) }
        log.write("background tasks: \(isExpanded ? "expanded" : "collapsed")")
        fold()
    }

    private func fold() {
        scroller.visibility = isExpanded ? .visible : .collapsed
        chevron.glyph = isExpanded ? "\u{E70E}" : "\u{E70D}"
        try? AutomationProperties.setItemStatus(toggle, L10n.string(isExpanded ? "Expanded" : "Collapsed"))
        runClock()
    }

    private func draw(_ next: BackgroundTasksProjection, _ controls: HarnessActivityControlState, stops: Bool) {
        projection = next
        let names = next.rows.contains(where: \.showsHarnessModel) ? modelNames : nil
        let nextLines = next.rows.map { Line($0, names: names, controls: controls, stops: stops) }
        guard nextLines != lines else { return }
        if nextLines.count != lines.count { log.write("background tasks: \(nextLines.count)") }
        lines = nextLines
        view.visibility = lines.isEmpty ? .collapsed : .visible
        count.text = next.countText
        try? AutomationProperties.setName(toggle, next.countText)
        stopEverything.visibility = lines.contains { $0.canStop && !$0.isStopping } ? .visible : .collapsed
        let held = KeptKeyboard(in: list)
        list.children.clear()
        clocks = []
        for line in lines { list.children.append(row(line)) }
        fold()
        held?.restore(in: list, or: toggle)
    }

    private var modelNames: HarnessModelNames? {
        model.store.sessions.first { $0.id == sessionID }.map { session in
            HarnessModelNames(harness: session.harness, claude: model.modelCatalogs.claudeModels(for: session.connection),
                              codex: model.modelCatalogs.codexModels(for: session.connection),
                              threadModel: model.modelCatalogs.codexThreads[session.id]?.model)
        }
    }

    private func row(_ line: Line) -> UIElement {
        let state = RailCards.words(line.isStopping ? L10n.string("Stopping…") : "", color: WindowsTheme.secondaryText)
        if !line.isStopping {
            ConversationStyle.steadyDigits(state)
            state.text = BackgroundTasksProjection.elapsedText(since: line.startedAt, now: Date())
            clocks.append((state, line.startedAt))
        }
        let glyph = line.opensConversation ? "\u{E77B}" : ConversationStyle.Glyph.terminal
        let title = Self.nested(RailCards.row(glyph, Self.title(line)), at: line.depth)
        let placed = Grid()
        placed.columnSpacing = 8
        SidebarStyle.columns(placed, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        placed.margin = Thickness(left: Double(line.depth) * 18, top: 0, right: 0, bottom: 0)
        if let open {
            let detail: TaskSideDetail = line.opensConversation ? .subtask(activityID: line.id, title: line.title)
                : .panel(.claudeTaskOutput(activityID: line.id, title: line.title))
            let button = RailCards.button(title, name: line.title, help: line.title) { open(detail) }
            KeptKeyboard.name(button, "open \(line.id)")
            try? AutomationProperties.setHelpText(button, line.opensConversation ? L10n.string("Open child task")
                : L10n.string("View output"))
            placed.children.append(button)
        } else {
            placed.children.append(title)
        }
        try? Grid.setColumn(state, 1)
        placed.children.append(state)
        if line.canStop {
            let id = line.id
            let button = RailCards.iconButton(ComposerParts.Glyph.stop, name: L10n.string("Stop this task")) { [weak self] in
                PressOnce.act { self?.stopTask(id) }
            }
            KeptKeyboard.name(button, "stop \(id)")
            button.isEnabled = !line.isStopping
            try? Grid.setColumn(button, 2)
            placed.children.append(button)
        }
        guard let error = line.error else { return placed }
        let words = ConversationStyle.prose(error, size: 11)
        words.foreground = SidebarStyle.red.brush
        words.maxLines = 2
        return RailCards.stack([placed, words])
    }

    private static func nested(_ row: Grid, at depth: Int) -> Grid {
        guard depth > 0 else { return row }
        let mark = ComposerParts.label("↳", size: 11, color: WindowsTheme.tertiaryText, weight: 400)
        try? AutomationProperties.setAccessibilityView(mark, .raw)
        let line = ConversationStyle.marked(mark, row, spacing: 6)
        mark.verticalAlignment = .center
        return line
    }

    private static func title(_ line: Line) -> FrameworkElement {
        let title = RailCards.words(line.title)
        guard let model = line.model else { return title }
        let name = ComposerParts.label(model, size: 11, color: WindowsTheme.tertiaryText, weight: 400)
        let row = ConversationStyle.row([title, name], shortening: 0)
        row.horizontalAlignment = .stretch
        HomeRows.shareRoom(of: row, name: title, column: 0)
        return row
    }

    private func stopTask(_ id: String) {
        guard let row = projection.rows.first(where: { $0.id == id }) else { return }
        stop?(row.activity)
    }

    private func askToStopAll() {
        let asked = sessionID
        stopAll? { [weak self] in
            guard let self, self.sessionID == asked else { return }
            let stopping = self.controls().stopping
            for activity in self.projection.stopAllTargets(isStopping: stopping.contains) { self.stop?(activity) }
        }
    }

    private func runClock() {
        guard view.isLoaded, isExpanded, !clocks.isEmpty else {
            clock?.cancel()
            clock = nil
            return
        }
        tick()
        guard clock == nil else { return }
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        let now = Date()
        for (label, start) in clocks { label.text = BackgroundTasksProjection.elapsedText(since: start, now: now) }
    }
}
