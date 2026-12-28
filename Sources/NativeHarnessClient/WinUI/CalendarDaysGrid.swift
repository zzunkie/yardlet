import Foundation
import UWP
import WinUI

@MainActor
final class CalendarDaysGrid {
    enum Choice: Equatable {
        case event(CalendarEventKey)
        case schedule(UUID)
        case day(Date)
    }

    struct Item: Equatable {
        var id: String
        var block: CalendarBlock.State
        var choice: Choice
        var place: CalendarDayItem?
    }

    struct Day: Equatable {
        var date: Date
        var weekday: String
        var number: String
        var name: String
        var isToday: Bool
        var isWeekend: Bool
        var accent: ThemeRGB
        var isDark: Bool
        var allDay: [Item]
        var more: Int
        var items: [Item]
    }

    struct State: Equatable {
        var days: [Day]
        var hours: [String]
        var rows: Int
        var firstHour: Int
        var now: Double?
        var isRead = true
        var scale = 1.0
    }

    static let gutter: Double = 60
    static let perHour: Double = 46
    static let hourNameRoom: Double = 10
    static let shortest: Double = 18
    static let narrowDay: Double = 44
    static let lineHeight: Double = 20
    static let nameHeight: Double = 40

    let view = Grid()
    private let choose: @MainActor (Choice) -> Void
    private let names = Grid()
    private let allDay = Grid()
    private let scroller = ScrollViewer()
    private let hours = Grid()
    private let nowLine = Grid()
    private var hourNames: [TextBlock] = []
    private var columns: [CalendarDayColumn] = []
    private var drawn: State?
    private var pendingHour: Int?
    private var placedOffset: Double?
    private var hasPlacedHour = false
    private var scale = 1.0

    init(choose: @escaping @MainActor (Choice) -> Void) {
        self.choose = choose
        MailParts.rows(view, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star])
        names.minHeight = Self.nameHeight
        let line = Border()
        line.height = 1
        line.background = WindowsTheme.strongSeparator.brush
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.content = hours
        for (index, part) in ([names, allDay, line, scroller] as [FrameworkElement]).enumerated() {
            try? Grid.setRow(part, Int32(index))
            view.children.append(part)
        }
        ListKeys.moveToNearest(in: view)
        scroller.sizeChanged.addHandler { [weak self] _, _ in self?.placeFirstHour() }
        makeNowLine()
    }

    func show(_ state: State) {
        guard state != drawn else { return }
        let before = scale, offset = scroller.verticalOffset
        scale = state.scale
        if state.days.count != columns.count || scale != before { make(state.days.count) }
        if state.hours != drawn?.hours {
            for (block, words) in zip(hourNames, state.hours) { block.text = words }
        }
        showAllDay(rows: state.rows)
        if scale != before { keepHour(offset * scale / before) }
        for (column, day) in zip(columns, state.days) { column.show(day) }
        if let now = state.now, let index = state.days.firstIndex(where: \.isToday) {
            try? Grid.setColumn(nowLine, Int32(index + 1))
            nowLine.margin = Thickness(left: -3.5, top: now * perHour - 3.5, right: 0, bottom: 0)
            nowLine.visibility = .visible
        } else {
            nowLine.visibility = .collapsed
        }
        drawn = state
        guard !hasPlacedHour else { return }
        hasPlacedHour = state.isRead || wasScrolled
        guard !wasScrolled else { return }
        pendingHour = state.firstHour
        placeFirstHour()
    }

    func focus(_ event: CalendarEventKey) -> Bool {
        let id = DeskTodayItem.eventID(event)
        return columns.contains { $0.focus(id) }
    }

    private var perHour: Double { Self.perHour * scale }

    private func keepHour(_ offset: Double) {
        guard hasPlacedHour, offset > 0 else { return }
        try? view.updateLayout()
        placedOffset = placedOffset.map { _ in min(offset, scroller.scrollableHeight) }
        _ = try? scroller.changeView(nil, min(offset, scroller.scrollableHeight), nil, true)
    }

    private func showAllDay(rows: Int) {
        let height = max(26 * scale, Double(rows) * (Self.lineHeight * scale + 2) + 6)
        let before = allDay.height, offset = scroller.verticalOffset
        guard height != before else { return }
        allDay.height = height
        guard hasPlacedHour, offset > 0 else { return }
        try? view.updateLayout()
        _ = try? scroller.changeView(nil, min(max(0, offset + height - before), scroller.scrollableHeight), nil, true)
    }

    private var wasScrolled: Bool {
        guard let placedOffset else { return false }
        return scroller.verticalOffset > 1 && abs(scroller.verticalOffset - placedOffset) > 1
    }

    private func placeFirstHour() {
        guard let hour = pendingHour, scroller.actualHeight > 0 else { return }
        try? view.updateLayout()
        guard scroller.scrollableHeight > 0 else { return }
        pendingHour = nil
        let offset = min(Double(hour) * perHour, scroller.scrollableHeight)
        placedOffset = offset
        _ = try? scroller.changeView(nil, offset, nil, true)
    }

    private func makeNowLine() {
        nowLine.height = 7
        nowLine.verticalAlignment = .top
        nowLine.isHitTestVisible = false
        let line = Border()
        line.height = 1.5
        line.verticalAlignment = .center
        line.margin = Thickness(left: 3.5, top: 0, right: 0, bottom: 0)
        line.background = CalendarParts.nowLine.brush
        let dot = Ellipse()
        dot.width = 7
        dot.height = 7
        dot.horizontalAlignment = .left
        dot.fill = CalendarParts.nowLine.brush
        nowLine.children.append(line)
        nowLine.children.append(dot)
        try? AutomationProperties.setAccessibilityView(nowLine, .raw)
    }

    private func make(_ count: Int) {
        hours.margin = Thickness(left: 0, top: Self.hourNameRoom * scale, right: 0, bottom: 0)
        hours.height = perHour * 24
        for grid in [names, allDay, hours] {
            grid.children.clear()
            grid.columnDefinitions.clear()
            SidebarStyle.columns(grid, [SidebarStyle.pixels(Self.gutter * scale)] + Array(repeating: SidebarStyle.star, count: count))
        }
        let words = SidebarStyle.label(L10n.string("All day"), size: 10.5, color: WindowsTheme.tertiaryText)
        words.horizontalAlignment = .right
        words.verticalAlignment = .top
        words.margin = Thickness(left: 0, top: 6, right: 8, bottom: 0)
        allDay.children.append(words)
        columns = (0..<count).map { _ in CalendarDayColumn(scale: scale, choose: choose) }
        for (index, column) in columns.enumerated() {
            let parts: [(Grid, FrameworkElement)] = [(names, column.name), (allDay, column.allDay), (hours, column.shade)]
            for (grid, part) in parts {
                try? Grid.setColumn(part, Int32(index + 1))
                grid.children.append(part)
            }
        }
        makeHours(count)
        for (index, column) in columns.enumerated() {
            try? Grid.setColumn(column.hours, Int32(index + 1))
            hours.children.append(column.hours)
        }
        hours.children.append(nowLine)
    }

    private func makeHours(_ count: Int) {
        hourNames = []
        for hour in 0..<24 {
            let top = Double(hour) * perHour
            let line = Border()
            line.height = 1
            line.verticalAlignment = .top
            line.margin = Thickness(left: 0, top: top, right: 0, bottom: 0)
            line.background = WindowsTheme.separator.brush
            line.isHitTestVisible = false
            try? Grid.setColumn(line, 1)
            try? Grid.setColumnSpan(line, Int32(count))
            hours.children.append(line)
            let words = ConversationStyle.steady(SidebarStyle.label("", size: 11))
            words.horizontalAlignment = .right
            words.verticalAlignment = .top
            words.margin = Thickness(left: 0, top: top - 7 * scale, right: 8, bottom: 0)
            words.visibility = hour == 0 ? .collapsed : .visible
            try? AutomationProperties.setAccessibilityView(words, .raw)
            hourNames.append(words)
            hours.children.append(words)
        }
        if let state = drawn { for (block, words) in zip(hourNames, state.hours) { block.text = words } }
        let end = Border()
        end.width = 1
        end.horizontalAlignment = .right
        end.background = WindowsTheme.separator.brush
        try? Grid.setColumn(end, Int32(count))
        hours.children.append(end)
    }
}

@MainActor
final class CalendarDayColumn {
    let name = StackPanel()
    let allDay = Border()
    let shade = Border()
    let hours = Grid()
    private let scale: Double
    private let choose: @MainActor (CalendarDaysGrid.Choice) -> Void
    private let weekday = SidebarStyle.label("", size: 12)
    private let number = ConversationStyle.steady(SidebarStyle.label("", size: 15))
    private let circle = Border()
    private let allDayList = StackPanel()
    private let more = SidebarStyle.label("", size: 11)
    private var allDayParts: [UIElement] = []
    private var allDayBlocks: [String: CalendarBlock] = [:]
    private var blocks: [String: CalendarBlock] = [:]
    private var drawn: CalendarDaysGrid.Day?

    init(scale: Double, choose: @escaping @MainActor (CalendarDaysGrid.Choice) -> Void) {
        self.scale = scale
        self.choose = choose
        name.orientation = .horizontal
        name.spacing = 5
        name.horizontalAlignment = .center
        name.verticalAlignment = .center
        number.horizontalAlignment = .center
        circle.child = number
        circle.cornerRadius = ConversationStyle.corners(12 * scale)
        circle.height = 24 * scale
        name.children.append(weekday)
        name.children.append(circle)
        try? AutomationProperties.setHeadingLevel(weekday, .level3)
        try? AutomationProperties.setAccessibilityView(number, .raw)
        allDay.borderBrush = WindowsTheme.separator.brush
        allDay.borderThickness = Thickness(left: 1, top: 0, right: 0, bottom: 0)
        allDay.padding = Thickness(left: 2, top: 3, right: 2, bottom: 3)
        allDayList.spacing = 2
        allDayList.tabFocusNavigation = .local
        allDay.child = allDayList
        more.height = CalendarDaysGrid.lineHeight * scale
        more.margin = Thickness(left: 6, top: 0, right: 0, bottom: 0)
        shade.borderBrush = WindowsTheme.separator.brush
        shade.borderThickness = Thickness(left: 1, top: 0, right: 0, bottom: 0)
        shade.isHitTestVisible = false
        hours.tabFocusNavigation = .local
        hours.sizeChanged.addHandler { [weak self] _, _ in self?.place() }
    }

    func show(_ day: CalendarDaysGrid.Day) {
        guard day != drawn else { return }
        weekday.text = day.weekday
        weekday.foreground = (day.isToday ? WindowsTheme.accentText : WindowsTheme.secondaryText).brush
        weekday.fontWeight = UWP.FontWeight(weight: day.isToday ? 600 : 500)
        try? AutomationProperties.setName(weekday, day.name)
        number.text = day.number
        number.fontSize = day.isToday ? 13.5 : 15
        number.fontWeight = UWP.FontWeight(weight: day.isToday ? 600 : 500)
        let ink = day.isToday ? WindowsTheme.onAccent : day.isWeekend ? WindowsTheme.secondaryText : WindowsTheme.text
        number.foreground = ink.brush
        circle.minWidth = day.isToday ? 24 * scale : 0
        circle.background = day.isToday ? WindowsTheme.accent.brush : ComposerParts.clear
        shade.background = day.isToday ? CalendarParts.brush(day.accent, day.isDark ? 0.065 : 0.04)
            : day.isWeekend ? WindowsTheme.subtleFill.brush : ComposerParts.clear
        drawn = day
        showAllDay(day)
        showItems(day)
    }

    func focus(_ id: String) -> Bool {
        guard let block = blocks[id] ?? allDayBlocks[id] else { return false }
        return (try? block.view.focus(.programmatic)) == true
    }

    private func block(_ item: CalendarDaysGrid.Item, among kept: inout [String: CalendarBlock],
                       next: inout [String: CalendarBlock]) -> CalendarBlock? {
        guard next[item.id] == nil else { return nil }
        let block = kept.removeValue(forKey: item.id) ?? CalendarBlock(kind: item.block.kind, scale: scale)
        block.onChoose = { [choose] in choose(item.choice) }
        block.show(item.block)
        next[item.id] = block
        return block
    }

    private func showAllDay(_ day: CalendarDaysGrid.Day) {
        var kept = allDayBlocks, next: [String: CalendarBlock] = [:]
        var parts: [UIElement] = []
        for item in day.allDay {
            if item.block.kind == .recurring, day.more > 0 { parts.append(more) }
            if let block = block(item, among: &kept, next: &next) { parts.append(block.view) }
        }
        if day.more > 0, !parts.contains(where: { $0 === more }) { parts.append(more) }
        more.text = L10n.format("%lld more", day.more)
        allDayList.keepChildren(parts, shown: allDayParts)
        allDayParts = parts
        allDayBlocks = next
    }

    private func showItems(_ day: CalendarDaysGrid.Day) {
        var kept = blocks, next: [String: CalendarBlock] = [:]
        for (index, item) in day.items.enumerated() {
            let isNew = kept[item.id] == nil
            guard let block = block(item, among: &kept, next: &next) else { continue }
            block.view.tabIndex = Int32(index)
            if isNew {
                block.view.horizontalAlignment = .left
                block.view.verticalAlignment = .top
                hours.children.append(block.view)
            }
        }
        for old in kept.values {
            var index: UInt32 = 0
            if hours.children.indexOf(old.view, &index) { hours.children.removeAt(index) }
        }
        blocks = next
        place()
    }

    private func place() {
        guard let day = drawn, hours.actualWidth > 0 else { return }
        let isNarrow = hours.actualWidth < CalendarDaysGrid.narrowDay * scale
        name.orientation = isNarrow ? .vertical : .horizontal
        name.spacing = isNarrow ? -2 : 5
        weekday.horizontalAlignment = isNarrow ? .center : .stretch
        for item in day.items {
            guard let place = item.place, let block = blocks[item.id] else { continue }
            let frame = place.frame(width: hours.actualWidth, perHour: CalendarDaysGrid.perHour * scale,
                                    shortest: CalendarDaysGrid.shortest * scale)
            block.view.width = frame.width
            block.view.height = frame.height
            block.view.margin = Thickness(left: frame.minX, top: frame.minY, right: 0, bottom: 0)
        }
    }
}
