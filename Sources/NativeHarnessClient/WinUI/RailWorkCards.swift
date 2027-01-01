import Foundation
import UWP
import WinUI

extension RailCards {
    func suggestions(_ suggestions: [ConversationTaskSuggestion]) -> UIElement {
        limited(suggestions, to: 5) { suggestion($0) }
    }

    private func suggestion(_ suggestion: ConversationTaskSuggestion) -> UIElement {
        let title = TaskSuggestionCard.title(suggestion)
        let progress = reading.suggestionProgress[suggestion.id]
        let open = Self.button(Self.row("\u{E8F2}", title, offersWhole: false), name: title, help: title) {}
        open.flyout = TaskSuggestionCard.prompt(suggestion)
        let line = Grid()
        line.columnSpacing = 6
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        line.children.append(open)
        if progress == .starting {
            let words = Self.words(L10n.string("taskSuggestion.starting"), color: WindowsTheme.secondaryText)
            try? Grid.setColumn(words, 1)
            line.children.append(words)
        } else if let offered = actions.suggestions {
            let start = ConversationStyle.grayButton(L10n.string("Start")) { offered.start(suggestion) }
            Self.shrink(start)
            KeptKeyboard.name(start, "start \(suggestion.id)")
            start.isEnabled = progress != .sending
            try? AutomationProperties.setHelpText(start, title)
            try? Grid.setColumn(start, 1)
            line.children.append(start)
            let dismiss = Self.iconButton(ComposerParts.Glyph.remove, name: L10n.format("Dismiss suggestion %@", title)) {
                offered.dismiss(suggestion.id)
            }
            KeptKeyboard.name(dismiss, "dismiss \(suggestion.id)")
            try? Grid.setColumn(dismiss, 2)
            line.children.append(dismiss)
        }
        let stack = Self.stack([line], spacing: 4)
        @discardableResult
        func add(_ words: String, color: ThemeColor, lines: Int32, selectable: Bool = false) -> TextBlock {
            let block = Self.words(words, color: color)
            WholeWords.wrap(block, lines: lines)
            block.isTextSelectionEnabled = selectable
            if selectable { WindowsTheme.dressSelection(of: block) }
            WholeWords.offerCopy(on: block)
            block.margin = Thickness(left: Self.iconWidth + 8, top: 0, right: 0, bottom: 0)
            stack.children.append(block)
            return block
        }
        let place = actions.suggestions?.startPlace(suggestion)
            ?? TaskSuggestionStartPlace(startsInWorktree: suggestion.startsInNewWorktree)
        let summary = place.summary(tldr: suggestion.tldr)
        if !place.line.isEmpty {
            try? AutomationProperties.setName(add(place.line, color: WindowsTheme.secondaryText, lines: 2), summary)
        } else if !summary.isEmpty {
            try? AutomationProperties.setHelpText(open, summary)
        }
        if case let .failed(reason)? = progress { add(reason, color: SidebarStyle.red, lines: 3, selectable: true) }
        return stack
    }

    func agents(_ agents: SessionRailAgents) -> UIElement {
        limited(agents.agents, to: 5) { agent($0) }
    }

    private func agent(_ agent: SessionRailAgents.Agent) -> UIElement {
        let isUnderWay = agent.status.isUnderWay
        let isStopping = reading.stopping.contains(agent.controlKey)
        var childID: UUID?
        if case let .childTask(id) = agent.kind { childID = id }
        let name = Self.words(agent.title, color: isUnderWay || agent.status == .idle ? WindowsTheme.text : WindowsTheme.secondaryText)
        let glyph = agent.depth > 0 ? "\u{E72A}" : childID == nil ? "\u{E77B}" : ConversationStyle.Glyph.message
        let model = Self.words(agent.harnessLabel ?? reading.modelNames.label(model: agent.model), color: WindowsTheme.tertiaryText)
        let title = Self.named([Self.icon(glyph)], name, model: model)
        let line = Grid()
        line.minHeight = 24
        line.columnSpacing = 8
        line.margin = Thickness(left: Double(agent.depth) * 16, top: 0, right: 0, bottom: 0)
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        if let open = opening(agent) {
            let button = Self.button(title, name: agent.title, help: agent.title, action: open)
            KeptKeyboard.name(button, "open \(agent.id)")
            try? AutomationProperties.setHelpText(button, L10n.string(childID == nil ? "Open conversation" : "Open task"))
            line.children.append(button)
        } else {
            try? ToolTipService.setToolTip(title, agent.title)
            line.children.append(title)
        }
        if let status = status(of: agent, isStopping: isStopping) {
            try? Grid.setColumn(status, 1)
            line.children.append(status)
        }
        if agent.canStop, isUnderWay, let stop = actions.stopAgent {
            let button = Self.iconButton(ComposerParts.Glyph.stop, name: L10n.string("Stop agent")) {
                PressOnce.act { stop(agent) }
            }
            KeptKeyboard.name(button, "stop \(agent.id)")
            button.isEnabled = !isStopping
            try? Grid.setColumn(button, 2)
            line.children.append(button)
        }
        guard !agent.requests.isEmpty || !agent.questions.isEmpty, let answers = actions.answers, let requestCards else {
            return line
        }
        let stack = Self.stack([line], spacing: 8)
        requestCards.place(agent, in: stack, answers: answers, workspaceURL: reading.session.workspaceURL)
        return stack
    }

    func opening(_ agent: SessionRailAgents.Agent) -> (@MainActor () -> Void)? {
        if case let .childTask(id) = agent.kind {
            let open = actions.openTask
            return { open(id) }
        }
        guard agent.opensPanel else { return nil }
        let title = agent.title
        return switch agent.kind {
        case let .harnessSubtask(activity): actions.opening(.subtask(activityID: activity.id, title: title))
        case let .codexThread(id): actions.opening(.panel(.codexThread(id, title: title)))
        case let .antigravitySubagent(id): actions.opening(.panel(.antigravitySubagent(id, title: title)))
        case let .yardletAgent(id?, _): actions.opening(.panel(.agentRun(id, title: title)))
        case .yardletAgent(nil, _), .childTask: nil
        }
    }

    func status(of agent: SessionRailAgents.Agent, isStopping: Bool) -> TextBlock? {
        switch agent.status {
        case .pending: return Self.words(L10n.string("Pending"), color: WindowsTheme.secondaryText)
        case .running:
            guard !isStopping else { return Self.words(L10n.string("Stopping…"), color: WindowsTheme.secondaryText) }
            guard let startedAt = agent.startedAt else {
                return Self.words(L10n.string("Working"), color: WindowsTheme.secondaryText)
            }
            return elapsed(since: startedAt)
        case .waiting:
            return Self.words(L10n.string(agent.waitingFor == .input ? "Needs input" : "Needs approval"), color: ComposerParts.orange)
        case .completed: return Self.words(L10n.string("Completed"), color: WindowsTheme.tertiaryText)
        case .failed: return Self.words(L10n.string("Failed"), color: SidebarStyle.red)
        case .stopped: return Self.words(L10n.string("Stopped"), color: WindowsTheme.tertiaryText)
        case .idle: return nil
        }
    }

    func elapsed(since start: Date) -> TextBlock {
        let label = ConversationStyle.steady(Self.words("", color: WindowsTheme.secondaryText))
        let update = { label.text = BackgroundTasksProjection.elapsedText(since: start, now: Date()) }
        update()
        ticks.add(eachSecond: true, update)
        return label
    }

    func background(_ content: SessionRailContent) -> UIElement {
        let tasks = content.backgroundTasks?.rows ?? []
        let rows = timed(content).map { $0() } + tasks.map { task($0) } + content.backgroundTerminals.map { terminal($0) }
        let list = limited(rows, to: 4) { $0 }
        if let button = stopAll(content) { list.children.append(button) }
        return list
    }

    func timed(_ content: SessionRailContent) -> [() -> UIElement] {
        let now = Date()
        let calendar = Calendar.autoupdatingCurrent
        let timed: [(date: Date?, row: () -> UIElement)] = content.sessionJobs.map { item in
            (item.nextRun(after: now)?.date, { job(item) })
        } + content.schedules.map { item in
            (ScheduleRunPolicy.nextRun(of: item, now: now, calendar: calendar), { schedule(item) })
        }
        return timed.enumerated().sorted { a, b in
            let x = a.element.date ?? .distantFuture, y = b.element.date ?? .distantFuture
            return x != y ? x < y : a.offset < b.offset
        }.map(\.element.row)
    }

    func stopAll(_ content: SessionRailContent) -> Button? {
        let tasks = content.backgroundTasks?.rows ?? []
        let stoppable = (actions.stopTask == nil ? 0 : tasks.filter { $0.canStop && !reading.stopping.contains($0.id) }.count)
            + (actions.stopTerminal == nil ? 0
                : content.backgroundTerminals.filter { !reading.stopping.contains($0.id) }.count)
        guard stoppable > 1, let stopAll = actions.stopEverything else { return nil }
        let button = Self.textButton(L10n.string("Stop all"), action: stopAll)
        HoverHint.show(L10n.string("Stop all running tasks?"), on: button)
        return button
    }

    private func twoLines(_ glyph: String, _ title: String, color: ThemeColor = WindowsTheme.text, mark: FrameworkElement? = nil,
                          detail: @escaping () -> String) -> Grid {
        let below = Self.words(detail(), color: WindowsTheme.secondaryText)
        WholeWords.wrap(below, lines: 2)
        ticks.add(eachSecond: false) { WholeWords.show(detail(), in: below) }
        let line: FrameworkElement = mark.map { ConversationStyle.line($0, below, spacing: 4) } ?? below
        let row = Self.row(glyph, Self.stack([Self.words(title, color: color), line], spacing: 1))
        if let icon = row.children.first as? FontIcon {
            icon.verticalAlignment = .top
            icon.margin = Thickness(left: 0, top: 2, right: 0, bottom: 0)
        }
        row.margin = Thickness(left: 0, top: 3, right: 0, bottom: 3)
        return row
    }

    func job(_ job: ClaudeSessionJob) -> UIElement {
        let title = SessionJobText.title(job)
        let row = twoLines(job.kind == .once ? ConversationStyle.Glyph.clock : ComposerParts.Glyph.retry, title) {
            SessionJobText.detail(job, now: Date())
        }
        let tell = { _ = try? AutomationProperties.setName(row, "\(title), \(SessionJobText.detail(job, now: Date()))") }
        tell()
        HoverHint.show(job.prompt, on: row)
        ticks.add(eachSecond: false, tell)
        return row
    }

    func schedule(_ schedule: ScheduledTask) -> UIElement {
        let detail = {
            let now = Date()
            return ScheduleText.railDetail(schedule, nextRun: ScheduleRunPolicy.nextRun(
                of: schedule, now: now, calendar: .autoupdatingCurrent), now: now)
        }
        let row = twoLines(schedule.trigger.isRecurring ? ComposerParts.Glyph.retry : ConversationStyle.Glyph.clock,
                           schedule.name, color: schedule.isEnabled ? WindowsTheme.text : WindowsTheme.secondaryText,
                           mark: ScheduleListRows.stateMark(schedule), detail: detail)
        guard let open = actions.openSchedule else { return row }
        let button = Self.button(row, name: schedule.name, help: L10n.format("Open %@ in Scheduled tasks", schedule.name)) {
            open(schedule.id)
        }
        let tell = { _ = try? AutomationProperties.setItemStatus(button, detail()) }
        tell()
        ticks.add(eachSecond: false, tell)
        return button
    }

    private func task(_ row: BackgroundTasksProjection.Row) -> UIElement {
        let isStopping = reading.stopping.contains(row.id)
        let state = isStopping ? Self.words(L10n.string("Stopping…"), color: WindowsTheme.secondaryText) : elapsed(since: row.startedAt)
        var stopButton: Button?
        if row.canStop, let stop = actions.stopTask {
            let button = Self.iconButton(ComposerParts.Glyph.stop, name: L10n.string("Stop process")) {
                PressOnce.act { stop(row.activity) }
            }
            KeptKeyboard.name(button, "stop \(row.id)")
            button.isEnabled = !isStopping
            stopButton = button
        }
        let turn = row.depth > 0 ? ComposerParts.glyph("\u{E72A}", size: 9, color: WindowsTheme.tertiaryText) : nil
        let icon = Self.icon(row.opensConversation ? "\u{E77B}" : "\u{E756}")
        let model = row.showsHarnessModel ? Self.words(reading.modelNames.label(model: row.activity.subtask?.model),
                                                       color: WindowsTheme.tertiaryText) : nil
        let line = Self.named([turn, icon].compactMap { $0 }, Self.words(row.title), model: model)
        let id = row.activity.id, title = row.title
        let open = actions.opening(row.opensConversation ? .subtask(activityID: id, title: title)
            : .panel(.claudeTaskOutput(activityID: id, title: title)))
        let placed = Self.opening(line, name: row.title, hint: row.opensConversation ? "Open conversation" : "View output",
                                  state: state, stop: stopButton, action: open)
        placed.margin = Thickness(left: Double(row.depth) * 16, top: 0, right: 0, bottom: 0)
        return placed
    }

    private static func opening(_ line: Grid, name: String, hint: String, state: TextBlock? = nil, stop: Button?,
                                action: (@MainActor () -> Void)?) -> Grid {
        let placed = Grid()
        placed.columnSpacing = 8
        SidebarStyle.columns(placed, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        if let action {
            let button = button(line, name: name, help: name, action: action)
            try? AutomationProperties.setHelpText(button, L10n.string(hint))
            placed.children.append(button)
        } else {
            try? ToolTipService.setToolTip(line, name)
            placed.children.append(line)
        }
        for (column, part) in [state, stop].enumerated() {
            guard let part else { continue }
            try? Grid.setColumn(part, Int32(column + 1))
            placed.children.append(part)
        }
        return placed
    }

    private func terminal(_ terminal: CodexBackgroundTerminal) -> UIElement {
        let name = terminal.command.isEmpty ? L10n.string("Background terminal") : terminal.command
        let title = MiddleLabel(name, size: Self.textSize, color: WindowsTheme.text, weight: 400, ending: .words,
                                offersWhole: false)
        title.useCodeFont()
        var trailing: [FrameworkElement] = []
        let isStopping = reading.stopping.contains(terminal.id)
        if isStopping { trailing.append(Self.words(L10n.string("Stopping…"), color: WindowsTheme.secondaryText)) }
        var stopButton: Button?
        if let stop = actions.stopTerminal {
            let button = Self.iconButton(ComposerParts.Glyph.stop, name: L10n.string("Stop process")) {
                PressOnce.act { stop(terminal) }
            }
            KeptKeyboard.name(button, "stop \(terminal.id)")
            button.isEnabled = !isStopping
            stopButton = button
        }
        let open = actions.opening(.panel(.codexTerminal(processID: terminal.processID, itemID: terminal.itemID,
                                                         title: terminal.command)))
        return Self.opening(Self.row("\u{E756}", title.view, trailing: trailing), name: name, hint: "View output",
                            stop: stopButton, action: open)
    }

    func preview(_ preview: SessionRailPreview) -> UIElement? {
        if case .hostBrowser = preview.source { return hostBrowser(preview) }
        guard case let .computer(frame) = preview.source else { return browserPreview(preview) }
        guard let computerPicture else { return nil }
        let picture = ConversationPicture(key: frame.id, name: preview.title, source: .data(frame.data))
        let tile = ConversationStyle.plainButton(computerPicture.framed(picture), name: preview.title) {}
        tile.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        tile.cornerRadius = ConversationStyle.corners(6)
        tile.horizontalAlignment = .stretch
        tile.horizontalContentAlignment = .stretch
        HoverHint.show(L10n.string("View the image"), on: tile)
        ConversationImages.opensViewer(tile, [picture], at: 0)
        let stack = Self.stack([tile, Self.caption(of: preview)], spacing: 8)
        try? AutomationProperties.setName(stack, L10n.format("%@ preview", preview.title))
        return stack
    }

    private static func caption(of preview: SessionRailPreview) -> FrameworkElement {
        ConversationStyle.row([ConversationStyle.icon(ConversationStyle.Glyph.circleFill, size: 6, brush: SidebarStyle.green.brush),
                               words(preview.caption, color: WindowsTheme.secondaryText)], shortening: 1, spacing: 8)
    }

    private func hostBrowser(_ preview: SessionRailPreview) -> UIElement {
        let caption = Self.caption(of: preview)
        caption.minHeight = 24
        let button = Self.button(caption, name: L10n.format("%@ preview", preview.title),
                                 help: L10n.string("Open in the browser panel"), action: actions.openHostBrowser)
        try? AutomationProperties.setHelpText(button, preview.caption)
        return button
    }

    private func browserPreview(_ preview: SessionRailPreview) -> UIElement? {
        guard let picture = browserPicture, let tab = AppBrowser.shared.agentTab(of: reading.session.id) else { return nil }
        ticks.add(eachSecond: true) { [weak picture] in picture?.tick() }
        let key = tab.key
        var open: (@MainActor () -> Void)?
        if let openTab = actions.openBrowserTab { open = { openTab(key) } }
        return picture.show(tab, preview: preview, open: open)
    }
}
