import Foundation
import UWP
import WinUI
import YardletRemote

@MainActor
struct LimitLook {
    var size = AccountListStyle.detailSize
    var rowSpacing: Double = 4
    var columnSpacing: Double = 10
    var isWhole = false
    var dropsBar = false
    var resetTime: @MainActor (Date) -> String = { ProviderNoticeText.resetTime($0) }

    static let row = LimitLook()
    static let page = LimitLook(size: SettingsStyle.detailFontSize, rowSpacing: 8, columnSpacing: 12, isWhole: true)
    static let card = LimitLook(size: SettingsStyle.detailFontSize, rowSpacing: 8, isWhole: true) {
        $0.formatted(date: .abbreviated, time: .shortened)
    }
    static let notice = LimitLook(size: SettingsStyle.detailFontSize, isWhole: true, dropsBar: true)
}

@MainActor
final class LimitRows {
    let view = Grid()
    private static let leastBar: Double = 56
    private static let leastValue: Double = 90
    private static let leastValueAlone: Double = 60
    private static let shortName: Double = 6
    private let look: LimitLook
    private var count: Int32 = 0

    init(_ look: LimitLook = .row) {
        self.look = look
        view.columnSpacing = look.columnSpacing
        view.rowSpacing = look.rowSpacing
        SidebarStyle.columns(view, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto]
            + (look.isWhole ? [] : [SidebarStyle.auto]))
        guard look.isWhole, !look.dropsBar else { return }
        view.sizeChanged.addHandler { sender, _ in
            if let grid = sender as? Grid { Self.fit(grid, in: grid.actualWidth) }
        }
    }

    func add(heading: FrameworkElement) {
        if count > 0 { heading.margin = Thickness(left: 0, top: look.rowSpacing, right: 0, bottom: 0) }
        addRow()
        try? Grid.setColumnSpan(heading, 3)
        place(heading, 0)
    }

    func add(_ window: AccountLimitWindow, value: String, runsOutAt: Date? = nil, now: Date = Date()) {
        addRow()
        let tint = window.isLow ? ComposerParts.orange : WindowsTheme.text
        let name = words(window.name, WindowsTheme.secondaryText)
        if !look.isWhole { name.maxWidth = look.size * Self.shortName }
        place(name, 0)
        if let fraction = window.remainingFraction {
            let level = LimitBar.make(fraction, tint: tint)
            level.minWidth = Self.leastBar
            place(level, 1)
        }
        let paced = runsOutAt.map {
            L10n.format("runs out in %@ at this pace", TokenUsageFormat.duration($0.timeIntervalSince(now)))
        }
        let note = paced ?? window.resetsAt.map { L10n.format("Resets %@", look.resetTime($0)) }
        let noteColor = paced == nil ? WindowsTheme.secondaryText : ComposerParts.orange
        let text = words(look.isWhole ? "" : value, tint)
        place(text, 2)
        var last = text
        if look.isWhole {
            text.textWrapping = .wrap
            text.textTrimming = .none
            text.maxLines = 0
            WholeWords.fill(text, with: [AccountEntryView.run(value, tint)]
                + (note.map { [AccountEntryView.run(" " + $0, noteColor)] } ?? []))
        } else if let note {
            last = words(note, noteColor)
            place(last, 3)
        }
        if let runsOutAt { HoverHint.show(AccountLimits.pace(window, runsOutAt: runsOutAt), on: last) }
    }

    private func addRow() {
        let height = RowDefinition()
        height.height = SidebarStyle.auto
        view.rowDefinitions.append(height)
        count += 1
    }

    private func place(_ element: FrameworkElement, _ column: Int32) {
        element.verticalAlignment = look.dropsBar ? .top : .center
        try? Grid.setColumn(element, column)
        try? Grid.setRow(element, count - 1)
        view.children.append(element)
    }

    private func words(_ text: String, _ color: ThemeColor) -> TextBlock {
        ConversationStyle.steady(SidebarStyle.label(text, size: look.size, color: color))
    }

    static func fit(_ grid: Grid, in width: Double, dropsBar: Bool = false) {
        let parts = (0..<grid.children.size).compactMap { grid.children.getAt($0) as? FrameworkElement }
        let texts = parts.compactMap { $0 as? TextBlock }
        let names = texts.filter { (try? Grid.getColumn($0)) == 0 }
        let values = texts.filter { (try? Grid.getColumn($0)) == 2 }
        var room = width - leastBar - 2 * grid.columnSpacing
        var widest = 0.0
        for name in names {
            name.maxWidth = .infinity
            try? name.measure(.init(width: .infinity, height: .infinity))
            widest = max(widest, Double(name.desiredSize.width).rounded(.up))
        }
        let hasBar = !dropsBar || room - widest >= leastValue
        let least = hasBar ? leastValue : leastValueAlone
        if !hasBar { room += leastBar }
        for bar in parts where (try? Grid.getColumn(bar)) == 1 { bar.visibility = hasBar ? .visible : .collapsed }
        widest = min(widest, max(0, room - least))
        for name in names { name.maxWidth = widest }
        for value in values { value.maxWidth = max(least, room - widest) }
    }
}

@MainActor
enum AccountLimits {
    private static let width: Double = 420

    static func checked(_ date: Date) -> String {
        L10n.format("Last checked: %@", date.formatted(date: .abbreviated, time: .shortened))
    }

    static func view(title: String, block: AccountUsageBlock) -> StackPanel {
        let column = StackPanel()
        column.width = width
        column.spacing = 14
        let heading = SettingsGroup.text(L10n.string("Account limits"), isTitle: true)
        heading.fontWeight = UWP.FontWeight(weight: 600)
        column.children.append(heading)
        let name = SettingsGroup.text(title, selectable: true)
        column.children.append(name)
        let scroller = ScrollViewer()
        scroller.content = bars(block.metrics.map { (AccountLimitWindow(metric: $0), $0.shownDetail) }, look: .card)
        scroller.maxHeight = 390
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        column.children.append(scroller)
        if let checkedAt = block.checkedAt { column.children.append(SettingsGroup.text(checked(checkedAt))) }
        return column
    }

    static func total(_ metric: AccountUsageMetric) -> UIElement {
        let names = Grid()
        names.columnSpacing = 8
        SidebarStyle.columns(names, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let size = SettingsStyle.detailFontSize
        let parts = [SidebarStyle.label(metric.label, size: size, color: WindowsTheme.text),
                     SidebarStyle.label(metric.evidence.displayName, size: size, color: WindowsTheme.tertiaryText),
                     SidebarStyle.label(metric.shownDetail, size: size)]
        for (column, part) in parts.enumerated() {
            try? Grid.setColumn(part, Int32(column))
            names.children.append(part)
        }
        let row = StackPanel()
        row.spacing = 4
        row.children.append(names)
        if let remaining = metric.remaining {
            row.children.append(LimitBar.make(remaining.fraction,
                                              tint: remaining.isLow ? ComposerParts.orange : WindowsTheme.accent))
            if let date = metric.resetsAt {
                let line = SettingsGroup.text(L10n.format("Resets %@", date.formatted(date: .abbreviated, time: .shortened)))
                line.fontSize = AccountListStyle.detailSize
                row.children.append(line)
            }
        }
        try? AutomationProperties.setName(row, metric.label + ", " + AccountUsageAccessibilityProjection.value(for: metric))
        return row
    }

    static func bars(_ metrics: [AccountUsageMetric], look: LimitLook = .row) -> Grid {
        bars(metrics.map { metric in
            let window = AccountLimitWindow(metric: metric)
            return (window, metric.remaining == nil && !metric.detail.isEmpty ? metric.detail : window.remainingText)
        }, look: look)
    }

    static func bars(_ windows: [(window: AccountLimitWindow, value: String)], look: LimitLook = .row) -> Grid {
        let rows = LimitRows(look)
        for entry in windows { rows.add(entry.window, value: entry.value) }
        return rows.view
    }

    static func notice(_ windows: [AccountLimitWindow]) -> Grid {
        let rows = bars(windows.map { ($0, $0.remainingText) }, look: .notice)
        rows.horizontalAlignment = .left
        let room = Grid()
        room.children.append(rows)
        room.sizeChanged.addHandler { _, args in
            if let width = args?.newSize.width { LimitRows.fit(rows, in: Double(width), dropsBar: true) }
        }
        return room
    }

    static func pace(_ window: AccountLimitWindow, runsOutAt: Date?) -> String {
        [runsOutAt.map { L10n.format("At the last hour's pace this limit runs out %@.", ProviderNoticeText.resetTime($0)) },
         window.resetsAt.map { L10n.format("Resets %@", ProviderNoticeText.resetTime($0)) }]
            .compactMap { $0 }.joined(separator: "\n")
    }
}
