import Foundation

struct DeskCalendar {
    var events: [CalendarEvent]
    var colors: [CalendarKey: ThemeRGB] = [:]
    var accent: ThemeRGB
    var isDark = false

    func color(of event: CalendarEvent) -> ThemeRGB { colors[event.id.calendar] ?? accent }
}

struct DeskReading {
    var placement: Placement
    var summary: String
    var sections: [DeskZone: Section]
    var axis: Axis?
    var listed: [DeskZone: [String]]
    var targets: [TaskPullRequestTarget]

    @MainActor
    init(_ desk: Desk, of activity: NewTaskHomeActivity, folder: URL? = nil, layout: DeskLayout, unfolded: Set<Fold> = [],
         replyTaskID: UUID? = nil, mail: [MailThreadSummary] = [], calendar: DeskCalendar? = nil) {
        let placement: Placement = desk.isQuiet ? .quiet : Placement(layout)
        let words = Words(activity: activity, replyTaskID: replyTaskID)
        var sections: [DeskZone: Section] = [:]
        if placement != .quiet {
            sections[.waiting] = Section(
                title: L10n.string("Waiting on you (home)"), count: desk.waiting.isEmpty ? nil : "\(desk.waiting.count)",
                dot: desk.waiting.isEmpty ? nil : .orange,
                rows: desk.waiting.isEmpty ? [.nothingWaiting]
                    : desk.waiting.map { .waiting(words.waiting($0, lines: placement.detailLines)) })
        }
        if !desk.families.isEmpty {
            sections[.running] = Section(
                title: L10n.string("Running (home)"), count: "\(desk.running)", dot: .accent,
                rows: desk.families.map { .family(words.family($0, showsMembers: placement.hasSide)) })
        }
        if !desk.finished.isEmpty {
            let isUnfolded = unfolded.contains(.finished)
            let shown = isUnfolded ? desk.finished : Array(desk.finished.prefix(DeskLines.finished))
            var rows = shown.map { Row.finished(words.finished($0)) }
            if desk.finished.count > DeskLines.finished {
                rows.append(.fold(.finished, words: isUnfolded ? L10n.string("Show less")
                                  : L10n.format("Show %lld more", desk.finished.count - DeskLines.finished)))
            }
            sections[.finished] = Section(title: L10n.string("Just finished"), count: "\(desk.finished.count)", rows: rows)
        }
        let today = Today(desk: desk, unfolded: unfolded, calendar: calendar, now: activity.now)
        sections[.today] = today.section(mail: mail, on: placement)
        if placement == .zones, let calendar { axis = today.axis(calendar) }
        self.placement = placement
        self.sections = sections
        summary = desk.summary
        listed = desk.listed
        targets = NewTaskHomeListsProjection.pullRequestCandidates(folder: folder, sessions: activity.sessions)
            .map { TaskPullRequestTarget(session: $0) }
    }

    @MainActor
    private struct Today {
        let desk: Desk
        let unfolded: Set<Fold>
        let calendar: DeskCalendar?
        let now: Date

        private var showsRan: Bool { unfolded.contains(.ran) }
        private var showsRecurring: Bool { unfolded.contains(.recurring) }

        func section(mail: [MailThreadSummary], on placement: Placement) -> Section? {
            let isOnAxis = placement == .zones
            let items = isOnAxis ? desk.todayItems.filter(\.isAllDay)
                : desk.listedToday(showsRan: showsRan, showsRecurring: showsRecurring)
            var rows = items.compactMap { row($0, isNarrow: placement.hasSide) }
            if desk.recurringToday > 0 {
                rows.append(.fold(.recurring, words: showsRecurring ? L10n.string("Fold recurring runs")
                                  : L10n.format("%lld recurring runs left", desk.recurringToday)))
            }
            if desk.ranToday > 0, showsRan || !isOnAxis {
                rows.append(.fold(.ran, words: showsRan ? L10n.string("Show less")
                                  : L10n.format("%lld of today's runs already ran", desk.ranToday)))
            }
            if !mail.isEmpty {
                if isOnAxis {
                    rows.insert(.mail(mail.count, isFirst: true), at: 0)
                } else {
                    rows.append(.mail(mail.count, isFirst: rows.isEmpty))
                    rows += mail.prefix(DeskLines.mail).map { thread in
                        .message(MessageRow(id: thread.id, sender: thread.primarySender, subject: thread.subject))
                    }
                }
            }
            guard isOnAxis || !rows.isEmpty else { return nil }
            let left = desk.remainingToday
            let count = left == 0 ? nil : desk.showsEvents ? L10n.format("%lld left with the calendar", left)
                : L10n.format("%lld left", left)
            return Section(title: L10n.string("Today"), count: count, rows: rows)
        }

        private func row(_ item: DeskTodayItem, isNarrow: Bool) -> Row? {
            switch item {
            case let .run(run):
                return .run(RunRow(id: run.id, schedule: run.schedule.id, name: run.schedule.name,
                                   time: DeskDay.time(run.at), spokenTime: DeskDay.spoken(run.at), note: run.kind.note,
                                   isPast: run.kind != .upcoming, failed: run.kind == .failed))
            case let .event(event):
                guard let calendar else { return nil }
                let isPast = event.end <= now, start = max(event.start, DeskProjection.today(of: now).start)
                let allDay = event.isAllDay ? L10n.string("All day") : nil
                return .event(EventRow(
                    event: event, title: CalendarText.title(event), time: allDay ?? DeskDay.time(start),
                    spokenTime: allDay ?? DeskDay.spoken(start), color: calendar.color(of: event),
                    note: event.awaitsAnswer && !isPast && isNarrow ? L10n.string("Not replied") : event.deskNote(now: now),
                    isPast: isPast))
            }
        }

        func axis(_ calendar: DeskCalendar) -> Axis {
            let items = desk.axisItems(showsRan: showsRan, showsRecurring: showsRecurring)
            let minute = Calendar.current.startOfMinute(now)
            return Axis(layout: DeskAxisLayout(items, day: DeskProjection.today(of: now)), now: minute,
                        blocks: items.map { block($0, calendar, at: minute) })
        }

        private func block(_ item: DeskAxisItem, _ calendar: DeskCalendar, at minute: Date) -> Axis.Block {
            let isPast = item.end <= minute
            switch item {
            case let .line(.event(event)):
                let title = CalendarText.title(event)
                return .init(item: item, choice: .event(event), state: .init(
                    kind: .event, title: title, time: event.awaitsAnswer ? L10n.string("Not replied") : nil,
                    name: title + ", " + DeskDay.spoken(event.start), color: calendar.color(of: event),
                    awaitsAnswer: event.awaitsAnswer, isPast: isPast, isDark: calendar.isDark))
            case let .line(.run(run)):
                return .init(item: item, choice: .schedule(run.schedule.id), state: .init(
                    kind: .run, title: run.schedule.name,
                    name: [run.schedule.name, DeskDay.spoken(run.at), run.kind.note].joined(separator: ", "), color: calendar.accent,
                    ink: run.kind == .failed ? .failed : isPast ? .quiet : .plain, isDark: calendar.isDark))
            case let .ran(start, _, count):
                let title = L10n.format("%lld of today's runs already ran", count)
                return .init(item: item, choice: .ran, state: .init(
                    kind: .run, title: title, name: title + ", " + DeskDay.spoken(start), color: calendar.accent,
                    isDark: calendar.isDark))
            }
        }
    }

    enum Placement: Equatable {
        case quiet
        case one
        case two
        case zones

        init(_ layout: DeskLayout) {
            switch layout {
            case .one: self = .one
            case .two: self = .two
            case .zones: self = .zones
            }
        }

        var hasSide: Bool { self == .two || self == .zones }

        fileprivate var detailLines: Int {
            switch self {
            case .quiet, .one: 1
            case .two: 2
            case .zones: 3
            }
        }
    }

    struct Axis: Equatable {
        enum Choice: Equatable {
            case event(CalendarEvent)
            case schedule(UUID)
            case ran
        }

        struct Block: Equatable {
            var item: DeskAxisItem
            var choice: Choice
            var state: CalendarBlock.State
        }

        var layout: DeskAxisLayout
        var now: Date
        var blocks: [Block]
    }

    enum Fold: Hashable {
        case finished
        case ran
        case recurring
    }

    struct Section: Equatable {
        var title: String
        var count: String?
        var dot: Dot?
        var rows: [Row]

        enum Dot: Equatable { case orange, accent }
    }

    enum Row: Equatable {
        case nothingWaiting
        case waiting(WaitingRow)
        case family(FamilyRow)
        case finished(FinishedRow)
        case run(RunRow)
        case event(EventRow)
        case fold(Fold, words: String)
        case mail(Int, isFirst: Bool)
        case message(MessageRow)

        var id: String {
            switch self {
            case .nothingWaiting: "nothing"
            case let .waiting(row): row.id.uuidString
            case let .family(row): row.id.uuidString
            case let .finished(row): row.id.uuidString
            case let .run(row): row.id
            case let .event(row): DeskTodayItem.eventID(row.event.id)
            case let .fold(fold, _): "fold \(fold)"
            case .mail: "mail"
            case let .message(row): "mail \(row.id.accountID.uuidString)/\(row.id.threadID)"
            }
        }
    }

    struct WaitingRow: Equatable {
        var id: UUID
        var tone: DeskWaitingTone
        var status: SidebarTaskStatus?
        var label: String
        var harness: HarnessKind
        var title: String
        var place: String
        var time: String
        var detail: DeskWaitingDetail?
        var detailLines: Int
        var canMarkRead: Bool
        var isAnswering: Bool
    }

    struct FamilyRow: Equatable {
        struct Member: Equatable {
            var id: UUID
            var status: SidebarTaskStatus
            var title: String
            var note: String?
        }

        var id: UUID
        var status: SidebarTaskStatus?
        var harness: HarnessKind
        var title: String
        var facts: String
        var elapsed: String?
        var members: [Member]
    }

    struct FinishedRow: Equatable {
        var id: UUID
        var harness: HarnessKind
        var title: String
        var time: String
        var facts: String
        var isAnswering: Bool
    }

    struct RunRow: Equatable {
        var id: String
        var schedule: UUID
        var name: String
        var time: String
        var spokenTime: String
        var note: String
        var isPast: Bool
        var failed: Bool
    }

    struct EventRow: Equatable {
        var event: CalendarEvent
        var title: String
        var time: String
        var spokenTime: String
        var color: ThemeRGB
        var note: String
        var isPast: Bool
    }

    struct MessageRow: Equatable {
        var id: MailThreadKey
        var sender: MailAddress
        var subject: String
    }

    private struct Words {
        let activity: NewTaskHomeActivity
        let replyTaskID: UUID?

        func time(_ date: Date) -> String { RelativeTime.ago(date, relativeTo: activity.now, named: true) }

        func elapsed(_ id: UUID) -> String? {
            activity.latestTurn(id)?.startedAt.map {
                L10n.format("%@ so far", NewTaskHomeListsLayout.duration(from: $0, to: activity.now))
            }
        }

        func waiting(_ item: DeskWaitingItem, lines: Int) -> WaitingRow {
            var request: NewTaskHomeRequestLine?
            if case .request = item.kind { request = activity.requestLine(item.session) }
            return WaitingRow(
                id: item.id, tone: item.tone(asking: request), status: item.status?.asking(request),
                label: item.label(asking: request), harness: item.session.harness, title: item.session.title,
                place: activity.deskPlace(of: item.session), time: time(item.session.updatedAt),
                detail: item.detail(asking: request, answerLine: activity.answerLine), detailLines: lines,
                canMarkRead: item.canMarkRead, isAnswering: replyTaskID == item.id)
        }

        func family(_ family: DeskFamily, showsMembers: Bool) -> FamilyRow {
            let runsAlone = family.members.isEmpty && family.status.map(DeskProjection.runs) == true
            return FamilyRow(
                id: family.id, status: family.status, harness: family.root.harness, title: family.root.title,
                facts: ([activity.deskPlace(of: family.root)] + family.facts).joined(separator: " · "),
                elapsed: runsAlone ? elapsed(family.id) : nil,
                members: !showsMembers ? [] : family.members.prefix(DeskLines.members).map { member in
                    FamilyRow.Member(id: member.id, status: member.status, title: member.session.title,
                                     note: DeskProjection.runs(member.status) ? elapsed(member.id) : member.status.homeName)
                })
        }

        func finished(_ session: SessionRecord) -> FinishedRow {
            FinishedRow(
                id: session.id, harness: session.harness, title: session.title, time: time(session.updatedAt),
                facts: ([activity.deskPlace(of: session)] + [activity.answerLine(session.id)].compactMap { $0 })
                    .joined(separator: " · "),
                isAnswering: replyTaskID == session.id)
        }
    }
}
