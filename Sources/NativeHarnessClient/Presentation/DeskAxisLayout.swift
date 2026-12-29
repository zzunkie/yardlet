import Foundation

struct DeskAxisLayout: Equatable {
    static let hours = 9...23
    static let minimumHourHeight: CGFloat = 44
    static let fewestHours = 6
    static let labelWidth: CGFloat = 38
    static let inset: CGFloat = 8
    static let shortest: CGFloat = 18

    var scale: CGFloat = 1
    let day: DateInterval
    let hours: ClosedRange<Int>
    private let placements: [String: CalendarDayLayout.Placement]
    private let calendar: Calendar

    init(_ items: [DeskAxisItem], day: DateInterval, calendar: Calendar = .current) {
        self.day = day
        self.calendar = calendar
        placements = CalendarDayLayout.place(items.map { (key: $0.id, start: $0.start, end: $0.end) },
                                             minimumLength: CalendarScheduleSlot.drawnLength)
        var first = Self.hours.lowerBound, last = Self.hours.upperBound
        for item in items {
            first = min(first, Int(Self.hour(of: max(item.start, day.start), in: day, calendar: calendar)))
            last = max(last, Int(Self.hour(of: min(item.end, day.end), in: day, calendar: calendar).rounded(.up)))
        }
        hours = min(first, 23)...min(max(last, first + 1), 24)
    }

    var labelWidth: CGFloat { Self.labelWidth * scale }
    var inset: CGFloat { Self.inset * scale }

    static func hourHeight(column: CGFloat, rest: Int, scale: CGFloat = 1) -> CGFloat {
        max(minimumHourHeight * scale, ((column - inset * scale) / CGFloat(max(rest, fewestHours))).rounded(.down))
    }

    func opening(at now: Date) -> Int {
        min(max(hours.lowerBound, Int(Self.hour(of: now, in: day, calendar: calendar)) - 1), hours.upperBound - 1)
    }

    func length(hourHeight: CGFloat) -> CGFloat {
        inset + hourHeight * CGFloat(hours.count - 1)
    }

    func line(at hour: Int, hourHeight: CGFloat) -> CGFloat {
        inset + CGFloat(hour - hours.lowerBound) * hourHeight
    }

    func offset(of date: Date, hourHeight: CGFloat) -> CGFloat {
        inset + CGFloat(Self.hour(of: date, in: day, calendar: calendar) - Double(hours.lowerBound)) * hourHeight
    }

    func frame(of item: DeskAxisItem, width: CGFloat, hourHeight: CGFloat) -> CGRect {
        let placement = placements[item.id] ?? .init(column: 0, columns: 1)
        let room = width - labelWidth - 2
        let columnWidth = room / CGFloat(max(1, placement.columns))
        let top = offset(of: max(item.start, day.start), hourHeight: hourHeight)
        let end = max(item.end, item.start.addingTimeInterval(CalendarScheduleSlot.drawnLength))
        let bottom = offset(of: min(end, day.end), hourHeight: hourHeight)
        return CGRect(x: labelWidth + 2 + CGFloat(placement.column) * columnWidth, y: top + 1,
                      width: max(0, columnWidth - 2), height: max(Self.shortest * scale, bottom - top - 2))
    }

    private static func hour(of date: Date, in day: DateInterval, calendar: Calendar) -> Double {
        if date >= day.end { return 24 }
        if date <= day.start { return 0 }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60
    }
}
