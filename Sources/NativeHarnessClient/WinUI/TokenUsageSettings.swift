import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class TokenUsageSettings {
    let view = StackPanel()
    private static let shortList = 6
    private static let barWidth: Double = 96
    private static let leastWidthWithBars: Double = 380
    private static let dayBarHeight: Double = 92
    private static let leastDayGap: Double = 2
    private let source: Source
    private let log: QAEventLog
    private let setting: CatalogSettingRows
    private let limits = StackPanel()
    private let divider = Border()
    private let counting: TextBlock
    private let tokens = StackPanel()
    private let ranges = Border()
    private let stats = WrappingRow(spacing: 32)
    private let days = StackPanel()
    private let kinds = StackPanel()
    private let groupings = Border()
    private let breakdown = StackPanel()
    private var range = TokenUsageRange.week
    private var grouping = TokenUsageGrouping.project
    private var showsAllRows = false
    private var shown: State?
    private var shownRows: [TokenUsageRow]?
    private var isShown = false
    private var generation = 0

    struct State: Equatable {
        var isCounting: Bool
        var days: [TokenUsageDay]
        var limits: [TokenUsageLimitLine]
        var limitsCheckedAt: Date?
        var updatedAt: Date?
    }

    struct Source {
        var countingWords: @MainActor () -> String
        var state: @MainActor () -> State
        var overview: @MainActor () -> TokenUsageOverview
    }

    convenience init(model: AppModel, log: QAEventLog, context: @escaping @MainActor () -> YardletSettingsContext) {
        self.init(source: Source(countingWords: { L10n.string("Counting this computer's transcripts…") }, state: {
            let summary = model.tokenUsage.isEnabled ? model.tokenUsage.summary : nil
            return State(isCounting: model.tokenUsage.isEnabled, days: summary?.days ?? [],
                         limits: model.tokenUsageLimitLines(), limitsCheckedAt: model.tokenUsageLimitsCheckedAt,
                         updatedAt: summary?.updatedAt)
        }, overview: { model.tokenUsageOverview() }), rows: .app(context), log: log)
    }

    init(source: Source, rows: SettingRowSource, log: QAEventLog) {
        self.source = source
        self.log = log
        counting = SettingsGroup.text(source.countingWords())
        setting = CatalogSettingRows([.tokenUsage], log: log, group: SettingsGroup(isCard: false), source: rows)
        view.spacing = SettingsStyle.groupSpacing
        limits.spacing = 12
        divider.height = 1
        divider.background = WindowsTheme.separator.brush
        tokens.spacing = 20
        tokens.children.append(Self.heading(L10n.string("Token usage"), trailing: ranges))
        stats.view.spacing = 12
        for part in [kinds, breakdown] { part.spacing = 8 }
        days.spacing = 4
        for part in [stats.view, days, kinds] { tokens.children.append(part) }
        let places = StackPanel()
        places.spacing = 8
        places.children.append(Self.heading(L10n.string("Where it went"), trailing: groupings, isCaption: true))
        places.children.append(breakdown)
        tokens.children.append(places)
        tokens.children.append(SettingsGroup.text(TokenUsagePrices.footnote))
        for part in [limits, divider, counting, tokens, setting.view] { view.children.append(part) }
        addChoices()
        view.loaded.addHandler { [weak self] _, _ in self?.appear() }
        view.unloaded.addHandler { [weak self] _, _ in self?.disappear() }
    }

    var places: [String: FrameworkElement] { setting.places }

    func refresh() { setting.refresh() }

    private func appear() {
        guard !isShown else { return }
        isShown = true
        shown = nil
        shownRows = nil
        follow()
    }

    private func disappear() {
        isShown = false
        generation += 1
    }

    private func follow() {
        guard isShown else { return }
        generation += 1
        let current = generation
        let (state, countingWords) = withObservationTracking {
            (source.state(), source.countingWords())
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        WholeWords.show(countingWords, in: counting)
        guard state != shown else { return }
        let before = shown
        shown = state
        setting.refresh()
        if before?.limits != state.limits || before?.limitsCheckedAt != state.limitsCheckedAt { drawLimits(state) }
        divider.visibility = state.limits.isEmpty || !state.isCounting ? .collapsed : .visible
        counting.visibility = state.isCounting && state.days.isEmpty ? .visible : .collapsed
        tokens.visibility = state.isCounting && !state.days.isEmpty ? .visible : .collapsed
        drawTokens()
        log.write("settings usage: counting \(state.isCounting), \(state.days.count) days, \(state.limits.count) accounts")
    }

    private func addChoices() {
        ranges.child = ChoiceSegments.make(named: L10n.string("Range"),
                                           options: TokenUsageRange.allCases.map { ($0.rawValue, $0.title) },
                                           selected: range.rawValue) { [weak self] value in
            guard let self, let option = TokenUsageRange(rawValue: value) else { return }
            self.range = option
            self.drawTokens()
        }
        groupings.child = ChoiceSegments.make(named: L10n.string("Group by"),
                                              options: TokenUsageGrouping.allCases.map { ($0.rawValue, $0.title) },
                                              selected: grouping.rawValue) { [weak self] value in
            guard let self, let option = TokenUsageGrouping(rawValue: value) else { return }
            self.grouping = option
            self.drawTokens()
        }
    }

    private func drawLimits(_ state: State) {
        limits.children.clear()
        limits.visibility = state.limits.isEmpty ? .collapsed : .visible
        guard !state.limits.isEmpty else { return }
        let checked = SettingsGroup.text(state.limitsCheckedAt.map {
            L10n.format("Updated %@", $0.formatted(.relative(presentation: .named)))
        } ?? "")
        limits.children.append(Self.heading(L10n.string("Plan limits"), trailing: checked))
        let now = Date(), rows = LimitRows(.page)
        for line in state.limits {
            rows.add(heading: Self.name(line.account, detail: line.harness.displayName, harness: line.harness, logoSize: 14,
                                        weight: 500))
            for metric in line.windows {
                let window = AccountLimitWindow(metric: metric)
                rows.add(window, value: window.remainingPercent.map { L10n.format("%.0f%% remaining", $0) } ?? "—",
                         runsOutAt: line.runsOutAt[metric.id], now: now)
            }
        }
        limits.children.append(rows.view)
    }

    private func drawTokens() {
        guard let state = shown, state.isCounting, !state.days.isEmpty else { return }
        let overview = source.overview()
        let amount = overview.amount(over: range)
        drawStats(amount)
        drawDays(state.days)
        drawKinds(amount)
        drawBreakdown(overview.rows(range, grouping))
    }

    private func drawStats(_ amount: TokenUsageAmount) {
        var values = [(L10n.string("Tokens"), TokenUsageFormat.tokens(amount.total)),
                      (L10n.string("API equivalent"), TokenUsageFormat.cost(amount.cost)),
                      (L10n.string("Requests"), TokenUsageFormat.tokens(Int64(amount.requests)))]
        if let share = amount.cacheReadShare { values.append((L10n.string("Read from cache"), TokenUsageFormat.percent(share))) }
        stats.fill(values.map { label, value in
            let stat = StackPanel()
            stat.spacing = 2
            stat.children.append(SettingsGroup.text(label))
            let number = ConversationStyle.steady(SettingsGroup.text(value))
            number.fontSize = 17
            number.fontWeight = UWP.FontWeight(weight: 600)
            number.foreground = WindowsTheme.text.brush
            stat.children.append(number)
            try? AutomationProperties.setName(stat, "\(label), \(value)")
            return stat
        })
    }

    private func drawDays(_ list: [TokenUsageDay]) {
        days.children.clear()
        let title = Self.caption(L10n.string("API equivalent by day"))
        title.margin = Thickness(left: 0, top: 0, right: 0, bottom: 4)
        days.children.append(title)
        let scale = TokenUsageDayScale(list)
        days.children.append(ConversationStyle.steady(SettingsGroup.text(scale.peakText)))
        let bars = Grid()
        bars.height = Self.dayBarHeight
        bars.borderBrush = WindowsTheme.separator.brush
        bars.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        bars.columnSpacing = Self.leastDayGap
        SidebarStyle.columns(bars, list.map { _ in SidebarStyle.star })
        bars.sizeChanged.addHandler { sender, _ in
            guard let bars = sender as? Grid else { return }
            let slot = bars.actualWidth / Double(max(bars.columnDefinitions.size, 1))
            bars.columnSpacing = max(Self.leastDayGap, (slot * 0.28).rounded())
        }
        for (index, day) in list.enumerated() {
            let slot = Border()
            slot.background = SidebarStyle.clear
            let bar = Border()
            bar.height = max(2, scale.share(day) * (Self.dayBarHeight - 1))
            bar.verticalAlignment = .bottom
            bar.cornerRadius = CornerRadius(topLeft: 3, topRight: 3, bottomRight: 0, bottomLeft: 0)
            bar.background = WindowsTheme.accent.brush
            bar.opacity = index >= list.count - range.days ? 1 : 0.28
            slot.child = bar
            try? ToolTipService.setToolTip(slot, day.line)
            try? Grid.setColumn(slot, Int32(index))
            bars.children.append(slot)
        }
        try? AutomationProperties.setName(bars, L10n.string("Daily usage") + ": "
            + list.suffix(range.days).map(\.line).joined(separator: "; "))
        days.children.append(bars)
        let ends = Grid()
        SidebarStyle.columns(ends, [SidebarStyle.star, SidebarStyle.auto])
        ends.children.append(SettingsGroup.text(
            list.first?.start.formatted(.dateTime.month(.abbreviated).day()) ?? ""))
        let today = SettingsGroup.text(L10n.string("Today"))
        try? Grid.setColumn(today, 1)
        ends.children.append(today)
        days.children.append(ends)
    }

    private func drawKinds(_ amount: TokenUsageAmount) {
        kinds.children.clear()
        kinds.children.append(Self.caption(L10n.string("By kind")))
        let total = Double(max(amount.total, 1)), cost = max(amount.cost ?? 0, 0.000_001)
        let shares = Grid()
        shares.columnSpacing = 12
        shares.rowSpacing = 8
        SidebarStyle.columns(shares, [SidebarStyle.auto, SidebarStyle.star])
        var lines = [(L10n.string("Tokens"), TokenUsageKind.allCases.map { Double($0.tokens(in: amount)) / total })]
        if amount.cost != nil {
            lines.append((L10n.string("API equivalent"), TokenUsageKind.allCases.map { (amount.kindCost[$0] ?? 0) / cost }))
        }
        for (row, line) in lines.enumerated() {
            Self.place(SettingsGroup.text(line.0), row: row, column: 0, in: shares)
            Self.place(Self.shareBar(line.1), row: row, column: 1, in: shares)
        }
        kinds.children.append(shares)

        let table = Grid()
        table.columnSpacing = 16
        table.rowSpacing = 4
        table.horizontalAlignment = .left
        SidebarStyle.columns(table, [SidebarStyle.star]
            + Array(repeating: SidebarStyle.auto, count: amount.cost == nil ? 2 : 4))
        for (row, kind) in TokenUsageKind.allCases.enumerated() {
            let mark = Border()
            mark.width = 9
            mark.height = 9
            mark.cornerRadius = ConversationStyle.corners(2)
            mark.background = Self.colors[kind]?.brush
            mark.verticalAlignment = .center
            Self.place(ConversationStyle.row([mark, Self.value(kind.title)], shortening: 1, spacing: 8),
                       row: row, column: 0, in: table)
            let tokens = kind.tokens(in: amount)
            var values = [Self.value(TokenUsageFormat.tokens(tokens)),
                          ConversationStyle.steady(SettingsGroup.text(TokenUsageFormat.percent(Double(tokens) / total)))]
            if amount.cost != nil {
                let part = amount.kindCost[kind] ?? 0
                values += [Self.value(TokenUsageFormat.cost(part)),
                           ConversationStyle.steady(SettingsGroup.text(TokenUsageFormat.percent(part / cost)))]
            }
            for (column, words) in values.enumerated() {
                words.horizontalAlignment = .right
                Self.place(words, row: row, column: column + 1, in: table)
            }
        }
        kinds.children.append(table)
    }

    private func drawBreakdown(_ rows: [TokenUsageRow]) {
        guard rows != shownRows || breakdown.children.size == 0 else { return }
        shownRows = rows
        breakdown.children.clear()
        let bars = TokenUsageBreakdownBars(rows)
        let table = Grid()
        table.columnSpacing = 12
        table.rowSpacing = 8
        SidebarStyle.columns(table, [SidebarStyle.star, SidebarStyle.pixels(Self.barWidth), SidebarStyle.auto, SidebarStyle.auto])
        table.sizeChanged.addHandler { sender, _ in
            guard let table = sender as? Grid, let bars = table.columnDefinitions.getAt(1) else { return }
            let width = table.actualWidth < Self.leastWidthWithBars ? 0 : Self.barWidth
            if bars.width.value != width { bars.width = SidebarStyle.pixels(width) }
        }
        for (index, row) in rows.prefix(showsAllRows ? rows.count : Self.shortList).enumerated() {
            Self.place(Self.name(row.title, detail: row.detail, harness: row.harness), row: index, column: 0, in: table)
            if let share = bars.share(row) {
                let bar = Border()
                bar.height = 5
                bar.width = max(2, Self.barWidth * share)
                bar.horizontalAlignment = .left
                bar.cornerRadius = ConversationStyle.corners(2.5)
                bar.background = WindowsTheme.accent.brush
                Self.place(bar, row: index, column: 1, in: table)
            }
            for (column, words) in [TokenUsageFormat.tokens(row.amount.total), TokenUsageFormat.cost(row.amount.cost)].enumerated() {
                let value = Self.value(words)
                value.horizontalAlignment = .right
                Self.place(value, row: index, column: column + 2, in: table)
            }
        }
        breakdown.children.append(table)
        guard rows.count > Self.shortList else { return }
        let title = showsAllRows ? L10n.string("Show less") : L10n.format("Show %lld more", rows.count - Self.shortList)
        let more = ConversationStyle.plainButton(SettingsGroup.text(title), name: title) { [weak self] in
            guard let self else { return }
            self.showsAllRows.toggle()
            self.shownRows = nil
            self.drawTokens()
        }
        more.horizontalAlignment = .left
        breakdown.children.append(more)
    }

    private static func name(_ words: String, detail: String?, harness: HarnessKind?, logoSize: Double = 13,
                             weight: UInt16 = 400) -> Grid {
        let logo = harness.flatMap { HarnessIcon.element(for: $0, size: logoSize) }
        logo?.verticalAlignment = .center
        let title = MiddleLabel(words, color: WindowsTheme.text, weight: weight).view
        title.maxWidth = 280
        let more = detail.map { SettingsGroup.text($0) }
        more?.textWrapping = .noWrap
        more?.textTrimming = .characterEllipsis
        more?.verticalAlignment = .center
        more?.maxWidth = 160
        let parts: [FrameworkElement?] = [logo, title, more]
        return ConversationStyle.row(parts.compactMap { $0 }, shortening: logo == nil ? 0 : 1, spacing: 8)
    }

    private static func shareBar(_ shares: [Double]) -> Grid {
        let bar = Grid()
        bar.height = 10
        bar.columnSpacing = 2
        bar.cornerRadius = ConversationStyle.corners(3)
        bar.verticalAlignment = .center
        let parts = zip(TokenUsageKind.allCases, shares).filter { $0.1 >= 0.001 }
        SidebarStyle.columns(bar, parts.map { GridLength(value: $0.1, gridUnitType: .star) })
        for (index, part) in parts.enumerated() {
            let fill = Border()
            fill.minWidth = 2
            fill.background = colors[part.0]?.brush
            try? Grid.setColumn(fill, Int32(index))
            bar.children.append(fill)
        }
        return bar
    }

    private static let colors = Dictionary(uniqueKeysWithValues: TokenUsageKind.allCases.map { ($0, color($0)) })

    private static func color(_ kind: TokenUsageKind) -> ThemeColor {
        func made(_ hex: Int) -> UWP.Color {
            UWP.Color(a: 255, r: UInt8(hex >> 16 & 0xFF), g: UInt8(hex >> 8 & 0xFF), b: UInt8(hex & 0xFF))
        }
        return ThemeColor(light: made(kind.color(dark: false)), dark: made(kind.color(dark: true)))
    }

    private static func heading(_ words: String, trailing: FrameworkElement, isCaption: Bool = false) -> Grid {
        let row = Grid()
        row.columnSpacing = 12
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        let title = isCaption ? caption(words) : SettingsGroup.groupTitle(words, isFirst: true)
        title.margin = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        title.verticalAlignment = .center
        row.children.append(title)
        trailing.verticalAlignment = .center
        try? Grid.setColumn(trailing, 1)
        row.children.append(trailing)
        SettingsGroup.wrapControl(of: row)
        return row
    }

    private static func caption(_ words: String) -> TextBlock {
        let block = SettingsGroup.text(words)
        block.fontWeight = UWP.FontWeight(weight: 500)
        return block
    }

    private static func value(_ words: String) -> TextBlock {
        let block = SettingsGroup.text(words)
        block.foreground = WindowsTheme.text.brush
        block.textWrapping = .noWrap
        return ConversationStyle.steady(block)
    }

    private static func place(_ element: UIElement, row: Int, column: Int, in grid: Grid) {
        while grid.rowDefinitions.size <= UInt32(row) {
            let height = RowDefinition()
            height.height = SidebarStyle.auto
            grid.rowDefinitions.append(height)
        }
        guard let element = element as? FrameworkElement else { return }
        element.verticalAlignment = .center
        try? Grid.setRow(element, Int32(row))
        try? Grid.setColumn(element, Int32(column))
        grid.children.append(element)
    }
}
