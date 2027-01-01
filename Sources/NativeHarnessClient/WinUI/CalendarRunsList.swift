import Foundation
import UWP
import WinUI

@MainActor
final class CalendarRunsList {
    enum Row: Equatable {
        case past(count: Int, isShown: Bool, scale: WindowsTextScale)
        case run(CalendarScheduleSlot, time: String, isPast: Bool, scale: WindowsTextScale)
    }

    let view = Border()
    private let look: CalendarLook
    private let calendar: @MainActor () -> Calendar
    private let openSchedule: (@MainActor (UUID) -> Void)?
    private let count = ConversationStyle.steady(SidebarStyle.label(""))
    private lazy var rows = KeyedRows<Row>(spacing: 0) { [unowned self] in self.make($0.row) }
    private var slots: [CalendarScheduleSlot] = []
    private var day: Date?
    private var showsPast = false

    init(look: CalendarLook, calendar: @escaping @MainActor () -> Calendar, openSchedule: (@MainActor (UUID) -> Void)?) {
        self.look = look
        self.calendar = calendar
        self.openSchedule = openSchedule
        view.width = CalendarParts.sideWidth
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 1, top: 0, right: 0, bottom: 0)
        let title = SidebarStyle.label(L10n.string("Runs this day"), size: 13, color: WindowsTheme.text, semibold: true)
        try? AutomationProperties.setHeadingLevel(title, .level3)
        let heading = ConversationStyle.row([title, count], spacing: 6)
        heading.margin = Thickness(left: 16, top: 0, right: 16, bottom: 0)
        heading.verticalAlignment = .center
        if look.isDesign { heading.minHeight = 44 }
        let scroller = ScrollViewer()
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        rows.view.margin = Thickness(left: 6, top: 0, right: 6, bottom: 12)
        rows.view.tabFocusNavigation = .once
        ListKeys.moveRows(in: rows.view)
        scroller.content = rows.view
        let column = Grid()
        MailParts.rows(column, [look.isDesign ? SidebarStyle.auto : SidebarStyle.pixels(40), SidebarStyle.star])
        try? Grid.setRow(scroller, 1)
        column.children.append(heading)
        column.children.append(scroller)
        view.child = column
        try? AutomationProperties.setName(rows.view, L10n.string("Runs this day"))
    }

    func show(_ slots: [CalendarScheduleSlot], on day: Date, now: Date) {
        if day != self.day { showsPast = false }
        self.day = day
        self.slots = slots
        count.text = "\(slots.count)"
        let scale = TextScale.shared.value
        rows.show(CalendarRunLine.lines(slots, showsPast: showsPast, now: now).map { line in
            switch line {
            case let .past(count): .init(id: line.id, row: .past(count: count, isShown: showsPast, scale: scale))
            case let .run(slot, isPast):
                .init(id: line.id, row: .run(slot, time: CalendarText.time(slot.at, calendar: calendar()), isPast: isPast,
                                             scale: scale))
            }
        })
    }

    func focusFirst() -> Bool {
        guard let first = ListKeys.firstControl(in: rows.view) else { return false }
        try? view.updateLayout()
        return (try? first.focus(.programmatic)) == true
    }

    private func make(_ row: Row) -> FrameworkElement {
        switch row {
        case let .past(count, isShown, _):
            let title = isShown ? L10n.string("Show less") : L10n.format("%lld past runs", count)
            return button(title, status: L10n.string(isShown ? "Shown" : "Hidden"),
                          line("", CalendarParts.Glyph.past, title, isPast: true)) { [weak self] in
                guard let self, let day = self.day else { return }
                self.showsPast.toggle()
                self.show(self.slots, on: day, now: Date())
            }
        case let .run(slot, time, isPast, _):
            let content = line(time, slot.isRecurring ? CalendarParts.Glyph.recurring : CalendarParts.Glyph.clock, slot.name,
                               isPast: isPast)
            try? ToolTipService.setToolTip(content, slot.name)
            guard let openSchedule else {
                content.margin = Thickness(left: 10, top: 0, right: 8, bottom: 0)
                return content
            }
            let button = button(slot.name + ", " + time, status: L10n.string(slot.isRecurring ? "Recurring run" : "One-off run"),
                                content) { openSchedule(slot.scheduleID) }
            try? AutomationProperties.setHelpText(button, L10n.string("Open the scheduled task"))
            return button
        }
    }

    private func button(_ name: String, status: String, _ content: Grid, action: @escaping @MainActor () -> Void) -> Button {
        let button = CalendarParts.rowButton(name: name, leading: 10, status: status, action: action)
        button.minHeight = look.runRow
        button.cornerRadius = ConversationStyle.corners(look.isDesign ? Double(DesignRadiusMetrics.row) : 6)
        button.content = content
        return button
    }

    private func line(_ time: String, _ glyph: String, _ title: String, isPast: Bool) -> Grid {
        let row = Grid()
        let timeSize = look.isDesign ? 12 : 11.5
        SidebarStyle.least(look.runRow, of: row)
        row.columnSpacing = look.isDesign ? 8 : 6
        SidebarStyle.columns(row, [SidebarStyle.words(62, size: timeSize), SidebarStyle.sign(15, size: 11), SidebarStyle.star])
        let parts: [FrameworkElement] = [
            ConversationStyle.steady(SidebarStyle.label(
                time, size: timeSize, color: isPast && !look.isDesign ? WindowsTheme.tertiaryText : WindowsTheme.secondaryText)),
            SidebarStyle.glyph(glyph, size: 11, color: WindowsTheme.secondaryText),
            SidebarStyle.label(title, size: look.isDesign ? 13 : 12.5,
                               color: isPast ? WindowsTheme.secondaryText : WindowsTheme.text)
        ]
        for (column, part) in parts.enumerated() {
            try? Grid.setColumn(part, Int32(column))
            row.children.append(part)
        }
        return row
    }
}
