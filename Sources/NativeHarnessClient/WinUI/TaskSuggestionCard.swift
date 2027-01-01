import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class TaskSuggestionCard {
    static let maximumWidth: Double = 480
    static let popoverWidth: Double = 424

    let view = Border()
    var holdKeyboard: @MainActor () -> Void = {}
    private let content = StackPanel()
    private var suggestions: [ConversationTaskSuggestion]
    private var actions: TaskSuggestionActions?
    private var links: ConversationLinks
    private var generation = 0
    private var shown: [Row]?
    private var options: (suggestion: ConversationTaskSuggestion.ID, flyout: TaskSuggestionOptionsFlyout)?

    private struct Row: Equatable {
        var suggestion: ConversationTaskSuggestion
        var resolution: TaskSuggestionResolution?
        var progress: TaskSuggestionStore.Progress?
        var place: TaskSuggestionStartPlace?
        var opensTask = false
        var optionsUnavailable: String?
        var canAct = false
    }

    init(_ suggestions: [ConversationTaskSuggestion], actions: TaskSuggestionActions?, links: ConversationLinks) {
        self.suggestions = suggestions
        self.actions = actions
        self.links = links
        view.maxWidth = Self.maximumWidth
        view.horizontalAlignment = .stretch
        view.margin = Thickness(left: 0, top: 6, right: 0, bottom: 6)
        view.cornerRadius = ConversationStyle.corners(WindowsTheme.panelCornerRadius)
        view.borderBrush = WindowsTheme.strongSeparator.brush
        view.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        view.child = content
        KeyboardRest.prepare(view)
        view.unloaded.addHandler { [weak self] _, _ in
            guard let self, !self.view.isLoaded else { return }
            self.options?.flyout.withdraw()
        }
        follow()
    }

    func update(_ suggestions: [ConversationTaskSuggestion], actions: TaskSuggestionActions?, links: ConversationLinks) {
        self.suggestions = suggestions
        self.actions = actions
        self.links = links
        follow()
    }

    private func follow() {
        generation += 1
        let current = generation
        let rows = withObservationTracking { read() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        guard rows != shown else { return }
        shown = rows
        draw(rows)
    }

    private func read() -> [Row] {
        TaskSuggestionList.shownRows(suggestions.map { ($0, actions?.resolution($0.id)) }).map { suggestion, resolution in
            var row = Row(suggestion: suggestion, resolution: resolution)
            row.progress = actions?.progress(suggestion.id)
            if resolution == nil {
                row.place = actions?.startPlace(suggestion)
                    ?? TaskSuggestionStartPlace(startsInWorktree: suggestion.startsInNewWorktree)
            }
            row.opensTask = resolution?.startedTaskID.map { actions?.canOpenTask($0) == true } ?? false
            row.optionsUnavailable = actions?.optionsUnavailable
            row.canAct = actions != nil
            return row
        }
    }

    private func draw(_ rows: [Row]) {
        if let options, !rows.contains(where: { $0.suggestion.id == options.suggestion && $0.resolution == nil }) {
            options.flyout.withdraw()
        }
        let held = KeptKeyboard(in: content), hadKeyboard = held != nil || KeyboardRest.has(view)
        content.children.clear()
        view.visibility = rows.isEmpty ? .collapsed : .visible
        guard !rows.isEmpty else {
            if hadKeyboard { holdKeyboard() }
            return
        }
        try? AutomationProperties.setName(view, TaskSuggestionList.countText(rows.count))
        content.children.append(band(rows))
        for (index, row) in rows.enumerated() {
            if index > 0 { content.children.append(Self.line()) }
            content.children.append(element(row))
        }
        if hadKeyboard { view.holdStill { giveKeyboard(back: held) } }
    }

    private func giveKeyboard(back held: KeptKeyboard?) {
        if held?.returns(to: content) == true { return }
        let words = KeptKeyboard.controls(in: content).first { KeptKeyboard.id($0).hasPrefix("read ") }
        try? words?.updateLayout()
        if words.map({ WindowKeyboard.give(to: $0) }) != true { KeyboardRest.take(in: view) }
    }

    private func band(_ rows: [Row]) -> UIElement {
        let words = ConversationStyle.row([], spacing: 8)
        words.children.append(ConversationStyle.text(
            rows.count == 1 ? L10n.string("New session") : TaskSuggestionList.countText(rows.count),
            size: ConversationStyle.calloutSize, selectable: false, wraps: false))
        let started = rows.filter { $0.resolution?.outcome == .started }.count
        if rows.count > 1, started > 0 {
            words.children.append(ConversationStyle.text(L10n.format("%lld started", started),
                                                         size: ConversationStyle.calloutSize, tone: .secondary,
                                                         selectable: false, wraps: false))
        }
        let band = Border()
        band.background = WindowsTheme.subtleFill.brush
        band.borderBrush = WindowsTheme.separator.brush
        band.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        band.padding = Thickness(left: 14, top: 8, right: 14, bottom: 8)
        let corner = WindowsTheme.panelCornerRadius - 1
        band.cornerRadius = CornerRadius(topLeft: corner, topRight: corner, bottomRight: 0, bottomLeft: 0)
        band.child = words
        return band
    }

    private static func line() -> Border {
        let line = Border()
        line.height = 1
        line.background = WindowsTheme.separator.brush
        return line
    }

    private func element(_ row: Row) -> UIElement {
        switch row.resolution?.outcome {
        case .started?:
            return started(row)
        case .sentHere?:
            return Self.status(row.suggestion, L10n.string("Sent to this session"))
        case .dismissed?, nil:
            return row.progress == .starting
                ? Self.status(row.suggestion, L10n.string("taskSuggestion.starting"), isActive: true) : offered(row)
        }
    }

    static func title(_ suggestion: ConversationTaskSuggestion) -> String {
        suggestion.title ?? L10n.string("Untitled task")
    }

    private static func statusLine(_ suggestion: ConversationTaskSuggestion, _ status: String, isActive: Bool,
                                   opens: Bool) -> Grid {
        let line = Grid()
        line.columnSpacing = 10
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        let words = ConversationStyle.text(title(suggestion), size: ConversationStyle.calloutSize,
                                           tone: isActive ? .primary : .secondary, selectable: false, wraps: false)
        words.verticalAlignment = .center
        line.children.append(words)
        let state = ConversationStyle.text(status, size: 11, tone: .secondary, selectable: false, wraps: false)
        state.verticalAlignment = .center
        try? Grid.setColumn(state, 1)
        line.children.append(state)
        if opens {
            let caret = ConversationStyle.icon(ConversationStyle.Glyph.chevronRight, size: 8,
                                               brush: WindowsTheme.tertiaryText.brush)
            caret.verticalAlignment = .center
            try? Grid.setColumn(caret, 2)
            line.children.append(caret)
        }
        try? AutomationProperties.setName(line, L10n.format("%@: %@", title(suggestion), status))
        return line
    }

    private static func status(_ suggestion: ConversationTaskSuggestion, _ status: String,
                               isActive: Bool = false) -> UIElement {
        let line = statusLine(suggestion, status, isActive: isActive, opens: false)
        line.padding = Thickness(left: 14, top: 10, right: 14, bottom: 10)
        return line
    }

    private func started(_ row: Row) -> UIElement {
        let words = L10n.string("Started")
        guard row.opensTask, let id = row.resolution?.startedTaskID, let open = actions?.openTask else {
            return Self.status(row.suggestion, words)
        }
        let name = Self.title(row.suggestion)
        let button = ConversationStyle.plainButton(
            Self.statusLine(row.suggestion, words, isActive: false, opens: true),
            name: L10n.format("%@: %@", name, words)) { open(id) }
        button.padding = Thickness(left: 14, top: 10, right: 14, bottom: 10)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.cornerRadius = ConversationStyle.corners(0)
        try? ToolTipService.setToolTip(button, L10n.format("Open session %@", name))
        button.contextFlyout = links.menu(for: TaskLink.url(id), text: name)
        return button
    }

    private func offered(_ row: Row) -> UIElement {
        let suggestion = row.suggestion
        let body = StackPanel()
        body.spacing = 8
        body.padding = Thickness(left: 14, top: 10, right: 14, bottom: 10)
        body.children.append(heading(row))
        if case let .failed(reason)? = row.progress {
            let words = ConversationStyle.prose(reason, size: 12)
            words.foreground = SidebarStyle.red.brush
            words.maxLines = 3
            words.textTrimming = .characterEllipsis
            body.children.append(words)
        }
        guard row.canAct, let actions else { return body }
        let ends = Grid()
        ends.columnSpacing = 6
        SidebarStyle.columns(ends, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        let isFree = row.progress != .sending
        let choices = ComposerParts.control(title: L10n.string("Options"))
        choices.isEnabled = isFree && row.optionsUnavailable == nil
        KeptKeyboard.name(choices, "options \(suggestion.id)")
        let explained = Border()
        explained.background = SidebarStyle.clear
        explained.child = choices
        HoverHint.show(row.optionsUnavailable ?? L10n.string("taskSuggestion.optionsHelp"), on: choices, over: explained,
                       after: Self.title(suggestion))
        choices.click.addHandler { [weak self] sender, _ in
            guard let control = sender as? FrameworkElement else { return }
            self?.showOptions(for: suggestion, at: control)
        }
        ends.children.append(explained)
        let here = ConversationStyle.grayButton(L10n.string("Do it here")) { PressOnce.act { actions.doHere(suggestion) } }
        try? Grid.setColumn(here, 2)
        ends.children.append(here)
        let isDesign = NewDesign.shows(.conversation), startTitle = L10n.string("Start")
        let begin: @MainActor () -> Void = { PressOnce.act { actions.start(suggestion) } }
        let start = isDesign ? DesignParts.button(startTitle, as: .primary, size: .small, action: begin)
            : ConversationStyle.prominentButton(startTitle, action: begin)
        try? Grid.setColumn(start, 3)
        ends.children.append(start)
        for (name, button) in [("here", here), ("start", start)] {
            KeptKeyboard.name(button, "\(name) \(suggestion.id)")
            button.isEnabled = isFree
            try? AutomationProperties.setHelpText(button, Self.title(suggestion))
            if isDesign, name == "start" { continue }
            button.fontSize = 12
            button.padding = Thickness(left: 10, top: 3, right: 10, bottom: 4)
        }
        body.children.append(ends)
        return body
    }

    private func heading(_ row: Row) -> UIElement {
        let suggestion = row.suggestion
        let name = Self.title(suggestion)
        let heading = Grid()
        heading.columnSpacing = 10
        SidebarStyle.columns(heading, [SidebarStyle.star, SidebarStyle.auto])
        let words = StackPanel()
        words.spacing = 2
        let title = ConversationStyle.prose(name, size: ConversationStyle.calloutSize, selectable: false)
        title.fontWeight = UWP.FontWeight(weight: 500)
        title.maxLines = 2
        title.textTrimming = .characterEllipsis
        words.children.append(title)
        let place = row.place ?? TaskSuggestionStartPlace(startsInWorktree: false)
        if let summary = Self.summary(place, tldr: suggestion.tldr) { words.children.append(summary) }
        let open = ConversationStyle.plainButton(words, name: name) {}
        open.horizontalAlignment = .stretch
        open.horizontalContentAlignment = .stretch
        open.margin = Thickness(left: -2, top: 0, right: 0, bottom: 0)
        try? AutomationProperties.setHelpText(open, place.summary(tldr: suggestion.tldr))
        open.flyout = Self.prompt(suggestion)
        KeptKeyboard.name(open, "read \(suggestion.id)")
        heading.children.append(open)
        if let actions {
            let label = L10n.format("Dismiss suggestion %@", name)
            let dismiss = ComposerParts.iconButton(ComposerParts.Glyph.remove, name: label, size: 10,
                                                   foreground: WindowsTheme.secondaryText, fill: nil, radius: 6, side: 22)
            dismiss.verticalAlignment = .top
            dismiss.click.addHandler { _, _ in PressOnce.act { actions.dismiss(suggestion.id) } }
            try? Grid.setColumn(dismiss, 1)
            heading.children.append(dismiss)
        }
        return heading
    }

    private static func summary(_ place: TaskSuggestionStartPlace, tldr: String?) -> TextBlock? {
        let words = place.words.joined(separator: " · ")
        let parts = [words.isEmpty ? nil : (words, WindowsTheme.text),
                     place.settings.map { ($0, WindowsTheme.tertiaryText) },
                     tldr.map { ($0, WindowsTheme.secondaryText) }].compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        let block = ConversationStyle.prose("", size: ConversationStyle.calloutSize, tone: .secondary, selectable: false)
        block.maxLines = 3
        block.textTrimming = .characterEllipsis
        WholeWords.fill(block, with: parts.enumerated().flatMap { index, part in
            (index > 0 ? [run(" · ", WindowsTheme.secondaryText)] : []) + [run(part.0, part.1)]
        })
        return block
    }

    private static func run(_ words: String, _ color: ThemeColor) -> Run {
        let run = Run()
        run.text = words
        run.foreground = color.brush
        return run
    }

    static func prompt(_ suggestion: ConversationTaskSuggestion) -> Flyout {
        let words = StackPanel()
        words.spacing = 6
        words.width = popoverWidth
        words.children.append(ConversationStyle.prose(L10n.string("taskSuggestion.popoverLabel"), size: 11, tone: .secondary,
                                                      semibold: true, selectable: false))
        if let title = suggestion.title {
            words.children.append(ConversationStyle.prose(title, size: ConversationStyle.calloutSize, tone: .secondary))
        }
        let scroll = ScrollViewer()
        scroll.maxHeight = 360
        scroll.horizontalScrollBarVisibility = .disabled
        scroll.content = ConversationStyle.prose(suggestion.prompt, size: 12)
        words.children.append(scroll)
        let flyout = Flyout()
        flyout.placement = .bottomEdgeAlignedLeft
        InterfaceFonts.shared.fill(flyout, with: words)
        return flyout
    }

    private func showOptions(for suggestion: ConversationTaskSuggestion, at control: FrameworkElement) {
        guard let source = actions?.optionsContext(suggestion) else { return }
        let below = Point(x: 0, y: Float(control.actualHeight) + 4)
        let place = (try? control.transformToVisual(view)?.transformPoint(below)) ?? below
        let options = TaskSuggestionOptionsFlyout(source: source, card: view, place: place)
        options.onClosed = { [weak self, weak options] in
            if let options, self?.options?.flyout === options { self?.options = nil }
        }
        self.options = (suggestion.id, options)
        options.show()
    }
}
