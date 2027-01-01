struct CalendarLook: Equatable {
    var isDesign = false
    var gutter: Double = 60
    var perHour: Double = 46
    var nameHeight: Double = 40
    var narrowDay: Double = 44
    var hourNameSize: Double = 11
    var hourNameEnd: Double = 8
    var hourNameLift: Double = 7
    var shortest: Double = 18
    var blockInset: Double = 0
    var roomForTimes: Double = 34
    var roomForTwoLines: Double? = 52
    var allDayRoom: Double = 6
    var leastAllDay: Double = 26
    var listRow: Double = 30
    var runRow: Double = 28

    static let plain = CalendarLook()
    static let design = CalendarLook(
        isDesign: true, gutter: Double(DesignCalendarMetrics.gutter), perHour: Double(DesignCalendarMetrics.hour),
        nameHeight: Double(DesignCalendarMetrics.dayNames), narrowDay: 74, hourNameSize: Double(DesignTypeMetrics.caption),
        hourNameEnd: 12, hourNameLift: 8, shortest: 20, blockInset: 1, roomForTimes: 38, roomForTwoLines: nil,
        allDayRoom: 8, leastAllDay: 0, listRow: Double(DesignMetrics.line), runRow: Double(DesignMetrics.line))

    static var current: CalendarLook { NewDesign.shows(.calendar) ? design : plain }

    func allDayHeight(rows: Int, scale: Double) -> Double {
        guard rows > 0 || leastAllDay > 0 else { return 0 }
        return max(leastAllDay * scale, Double(rows) * (CalendarDaysGrid.lineHeight * scale + 2) + allDayRoom)
    }

    func height(of item: CalendarDayItem) -> Double {
        Double(item.frame(width: 100, perHour: perHour, shortest: shortest).height)
    }
}

struct CalendarBlockLook: Equatable {
    var radius: Double
    var titleSize: Double
    var titleWeight: UInt16
    var timeSize: Double = 11
    var markSize: Double
    var markGap: Double
    var leading: Double
    var trailing: Double

    init(_ kind: CalendarBlock.Kind, isDesign: Bool) {
        let isRun = kind == .run || kind == .recurring
        radius = 6
        titleSize = kind == .event ? 12 : kind == .allDay ? 11.5 : kind == .run ? 10.5 : 11
        titleWeight = isRun ? 500 : 600
        markSize = kind == .run ? 9 : 10
        markGap = kind == .run ? 3 : 4
        leading = isRun ? 6 : 8
        trailing = kind == .run ? 3 : 5
        guard isDesign else { return }
        radius = Double(kind == .event ? DesignCalendarMetrics.eventRadius : DesignRadiusMetrics.control)
        guard kind != .recurring else { return }
        titleSize = Double(DesignTypeMetrics.caption)
        timeSize = titleSize
        titleWeight = isRun ? 400 : 600
        markGap = 4
        leading = isRun ? 7 : 11
        trailing = isRun ? 4 : 6
    }

    static func top(of state: CalendarBlock.State, isDesign: Bool) -> Double {
        switch state.kind {
        case .allDay, .recurring: 0
        case .run: state.isLow && !isDesign ? 1 : 2
        case .event where isDesign: state.time == nil ? 2 : 6
        case .event: state.isLow ? 0 : 3
        }
    }
}
