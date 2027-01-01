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

    static let hourNameRoom: Double = 10
    nonisolated static let lineHeight: Double = 20

    let view = Grid()
    private let look: CalendarLook
    private let choose: @MainActor (Choice) -> Void
    private let names = Grid()
    private let allDay = Grid()
    private let allDayLine = Border()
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
    private var supply: CalendarBlockSupply
    private var growing: Task<Void, Never>?

    init(look: CalendarLook, choose: @escaping @MainActor (Choice) -> Void) {
        self.look = look
        self.choose = choose
        supply = CalendarBlockSupply(isDesign: look.isDesign)
        MailParts.rows(view, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star])
        names.minHeight = look.nameHeight
        allDayLine.height = 1
        allDayLine.background = (look.isDesign ? WindowsTheme.separator : WindowsTheme.strongSeparator).brush
        if look.isDesign {
            names.borderBrush = WindowsTheme.separator.brush
            names.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        }
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.content = hours
        for (index, part) in ([names, allDay, allDayLine, scroller] as [FrameworkElement]).enumerated() {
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
        var steps = CalendarBlockSteps()
        for (column, day) in zip(columns, state.days) { column.clear(for: day) }
        for (column, day) in zip(columns, state.days) { column.show(day, &steps) }
        for column in columns { column.fill(&steps) }
        growSoon()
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
        var steps = CalendarBlockSteps(isWhole: true)
        for column in columns { column.fill(&steps) }
        return columns.contains { $0.focus(id) }
    }

    private var perHour: Double { look.perHour * scale }

    private func growSoon() {
        growing?.cancel()
        growing = nil
        guard columns.contains(where: { !$0.isWhole }) else { return }
        growing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(8))
            guard !Task.isCancelled, let self else { return }
            var steps = CalendarBlockSteps()
            for column in self.columns { column.fill(&steps) }
            self.growSoon()
        }
    }

    private func keepHour(_ offset: Double) {
        guard hasPlacedHour, offset > 0 else { return }
        try? view.updateLayout()
        placedOffset = placedOffset.map { _ in min(offset, scroller.scrollableHeight) }
        _ = try? scroller.changeView(nil, min(offset, scroller.scrollableHeight), nil, true)
    }

    private func showAllDay(rows: Int) {
        let height = look.allDayHeight(rows: rows, scale: scale)
        let before = allDay.height, offset = scroller.verticalOffset
        guard height != before else { return }
        allDay.height = height
        if look.isDesign {
            for part in [allDay, allDayLine] as [FrameworkElement] { part.visibility = height > 0 ? .visible : .collapsed }
        }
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
        let color = look.isDesign ? WindowsTheme.bad : CalendarParts.nowLine
        line.background = color.brush
        let dot = Ellipse()
        dot.width = 7
        dot.height = 7
        dot.horizontalAlignment = .left
        dot.fill = color.brush
        nowLine.children.append(line)
        nowLine.children.append(dot)
        try? AutomationProperties.setAccessibilityView(nowLine, .raw)
    }

    private func make(_ count: Int) {
        hours.margin = Thickness(left: 0, top: Self.hourNameRoom * scale, right: 0, bottom: 0)
        hours.height = perHour * 24
        if look.isDesign { names.minHeight = look.nameHeight * scale }
        for grid in [names, allDay, hours] {
            grid.children.clear()
            grid.columnDefinitions.clear()
            SidebarStyle.columns(grid, [SidebarStyle.pixels(look.gutter * scale)]
                + Array(repeating: SidebarStyle.star, count: count))
        }
        let words = SidebarStyle.label(L10n.string("All day"), size: look.isDesign ? look.hourNameSize : 10.5,
                                       color: look.isDesign ? WindowsTheme.secondaryText : WindowsTheme.tertiaryText)
        words.horizontalAlignment = .right
        words.verticalAlignment = .top
        words.margin = Thickness(left: 0, top: 6, right: look.hourNameEnd, bottom: 0)
        allDay.children.append(words)
        supply = CalendarBlockSupply(isDesign: look.isDesign)
        columns = (0..<count).map { index in
            CalendarDayColumn(look: look, isFirst: index == 0, scale: scale, supply: supply, choose: choose)
        }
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
            let words = ConversationStyle.steady(SidebarStyle.label("", size: look.hourNameSize))
            words.horizontalAlignment = .right
            words.verticalAlignment = .top
            words.margin = Thickness(left: 0, top: top - look.hourNameLift * scale, right: look.hourNameEnd, bottom: 0)
            words.visibility = hour == 0 ? .collapsed : .visible
            try? AutomationProperties.setAccessibilityView(words, .raw)
            hourNames.append(words)
            hours.children.append(words)
        }
        if let state = drawn { for (block, words) in zip(hourNames, state.hours) { block.text = words } }
        guard !look.isDesign else { return }
        let end = Border()
        end.width = 1
        end.horizontalAlignment = .right
        end.background = WindowsTheme.separator.brush
        try? Grid.setColumn(end, Int32(count))
        hours.children.append(end)
    }
}

@MainActor
final class CalendarBlockSupply {
    private static let limit = 150
    private var spares = SpareParts<CalendarBlock.Kind, CalendarBlock>(limit: CalendarBlockSupply.limit)

    private let isDesign: Bool

    init(isDesign: Bool) { self.isDesign = isDesign }

    func block(_ kind: CalendarBlock.Kind, scale: Double, _ steps: inout CalendarBlockSteps) -> CalendarBlock {
        let spare = spares.take(kind)
        steps.take(isNew: spare == nil)
        return spare ?? CalendarBlock(kind: kind, scale: scale, isDesign: isDesign)
    }

    func giveBack(_ blocks: [CalendarBlock]) {
        for block in blocks {
            block.forget()
            _ = spares.give(block, block.kind)
        }
    }
}

@MainActor
final class CalendarDayColumn {
    let name = StackPanel()
    let allDay = Border()
    let shade = Border()
    let hours = Grid()
    private let look: CalendarLook
    private let scale: Double
    private let supply: CalendarBlockSupply
    private let choose: @MainActor (CalendarDaysGrid.Choice) -> Void
    private let weekday = SidebarStyle.label("", size: 12)
    private let number = ConversationStyle.steady(SidebarStyle.label("", size: 15))
    private let circle = Border()
    private let allDayList = StackPanel()
    private let more = SidebarStyle.label("", size: 11)
    private var allDayParts: [UIElement] = []
    private var allDayBlocks: [String: CalendarBlock] = [:]
    private var blocks: [String: CalendarBlock] = [:]
    private(set) var isWhole = true
    private var drawn: CalendarDaysGrid.Day?

    init(look: CalendarLook, isFirst: Bool, scale: Double, supply: CalendarBlockSupply,
         choose: @escaping @MainActor (CalendarDaysGrid.Choice) -> Void) {
        self.look = look
        self.scale = scale
        self.supply = supply
        self.choose = choose
        name.orientation = .horizontal
        name.spacing = look.isDesign ? 6 : 5
        name.horizontalAlignment = .center
        name.verticalAlignment = .center
        number.horizontalAlignment = .center
        circle.child = number
        let side: Double = look.isDesign ? 25 : 24
        circle.cornerRadius = ConversationStyle.corners(side / 2 * scale)
        circle.height = side * scale
        name.children.append(weekday)
        name.children.append(circle)
        try? AutomationProperties.setHeadingLevel(look.isDesign ? number : weekday, .level3)
        try? AutomationProperties.setAccessibilityView(look.isDesign ? weekday : number, .raw)
        let line: Double = look.isDesign && isFirst ? 0 : 1
        allDay.borderBrush = WindowsTheme.separator.brush
        allDay.borderThickness = Thickness(left: line, top: 0, right: 0, bottom: 0)
        allDay.padding = look.isDesign ? Thickness(left: 3, top: 4, right: 3, bottom: 4)
            : Thickness(left: 2, top: 3, right: 2, bottom: 3)
        allDayList.spacing = 2
        allDayList.tabFocusNavigation = .local
        allDay.child = allDayList
        more.height = CalendarDaysGrid.lineHeight * scale
        if look.isDesign { more.fontSize = look.hourNameSize }
        more.margin = Thickness(left: look.isDesign ? 8 : 6, top: 0, right: 0, bottom: 0)
        shade.borderBrush = WindowsTheme.separator.brush
        shade.borderThickness = Thickness(left: line, top: 0, right: 0, bottom: 0)
        shade.isHitTestVisible = false
        hours.tabFocusNavigation = .local
        hours.sizeChanged.addHandler { [weak self] _, _ in self?.place() }
    }

    func show(_ day: CalendarDaysGrid.Day, _ steps: inout CalendarBlockSteps) {
        guard day != drawn else { return }
        weekday.text = day.weekday
        number.text = day.number
        if look.isDesign { paintDesign(day) } else { paint(day) }
        drawn = day
        showAllDay(day, &steps)
        showItems(day)
    }

    private func paintDesign(_ day: CalendarDaysGrid.Day) {
        try? AutomationProperties.setName(number, day.name)
        try? AutomationProperties.setItemStatus(number, day.isToday ? L10n.string("Today") : "")
        number.fontSize = Double(DesignTypeMetrics.control)
        number.fontWeight = UWP.FontWeight(weight: 600)
        number.foreground = (day.isToday ? WindowsTheme.onAccent : WindowsTheme.text).brush
        circle.minWidth = circle.height
        circle.background = day.isToday ? WindowsTheme.accent.brush : ComposerParts.clear
    }

    private func paint(_ day: CalendarDaysGrid.Day) {
        weekday.foreground = (day.isToday ? WindowsTheme.accentText : WindowsTheme.secondaryText).brush
        weekday.fontWeight = UWP.FontWeight(weight: day.isToday ? 600 : 500)
        try? AutomationProperties.setName(weekday, day.name)
        number.fontSize = day.isToday ? 13.5 : 15
        number.fontWeight = UWP.FontWeight(weight: day.isToday ? 600 : 500)
        let ink = day.isToday ? WindowsTheme.onAccent : day.isWeekend ? WindowsTheme.secondaryText : WindowsTheme.text
        number.foreground = ink.brush
        circle.minWidth = day.isToday ? 24 * scale : 0
        circle.background = day.isToday ? WindowsTheme.accent.brush : ComposerParts.clear
        shade.background = day.isToday ? CalendarParts.brush(day.accent, day.isDark ? 0.065 : 0.04)
            : day.isWeekend ? WindowsTheme.subtleFill.brush : ComposerParts.clear
    }

    func focus(_ id: String) -> Bool {
        guard let block = blocks[id] ?? allDayBlocks[id] else { return false }
        return (try? block.view.focus(.programmatic)) == true
    }

    func clear(for day: CalendarDaysGrid.Day) {
        guard day != drawn else { return }
        let wanted = Dictionary(day.items.map { ($0.id, $0.block.kind) }, uniquingKeysWith: { first, _ in first })
        remove(blocks.filter { wanted[$0.key] != $0.value.kind }.map(\.key), from: &blocks, in: hours)
        let above = Dictionary(day.allDay.map { ($0.id, $0.block.kind) }, uniquingKeysWith: { first, _ in first })
        remove(allDayBlocks.filter { above[$0.key] != $0.value.kind }.map(\.key), from: &allDayBlocks, in: allDayList)
        allDayParts = allDayParts.filter { part in
            part === more || allDayBlocks.values.contains { $0.view === part }
        }
    }

    private func remove(_ ids: [String], from blocks: inout [String: CalendarBlock], in panel: WinUI.Panel) {
        var spares: [CalendarBlock] = []
        for id in ids {
            guard let block = blocks.removeValue(forKey: id) else { continue }
            let isInUse = block.isInUse
            var index: UInt32 = 0
            if panel.children.indexOf(block.view, &index) { panel.children.removeAt(index) }
            if isInUse { block.onChoose = {} } else { spares.append(block) }
        }
        supply.giveBack(spares)
    }

    private func show(_ item: CalendarDaysGrid.Item, in block: CalendarBlock) {
        block.onChoose = { [choose] in choose(item.choice) }
        block.show(item.block)
    }

    private func showAllDay(_ day: CalendarDaysGrid.Day, _ steps: inout CalendarBlockSteps) {
        var parts: [UIElement] = [], seen: Set<String> = []
        for item in day.allDay where seen.insert(item.id).inserted {
            if item.block.kind == .recurring, day.more > 0 { parts.append(more) }
            let block = allDayBlocks[item.id] ?? supply.block(item.block.kind, scale: scale, &steps)
            allDayBlocks[item.id] = block
            show(item, in: block)
            parts.append(block.view)
        }
        if day.more > 0, !parts.contains(where: { $0 === more }) { parts.append(more) }
        more.text = L10n.format("%lld more", day.more)
        allDayList.keepChildren(parts, shown: allDayParts)
        allDayParts = parts
    }

    private func showItems(_ day: CalendarDaysGrid.Day) {
        var seen: Set<String> = []
        for (index, item) in day.items.enumerated() where seen.insert(item.id).inserted {
            guard let block = blocks[item.id] else { continue }
            show(item, in: block)
            block.view.tabIndex = Int32(index)
        }
        isWhole = seen.count == blocks.count
        place()
    }

    func fill(_ steps: inout CalendarBlockSteps) {
        guard !isWhole, steps.hasRoom, let day = drawn else { return }
        var before: CalendarBlock?
        for (index, item) in day.items.enumerated() {
            if let block = blocks[item.id] {
                before = block
                continue
            }
            guard steps.hasRoom else { return place() }
            let block = supply.block(item.block.kind, scale: scale, &steps)
            show(item, in: block)
            block.view.tabIndex = Int32(index)
            block.view.horizontalAlignment = .left
            block.view.verticalAlignment = .top
            blocks[item.id] = block
            var position: UInt32 = 0
            if let before, hours.children.indexOf(before.view, &position) { position += 1 } else { position = 0 }
            hours.children.insertAt(position, block.view)
            before = block
        }
        isWhole = true
        place()
    }

    private func place() {
        guard let day = drawn, hours.actualWidth > 0 else { return }
        let isNarrow = hours.actualWidth < look.narrowDay * scale
        name.orientation = isNarrow ? .vertical : .horizontal
        name.spacing = look.isDesign ? (isNarrow ? 0 : 6) : isNarrow ? -2 : 5
        if look.isDesign { fitDesignName(isNarrow: isNarrow) }
        weekday.horizontalAlignment = isNarrow ? .center : .stretch
        for item in day.items {
            guard let place = item.place, let block = blocks[item.id] else { continue }
            let frame = place.frame(width: hours.actualWidth, perHour: look.perHour * scale, shortest: look.shortest * scale)
            block.view.width = max(0, frame.width - look.blockInset)
            block.view.height = frame.height
            block.view.margin = Thickness(left: frame.minX + look.blockInset, top: frame.minY, right: 0, bottom: 0)
        }
    }

    private func fitDesignName(isNarrow: Bool) {
        weekday.fontSize = Double(isNarrow ? DesignTypeMetrics.caption : DesignTypeMetrics.control)
        weekday.visibility = hours.actualWidth < 28 * scale ? .collapsed : .visible
        circle.height = (isNarrow ? 22 : 25) * scale
        circle.minWidth = circle.height
        circle.cornerRadius = ConversationStyle.corners(circle.height / 2)
    }
}
