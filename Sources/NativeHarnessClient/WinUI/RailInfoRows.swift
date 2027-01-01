import Foundation
import UWP
import WinUI

@MainActor
struct RailInfoRows {
    private static let runningLimit = 6
    private static let outputLimit = 5
    private static let valueWidth: Double = 104
    private static let widestValue: Double = 130
    private static let meterWidth: Double = 44
    private static let percentWidth: Double = 34
    private static let step = Double(DesignSpaceMetrics.s16)

    let cards: RailCards
    let folds: @MainActor () -> SessionRailFolds
    let fold: @MainActor (SessionRailFolds) -> Void

    private var reading: RailFeed.Reading { cards.reading }
    private var content: SessionRailContent { cards.reading.content }
    private var actions: RailActions { cards.actions }

    func element(_ section: RailInfoSection) -> UIElement? {
        switch section {
        case .preview: content.preview.flatMap { cards.preview($0) }.map { RailInfoFace.within($0) }
        case .progress: content.progress.flatMap { progress($0) }
        case .place: place(content.environment)
        case .changes: nil
        case .running: running()
        case .outputs: outputs()
        case .suggestions: RailInfoFace.within(cards.suggestions(content.suggestions))
        case .account: account()
        case .limits: content.usage.map { limits($0) }
        case .connectors: content.connectors.map { RailInfoFace.within(cards.connectors($0)) }
        case .usage: usage()
        }
    }

    private func progress(_ progress: SessionRailContent.Progress) -> UIElement? {
        let steps = progress.plan.steps, isOpen = !folds().isFolded(.progress)
        guard let focus = steps.first(where: { $0.id == progress.currentStepID }) ?? steps.last else { return nil }
        let list = RailInfoFace.list([])
        if isOpen, let explanation = progress.plan.explanation, !explanation.isEmpty {
            let words = ConversationStyle.prose(explanation, size: RailInfoFace.valueSize, tone: .secondary)
            words.maxLines = 3
            words.textTrimming = .characterEllipsis
            list.children.append(RailInfoFace.within(words))
        }
        for step in isOpen ? steps : [focus] {
            let isFocus = step.id == focus.id
            let line = RailInfoFace.line(mark(step, isCurrent: step.id == progress.currentStepID),
                                         title(step, isWhole: isOpen, isFocus: isFocus),
                                         isFocus ? [RailInfoFace.value(progress.summary)] : [])
            guard isFocus else {
                let state = step.status == .completed ? "Completed" : step.status == .inProgress ? "In progress" : "Pending"
                try? AutomationProperties.setName(line, "\(step.text), \(L10n.string(state))")
                list.children.append(RailInfoFace.still(line))
                continue
            }
            let button = RailInfoFace.button(line, name: L10n.string("Progress")) {
                var next = folds()
                next.setFolded(.progress, isOpen)
                fold(next)
            }
            let state = [progress.summary, step.text, L10n.string(isOpen ? "Expanded" : "Collapsed")]
            try? AutomationProperties.setItemStatus(button, state.joined(separator: ", "))
            if !isOpen { try? ToolTipService.setToolTip(button, step.text) }
            list.children.append(button)
        }
        return list
    }

    private func title(_ step: ConversationPlan.Step, isWhole: Bool, isFocus: Bool) -> FrameworkElement {
        guard isWhole else { return RailInfoFace.title(step.text) }
        let words = ConversationStyle.prose(step.text, size: RailInfoFace.size, tone: isFocus ? .primary : .secondary,
                                            selectable: false)
        words.margin = Thickness(left: 0, top: 4, right: 0, bottom: 4)
        return words
    }

    private func mark(_ step: ConversationPlan.Step, isCurrent: Bool) -> FrameworkElement {
        if step.status == .completed { return RailInfoFace.icon(ConversationStyle.Glyph.check) }
        if isCurrent, content.isWorking {
            return WorkingRing.view(size: TextScale.shared.value.room(Double(DesignProgressMetrics.largeSpinner), holding: 11))
        }
        return ComposerParts.glyph(ConversationStyle.Glyph.circle, size: 12)
    }

    private func place(_ environment: SessionRailContent.Environment) -> UIElement {
        let list = RailInfoFace.list([])
        if let host = environment.hostName {
            list.children.append(RailInfoFace.still(RailInfoFace.line(
                RailInfoFace.icon(RailCards.Glyph.computer), RailInfoFace.title(host, offersWhole: true))))
        }
        let title = environment.branch ?? environment.folderName
        let isApart = environment.worktreeName != nil && environment.branch != nil
        let glyph = environment.branch == nil ? RailCards.Glyph.folder : RailCards.Glyph.branch
        let line = RailInfoFace.line(RailInfoFace.icon(glyph), RailInfoFace.title(title),
                                     isApart ? [RailInfoFace.value(L10n.string("Worktree"))] : [])
        let button = RailInfoFace.button(line, name: title)
        KeptKeyboard.name(button, "place")
        if isApart { try? AutomationProperties.setItemStatus(button, L10n.string("Worktree")) }
        HoverHint.show(environment.folderURL.map { ProjectSidebarPresentation.displayPath(for: $0) } ?? title, on: button)
        button.flyout = RailInfoMenus.opening { RailInfoMenus.place(environment, actions, in: $0) }
        list.children.append(button)
        return list
    }

    private func running() -> UIElement {
        let agents: [() -> UIElement] = (content.agents?.agents ?? []).map { agent in { self.agent(agent) } }
        let timed: [() -> UIElement] = cards.timed(content).map { row in { RailInfoFace.beside(row()) } }
        let tasks: [() -> UIElement] = (content.backgroundTasks?.rows ?? []).map { row in { task(row) } }
        let terminals: [() -> UIElement] = content.backgroundTerminals.map { item in { terminal(item) } }
        let list = limited(agents + timed + tasks + terminals, to: Self.runningLimit) { $0() }
        list.children.insertAt(0, RailInfoFace.heading(SessionRailInfoGroup.running.title))
        if let button = cards.stopAll(content) { list.children.append(Self.more(button)) }
        return list
    }

    private func limited<Item>(_ items: [Item], to limit: Int, row: (Item) -> UIElement) -> StackPanel {
        let list = cards.limited(items, to: limit, row: row)
        list.spacing = 0
        if !cards.showsAll, items.count > limit,
           let button = list.children.getAt(list.children.size - 1) as? Button { _ = Self.more(button) }
        return list
    }

    private static func more(_ button: Button) -> Button {
        button.margin = Thickness(left: RailInfoFace.inset - 2, top: 4, right: 0, bottom: 2)
        return button
    }

    private func agent(_ agent: SessionRailAgents.Agent) -> UIElement {
        let isStopping = reading.stopping.contains(agent.controlKey), isWaiting = agent.status == .waiting
        var isTask = false
        if case .childTask = agent.kind { isTask = true }
        let glyph = agent.depth > 0 ? "\u{E72A}" : isTask ? ConversationStyle.Glyph.message : "\u{E77B}"
        let logo = agent.depth > 0 ? nil : agent.harness.flatMap { RailInfoFace.logo($0) }
        let state = cards.status(of: agent, isStopping: isStopping)
        if isWaiting {
            state?.foreground = WindowsTheme.text.brush
            state?.fontWeight = UWP.FontWeight(weight: 600)
        }
        let model = agent.harnessLabel ?? reading.modelNames.label(model: agent.model)
        let line = activity(logo ?? RailInfoFace.icon(glyph), agent.title, isStrong: isWaiting, state: state,
                            about: model, hint: isTask ? "Open task" : "Open conversation", key: agent.id,
                            open: cards.opening(agent), stop: stop(agent, isStopping: isStopping))
        line.margin.left = Double(agent.depth) * Self.step
        guard !agent.requests.isEmpty || !agent.questions.isEmpty, let answers = actions.answers,
              let requestCards = cards.requestCards else { return line }
        let asked = RailCards.stack(spacing: 8)
        asked.margin = Thickness(left: RailInfoFace.inset, top: 4, right: RailInfoFace.inset, bottom: 4)
        requestCards.place(agent, in: asked, answers: answers, workspaceURL: reading.session.workspaceURL)
        return RailInfoFace.list([line, asked])
    }

    private func stop(_ agent: SessionRailAgents.Agent, isStopping: Bool) -> Button? {
        guard agent.canStop, agent.status.isUnderWay, let stop = actions.stopAgent else { return nil }
        return stopButton(L10n.string("Stop agent"), key: agent.id, isStopping: isStopping) { stop(agent) }
    }

    private func task(_ row: BackgroundTasksProjection.Row) -> UIElement {
        let isStopping = reading.stopping.contains(row.id), id = row.activity.id, title = row.title
        let glyph = row.depth > 0 ? "\u{E72A}" : row.opensConversation ? "\u{E77B}" : ConversationStyle.Glyph.terminal
        let model = row.showsHarnessModel ? reading.modelNames.label(model: row.activity.subtask?.model) : nil
        let state = isStopping ? RailInfoFace.value(L10n.string("Stopping…")) : cards.elapsed(since: row.startedAt)
        var button: Button?
        if row.canStop, let stop = actions.stopTask {
            button = stopButton(L10n.string("Stop process"), key: row.id, isStopping: isStopping) { stop(row.activity) }
        }
        let line = activity(RailInfoFace.icon(glyph), title, state: state, about: model,
                            hint: row.opensConversation ? "Open conversation" : "View output", key: row.id,
                            open: actions.opening(row.opensConversation ? .subtask(activityID: id, title: title)
                                : .panel(.claudeTaskOutput(activityID: id, title: title))), stop: button)
        line.margin.left = Double(row.depth) * Self.step
        return line
    }

    private func terminal(_ terminal: CodexBackgroundTerminal) -> UIElement {
        let isStopping = reading.stopping.contains(terminal.id)
        let button = actions.stopTerminal.map { stop in
            stopButton(L10n.string("Stop process"), key: terminal.id, isStopping: isStopping) { stop(terminal) }
        }
        return activity(RailInfoFace.icon(ConversationStyle.Glyph.terminal),
                        terminal.command.isEmpty ? L10n.string("Background terminal") : terminal.command,
                        state: isStopping ? RailInfoFace.value(L10n.string("Stopping…")) : nil, about: nil,
                        hint: "View output", key: terminal.id,
                        open: actions.opening(.panel(.codexTerminal(processID: terminal.processID, itemID: terminal.itemID,
                                                                    title: terminal.command))), stop: button)
    }

    private func stopButton(_ name: String, key: String, isStopping: Bool,
                            _ stop: @escaping @MainActor () -> Void) -> Button {
        let button = RailCards.iconButton(ComposerParts.Glyph.stop, name: name) { PressOnce.act(stop) }
        KeptKeyboard.name(button, "stop \(key)")
        button.isEnabled = !isStopping
        return button
    }

    private func activity(_ mark: FrameworkElement, _ title: String, isStrong: Bool = false, state: TextBlock?,
                          about: String?, hint: String, key: String, open: (@MainActor () -> Void)?, stop: Button?) -> Grid {
        let face = RailInfoFace.line(mark, RailInfoFace.title(title, isStrong: isStrong), state.map { [$0] } ?? [])
        let help = [title, about].compactMap(\.self).joined(separator: "\n")
        let row = Grid()
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        if let open {
            let button = RailInfoFace.button(face, name: title, action: open)
            KeptKeyboard.name(button, "open \(key)")
            if let about { try? AutomationProperties.setItemStatus(button, about) }
            HoverHint.show(help, on: button, after: L10n.string(hint))
            row.children.append(button)
        } else {
            _ = RailInfoFace.still(face)
            try? ToolTipService.setToolTip(face, help)
            row.children.append(face)
        }
        if let stop {
            stop.margin = Thickness(left: 0, top: 0, right: RailInfoFace.inset - 3, bottom: 0)
            try? Grid.setColumn(stop, 1)
            row.children.append(stop)
        }
        return row
    }

    private func outputs() -> UIElement {
        let list = limited(content.outputs, to: Self.outputLimit) { output in
            let openFile = actions.openFile
            let line = RailInfoFace.line(RailInfoFace.icon(RailCards.glyph(output.url)), RailInfoFace.title(output.name))
            let button = RailInfoFace.button(line, name: output.name, help: cards.path(of: output)) { openFile(output.url) }
            if let writtenAt = output.writtenAt {
                let tell = {
                    let age = RelativeTime.ago(writtenAt, relativeTo: Date(), named: true)
                    _ = try? AutomationProperties.setItemStatus(button, age)
                }
                tell()
                cards.ticks.add(eachSecond: false, tell)
            }
            button.contextFlyout = cards.menu(of: output)
            return button
        }
        list.children.insertAt(0, RailInfoFace.heading(SessionRailInfoGroup.outputs.title))
        return list
    }

    private func account() -> UIElement {
        let harness = content.environment.harness, name = content.settings?.accountName
        let hasDetails = RailInfoSection.hasUsageDetails(content), connectors = content.connectors != nil
        let logo = RailInfoFace.logo(harness), title = RailInfoFace.title(harness.displayName, offersWhole: true)
        var trailing: [FrameworkElement] = []
        if let name {
            let label = MiddleLabel(content.settings?.accountLabel ?? name, size: RailInfoFace.valueSize, weight: 400,
                                    offersWhole: false).view
            label.maxWidth = TextScale.shared.value.width(Self.valueWidth, holding: RailInfoFace.valueSize,
                                                          atMost: Self.widestValue)
            trailing.append(label)
        }
        guard name != nil || connectors || hasDetails else {
            return RailInfoFace.still(RailInfoFace.line(logo, title))
        }
        let caret = ComposerParts.glyph(ConversationStyle.Glyph.chevronDown, size: 9)
        trailing.append(caret)
        let button = RailInfoFace.button(RailInfoFace.line(logo, title, trailing), name: harness.displayName)
        KeptKeyboard.name(button, "account")
        if let name { try? AutomationProperties.setItemStatus(button, name) }
        HoverHint.show(name ?? harness.displayName, on: button)
        button.flyout = RailInfoMenus.opening {
            RailInfoMenus.account(content, actions, folds: folds, fold: fold, in: $0)
        }
        return button
    }

    private func limits(_ account: SessionRailAccount) -> UIElement {
        cards.followResets(of: account)
        let limits = content.infoUsage.limits, size = Double(DesignTypeMetrics.control)
        let list = RailInfoFace.list([])
        list.margin = Thickness(left: RailInfoFace.leading, top: 0, right: RailInfoFace.inset, bottom: 0)
        let scale = TextScale.shared.value, gap = RailInfoFace.gap
        let percent = scale.width(Self.percentWidth, holding: size)
        let names = limits.map { ComposerParts.label($0.label, size: size, weight: 400) }
        let widest = names.map { HomeRows.width($0) }.max() ?? 0
        let isBeside = widest + gap + Self.meterWidth + gap + percent <= RailInfoFace.wordsRoom
        for (limit, name) in zip(limits, names) {
            let meter = RailMeter.element(limit.fraction, tint: limit.isLow ? WindowsTheme.warn : WindowsTheme.accent,
                                          height: Double(DesignProgressMetrics.meter),
                                          least: limit.fraction > 0 ? Double(DesignProgressMetrics.meter) : 0)
            let share = ComposerParts.label(limit.text, size: size, color: limit.isLow ? WindowsTheme.warn : WindowsTheme.text,
                                            weight: limit.isLow ? 600 : 400)
            ConversationStyle.steadyDigits(share)
            share.minWidth = percent
            share.textAlignment = .right
            let line = Grid()
            line.columnSpacing = gap
            line.minHeight = scale.height(isBeside ? 26 : 22, holding: size)
            let first = isBeside ? [SidebarStyle.pixels(widest.rounded(.up))] : []
            SidebarStyle.columns(line, first + [SidebarStyle.star, SidebarStyle.auto])
            let parts = (isBeside ? [name] : []) + ([meter as? FrameworkElement, share] as [FrameworkElement?]).compactMap(\.self)
            for (index, part) in parts.enumerated() {
                part.verticalAlignment = .center
                try? Grid.setColumn(part, Int32(index))
                line.children.append(part)
            }
            var row: WinUI.Panel = line
            if !isBeside {
                name.textWrapping = .wrap
                name.maxLines = 2
                row = RailCards.stack([name, line])
            }
            row.background = SidebarStyle.clear
            try? AutomationProperties.setName(row, "\(limit.name), \(limit.text)")
            HoverHint.show([limit.name, limit.resetsAt.map(Self.resets)].compactMap(\.self).joined(separator: " · "), on: row)
            list.children.append(row)
        }
        return list
    }

    private static func resets(_ date: Date) -> String { L10n.format("Resets %@", ProviderNoticeText.resetTime(date)) }

    private func usage() -> UIElement {
        let usage = content.infoUsage
        let list = RailInfoFace.list([])
        for limit in usage.limits {
            guard let resetsAt = limit.resetsAt else { continue }
            list.children.append(RailInfoFace.detail(limit.name, Self.resets(resetsAt)))
        }
        for row in usage.tokens {
            let count = L10n.format("%@ tokens", ComposerContextSummary.tokenText(row.tokens))
            list.children.append(RailInfoFace.detail(row.label, count))
        }
        if let cost = usage.costUSD {
            list.children.append(RailInfoFace.detail(L10n.string("Reported cost"), String(format: "$%.4f", cost)))
        }
        guard let checkedAt = content.usage?.checkedAt else { return list }
        let label = RailInfoFace.value("")
        label.margin = Thickness(left: RailInfoFace.leading, top: 4, right: RailInfoFace.inset, bottom: 4)
        let update = { label.text = L10n.format("Checked %@", RelativeTime.ago(checkedAt, relativeTo: Date(), named: true)) }
        update()
        cards.ticks.add(eachSecond: false, update)
        list.children.append(label)
        return list
    }
}
