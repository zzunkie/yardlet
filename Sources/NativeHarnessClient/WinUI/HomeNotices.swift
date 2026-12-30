import Foundation
import UWP
import WinUI

@MainActor
final class HomeNotices {
    let view = StackPanel()
    var onAction: (NewTaskHomeAction) -> Void = { _ in }

    private let line = Grid()
    private let words = ComposerParts.label("", size: 12, weight: 400)
    private let rows = StackPanel()
    private let log: QAEventLog
    private var shown = Shown()

    struct Shown: Equatable {
        var notices: [NewTaskHomeNotice] = []
        var folderRows: [NewTaskFolderRow] = []

        var isEmpty: Bool { notices.isEmpty && folderRows.isEmpty }
    }

    init(log: QAEventLog) {
        self.log = log
        view.spacing = 10
        view.margin = Thickness(left: 0, top: 0, right: 0, bottom: 10)
        view.visibility = .collapsed
        line.columnSpacing = HomeRows.markSpacing
        line.margin = Thickness(left: HomeRows.padding, top: 0, right: HomeRows.padding, bottom: 0)
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star])
        line.children.append(HomeRows.mark(HomeRows.smallGlyph(ComposerParts.Glyph.warning, color: ComposerParts.orange)))
        try? Grid.setColumn(words, 1)
        line.children.append(words)
        view.children.append(line)
        rows.spacing = 1
        view.children.append(rows)
    }

    var firstRow: WinUI.Control? { ListKeys.firstControl(in: rows) }

    func show(_ reading: Shown) {
        guard reading != shown else { return }
        let old = shown
        shown = reading
        view.visibility = reading.isEmpty ? .collapsed : .visible
        if reading.notices != old.notices {
            let texts = reading.notices.map(\.text)
            words.text = texts.joined(separator: " · ")
            line.visibility = texts.isEmpty ? .collapsed : .visible
            try? ToolTipService.setToolTip(line, texts.joined(separator: "\n"))
            if !texts.isEmpty { log.write("home notices: \(QAEventLog.masked(words.text))") }
        }
        if reading.folderRows != old.folderRows {
            let held = KeptKeyboard(in: rows)
            rows.children.clear()
            for row in reading.folderRows { rows.children.append(folderRow(row)) }
            rows.visibility = reading.folderRows.isEmpty ? .collapsed : .visible
            held?.restore(in: rows)
        }
    }

    private static func mark(_ row: NewTaskFolderRow) -> (glyph: String, color: ThemeColor) {
        switch row {
        case let .waiting(_, kind): ("\u{E7C9}", kind == .approval ? SidebarStyle.green : SidebarStyle.orange)
        case .runningHere: (ComposerParts.Glyph.warning, SidebarStyle.orange)
        case .failingChecks: (HomeRows.Glyph.checksFailed, SidebarStyle.red)
        case .continueBranch: (ComposerParts.Glyph.edit, WindowsTheme.secondaryText)
        case .resume: (HomeRows.Glyph.reply, WindowsTheme.secondaryText)
        }
    }

    private func folderRow(_ row: NewTaskFolderRow) -> FrameworkElement {
        let button = HomeRows.button()
        let mark = Self.mark(row)
        let content = Grid()
        content.columnSpacing = HomeRows.markSpacing
        SidebarStyle.columns(content, [SidebarStyle.star, SidebarStyle.auto])
        content.children.append(HomeRows.line(
            leading: [HomeRows.mark(HomeRows.smallGlyph(mark.glyph, color: mark.color))],
            title: MiddleLabel(row.title, color: WindowsTheme.text, weight: 400, offersWhole: false).view,
            place: row.detail.map { ComposerParts.label($0, size: 12, weight: 400) }, trailing: Grid()))
        let chevron = HomeRows.chevron()
        HomeRows.reveal(chevron, in: button)
        try? Grid.setColumn(chevron, 1)
        content.children.append(chevron)
        button.content = content
        let name = [row.title, row.detail].compactMap { $0 }.joined(separator: ", ")
        try? AutomationProperties.setName(button, name)
        try? ToolTipService.setToolTip(button, name)
        let action = row.action
        button.click.addHandler { [weak self] _, _ in self?.onAction(action) }
        return button
    }
}

@MainActor
final class HomeUsageBand {
    let view = StackPanel()
    private let header = HomeRows.button()
    private let summary = ConversationStyle.steady(ComposerParts.label("", size: 12, weight: 400))
    private let details = Grid()
    private var bars: FrameworkElement?, limits: FrameworkElement?
    private var onOpen: () -> Void = {}
    private var shown: Shown?

    struct Shown: Equatable {
        var today: String
        var days: [TokenUsageDay]
        var limits: [TokenUsageClosestLimit]
        var columns: Int
        var minute: Int
    }

    init() {
        view.spacing = 4
        view.visibility = .collapsed
        view.margin = Thickness(left: 0, top: 0, right: 0, bottom: 22)
        let row = Grid()
        row.columnSpacing = 8
        SidebarStyle.columns(row, [SidebarStyle.sign(16, size: 10.5), SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let title = ComposerParts.label(L10n.string("Usage"), size: 14, color: WindowsTheme.text, weight: 600)
        let chevron = ComposerParts.glyph(HomeRows.Glyph.chevron, size: 10, color: WindowsTheme.tertiaryText)
        for (index, element) in [HomeRows.smallGlyph("\u{E9D9}"), title, summary, chevron].enumerated() {
            try? Grid.setColumn(element, Int32(index))
            row.children.append(element)
        }
        header.content = row
        try? AutomationProperties.setHeadingLevel(header, .level2)
        try? ToolTipService.setToolTip(header, L10n.string("Open Settings › Usage"))
        header.click.addHandler { [weak self] _, _ in self?.onOpen() }
        view.children.append(header)
        details.margin = Thickness(left: 34, top: 2, right: 12, bottom: 0)
        view.children.append(details)
    }

    static func read(_ activity: NewTaskHomeActivity, columns: Int) -> Shown? {
        guard let overview = activity.usage?() else { return nil }
        return Shown(
            today: overview.days.isEmpty ? L10n.string("Counting this computer's transcripts…") : TokenUsageFormat.today(overview.today),
            days: Array(overview.days.suffix(14)), limits: TokenUsageClosestLimit.closest(overview.limits, limit: 3),
            columns: columns, minute: Int(activity.now.timeIntervalSince1970 / 60))
    }

    func show(_ reading: Shown?, open: @escaping () -> Void) {
        onOpen = open
        guard reading != shown else { return }
        let before = shown
        shown = reading
        view.visibility = reading == nil ? .collapsed : .visible
        guard let reading else { return }
        summary.text = reading.today
        try? AutomationProperties.setName(header, L10n.string("Usage") + ", " + reading.today)
        details.children.clear()
        details.columnDefinitions.clear()
        details.rowDefinitions.clear()
        if before?.days != reading.days { bars = reading.days.isEmpty ? nil : Self.bars(reading.days) }
        if before?.limits != reading.limits || before?.minute != reading.minute {
            limits = reading.limits.isEmpty ? nil : Self.limits(reading.limits, now: Date())
        }
        let isWide = reading.columns > 1
        if isWide {
            SidebarStyle.columns(details, [SidebarStyle.pixels(reading.columns > 2 ? 360 : 260), SidebarStyle.star])
            details.columnDefinitions.getAt(1)?.maxWidth = 560
        } else {
            for _ in 0..<2 {
                let row = RowDefinition()
                row.height = SidebarStyle.auto
                details.rowDefinitions.append(row)
            }
        }
        details.columnSpacing = isWide ? Double(NewTaskHomeLayout.columnSpacing) : 0
        details.rowSpacing = isWide || bars == nil || limits == nil ? 0 : 12
        if let bars { details.children.append(bars) }
        if let limits {
            if isWide { try? Grid.setColumn(limits, 1) } else { try? Grid.setRow(limits, 1) }
            details.children.append(limits)
        }
    }

    private static func bars(_ days: [TokenUsageDay]) -> FrameworkElement {
        let column = StackPanel()
        column.spacing = 4
        let scale = TokenUsageDayScale(days)
        let bars = Grid()
        bars.height = 34
        bars.borderBrush = WindowsTheme.separator.brush
        bars.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        SidebarStyle.columns(bars, days.map { _ in SidebarStyle.star })
        for (index, day) in days.enumerated() {
            let slot = Border()
            slot.background = SidebarStyle.clear
            let bar = Border()
            bar.height = max(2, scale.share(day) * 33)
            bar.verticalAlignment = .bottom
            bar.cornerRadius = CornerRadius(topLeft: 3, topRight: 3, bottomRight: 0, bottomLeft: 0)
            bar.background = WindowsTheme.accent.brush
            bar.opacity = index == days.count - 1 ? 1 : 0.28
            slot.child = bar
            try? ToolTipService.setToolTip(slot, day.line)
            try? Grid.setColumn(slot, Int32(index))
            bars.children.append(slot)
        }
        let count = Double(days.count)
        bars.sizeChanged.addHandler { sender, change in
            guard let bars = sender as? Grid, let width = change.map({ Double($0.newSize.width) }), width > 0 else { return }
            let gap = max(2, (width / count * 0.28).rounded())
            if bars.columnSpacing != gap { bars.columnSpacing = gap }
        }
        try? AutomationProperties.setName(bars, L10n.string("Daily usage") + ": " + (days.last?.line ?? ""))
        column.children.append(bars)
        let ends = Grid()
        SidebarStyle.columns(ends, [SidebarStyle.star, SidebarStyle.auto])
        ends.children.append(ComposerParts.label(L10n.string("Last 14 days, API equivalent"), size: 12, weight: 400))
        let today = ComposerParts.label(L10n.string("Today"), size: 12, weight: 400)
        try? Grid.setColumn(today, 1)
        ends.children.append(today)
        column.children.append(ends)
        return column
    }

    private static func limits(_ limits: [TokenUsageClosestLimit], now: Date) -> FrameworkElement {
        let grid = Grid()
        grid.columnSpacing = 12
        grid.rowSpacing = 8
        grid.verticalAlignment = .top
        SidebarStyle.columns(grid, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let shortestBar: Double = 56
        var addresses: [TextBlock] = [], labels: [TextBlock] = [], values: [TextBlock] = []
        for (index, limit) in limits.enumerated() {
            let height = RowDefinition()
            height.height = SidebarStyle.auto
            grid.rowDefinitions.append(height)
            let window = AccountLimitWindow(metric: limit.metric)
            let isSpent = (window.remainingPercent ?? 100) <= 10
            func place(_ element: FrameworkElement, _ column: Int32) {
                element.verticalAlignment = .center
                try? Grid.setColumn(element, column)
                try? Grid.setRow(element, Int32(index))
                grid.children.append(element)
            }
            let address = ComposerParts.label(limit.line.address, size: 12, weight: 400)
            address.maxWidth = 260
            let label = ComposerParts.label(" · " + limit.metric.label, size: 12, weight: 400)
            let name = ConversationStyle.row([address, label], spacing: 0)
            try? ToolTipService.setToolTip(name, limit.name)
            place(ConversationStyle.row([HarnessIcon.element(for: limit.line.harness, size: 12), name].compactMap { $0 }, spacing: 4), 0)
            addresses.append(address)
            labels.append(label)
            if let percent = window.remainingPercent {
                let level = LimitBar.make(percent / 100, tint: isSpent ? ComposerParts.orange : WindowsTheme.text)
                level.minWidth = shortestBar
                place(level, 1)
            }
            let value = ComposerParts.label("", size: 12, weight: 400)
            value.inlines.append(AccountEntryView.run(window.remainingPercent.map { L10n.format("%.0f%% remaining", $0) } ?? "—",
                                                      isSpent ? ComposerParts.orange : WindowsTheme.text))
            if let runsOut = limit.runsOutAt {
                let left = TokenUsageFormat.duration(runsOut.timeIntervalSince(now))
                value.inlines.append(AccountEntryView.run(" · " + L10n.format("runs out in %@", left), ComposerParts.orange))
            }
            let times = AccountLimits.pace(window, runsOutAt: limit.runsOutAt)
            if !times.isEmpty { try? ToolTipService.setToolTip(value, times) }
            place(value, 2)
            values.append(value)
        }
        let holder = StackPanel()
        holder.verticalAlignment = .top
        holder.children.append(grid)
        holder.sizeChanged.addHandler { [addresses, labels, values] _, change in
            guard let width = change.map({ Double($0.newSize.width) }), width > 0 else { return }
            func widest(_ words: [TextBlock]) -> Double { words.map(\.actualWidth).max() ?? 0 }
            let room = max(60, width - 2 * 12 - shortestBar - 16 - widest(labels) - widest(values))
            for address in addresses where abs(address.maxWidth - room) > 1 { address.maxWidth = room }
        }
        return holder
    }
}
