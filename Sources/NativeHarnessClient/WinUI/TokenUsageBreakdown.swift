import UWP
import WinUI

@MainActor
final class TokenUsageBreakdown {
    private struct Name: Equatable {
        var title: String
        var detail: String?
        var harness: HarnessKind?
    }

    private struct Line {
        var name: Name
        var cells: [FrameworkElement]
        let bar: Border
        let tokens: TextBlock
        let cost: TextBlock
        var row: Int32
    }

    let view = StackPanel()
    private static let barWidth: Double = 96
    private static let leastWidthWithBars: Double = 380
    private let log: QAEventLog
    private let table = Grid()
    private let buttons = StackPanel()
    private let moreWords = SettingsGroup.text("")
    private let lessWords = SettingsGroup.text(L10n.string("Show less"))
    private lazy var more = ConversationStyle.plainButton(moreWords, name: "") { [weak self] in self?.showMore() }
    private lazy var less = ConversationStyle.plainButton(lessWords, name: L10n.string("Show less")) { [weak self] in
        self?.showLess()
    }
    private var rows: [TokenUsageRow] = []
    private var bars = TokenUsageBreakdownBars([])
    private var steps = TokenUsageRowSteps()
    private var lines: [String: Line] = [:]
    private var drawn: [UIElement] = []
    private var growing: Task<Void, Never>?
    private var logged: [Int] = []

    init(log: QAEventLog) {
        self.log = log
        view.spacing = 8
        table.columnSpacing = 12
        table.rowSpacing = 8
        SidebarStyle.columns(table, [SidebarStyle.star, SidebarStyle.pixels(Self.barWidth), SidebarStyle.auto, SidebarStyle.auto])
        table.sizeChanged.addHandler { sender, _ in
            guard let table = sender as? Grid, let bars = table.columnDefinitions.getAt(1) else { return }
            let width = table.actualWidth < Self.leastWidthWithBars ? 0 : Self.barWidth
            if bars.width.value != width { bars.width = SidebarStyle.pixels(width) }
        }
        buttons.orientation = .horizontal
        buttons.spacing = 12
        buttons.visibility = .collapsed
        for button in [more, less] {
            button.visibility = .collapsed
            buttons.children.append(button)
        }
        view.children.append(table)
        view.children.append(buttons)
    }

    func show(_ rows: [TokenUsageRow]) {
        if rows != self.rows {
            self.rows = rows
            bars = TokenUsageBreakdownBars(rows)
        }
        draw()
    }

    func stop() {
        growing?.cancel()
        growing = nil
    }

    private func draw() {
        stop()
        let shown = steps.shown(of: rows.map(\.id), made: Set(lines.keys)), wanted = min(steps.limit, rows.count)
        let listed = rows.prefix(shown)
        while table.rowDefinitions.size < UInt32(shown) {
            let height = RowDefinition()
            height.height = SidebarStyle.auto
            table.rowDefinitions.append(height)
        }
        for (index, row) in listed.enumerated() { fill(row, at: Int32(index)) }
        let next = listed.flatMap { lines[$0.id]?.cells ?? [] } as [UIElement]
        table.keepChildren(next, shown: drawn)
        drawn = next
        while table.rowDefinitions.size > UInt32(shown) { table.rowDefinitions.removeAtEnd() }
        if shown == wanted {
            let kept = Set(listed.map(\.id))
            lines = lines.filter { kept.contains($0.key) }
        }
        showButtons()
        if rows.count > TokenUsageRowSteps.short, logged != [shown, rows.count] {
            logged = [shown, rows.count]
            log.write("settings usage: \(shown) of \(rows.count) rows")
        }
        if shown < wanted { growSoon() }
    }

    private func growSoon() {
        growing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(8))
            guard !Task.isCancelled, let self else { return }
            self.draw()
        }
    }

    private func fill(_ row: TokenUsageRow, at index: Int32) {
        let name = Name(title: row.title, detail: row.detail, harness: row.harness)
        var line = lines[row.id] ?? make(name, at: index)
        if line.name != name {
            line.name = name
            line.cells[0] = Self.cell(name, at: line.row)
        }
        if line.row != index {
            line.row = index
            for cell in line.cells { try? Grid.setRow(cell, index) }
        }
        let share = bars.share(row)
        line.bar.width = max(2, Self.barWidth * (share ?? 0))
        line.bar.visibility = share == nil ? .collapsed : .visible
        let tokens = TokenUsageFormat.tokens(row.amount.total), cost = TokenUsageFormat.cost(row.amount.cost)
        if WholeWords.plain(line.tokens.text) != tokens { WholeWords.show(tokens, in: line.tokens) }
        if WholeWords.plain(line.cost.text) != cost { WholeWords.show(cost, in: line.cost) }
        lines[row.id] = line
    }

    private func make(_ name: Name, at index: Int32) -> Line {
        let bar = Border()
        bar.height = 5
        bar.horizontalAlignment = .left
        bar.verticalAlignment = .center
        bar.cornerRadius = ConversationStyle.corners(2.5)
        bar.background = WindowsTheme.accent.brush
        let tokens = TokenUsageSettings.value(""), cost = TokenUsageSettings.value("")
        for value in [tokens, cost] {
            value.horizontalAlignment = .right
            value.verticalAlignment = .center
        }
        for (column, cell) in ([bar, tokens, cost] as [FrameworkElement]).enumerated() {
            try? Grid.setRow(cell, index)
            try? Grid.setColumn(cell, Int32(column + 1))
        }
        return Line(name: name, cells: [Self.cell(name, at: index), bar, tokens, cost], bar: bar, tokens: tokens, cost: cost,
                    row: index)
    }

    private static func cell(_ name: Name, at index: Int32) -> FrameworkElement {
        let cell = TokenUsageSettings.name(name.title, detail: name.detail, harness: name.harness)
        cell.verticalAlignment = .center
        try? Grid.setRow(cell, index)
        return cell
    }

    private func showButtons() {
        let next = steps.next(of: rows.count), showsLess = steps.isLong && rows.count > TokenUsageRowSteps.short
        if next > 0 {
            let title = L10n.format("Show %lld more", next)
            WholeWords.show(title, in: moreWords)
            try? AutomationProperties.setName(more, title)
        }
        let hadKeyboard = [more, less].contains { $0.focusState != .unfocused }
        more.visibility = next > 0 ? .visible : .collapsed
        less.visibility = showsLess ? .visible : .collapsed
        buttons.visibility = next > 0 || showsLess ? .visible : .collapsed
        guard hadKeyboard, let shown = [more, less].first(where: { $0.visibility == .visible }),
              ![more, less].contains(where: { $0.visibility == .visible && $0.focusState != .unfocused }) else { return }
        try? view.updateLayout()
        _ = try? shown.focus(.programmatic)
    }

    private func showMore() {
        steps.showMore()
        draw()
    }

    private func showLess() {
        steps.showLess()
        draw()
    }
}
