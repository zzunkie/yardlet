import Foundation

enum DeskLayout: String, Equatable, Sendable {
    case one
    case two
    case zones

    static let twoColumnWidth: CGFloat = 880
    static let zonesWidth: CGFloat = 1200

    static func choose(width: CGFloat, calendarOn: Bool) -> DeskLayout {
        if width < twoColumnWidth { return .one }
        if calendarOn, width >= zonesWidth { return .zones }
        return .two
    }
}

struct DeskWaitingItem: Equatable, Identifiable, Sendable {
    enum Kind: Equatable, Sendable {
        case request(SidebarTaskStatus)
        case stopped(SidebarTaskStatus)
        case checksFailed(TaskPullRequest)
        case report
    }

    let session: SessionRecord
    let kind: Kind
    var id: UUID { session.id }

    var status: SidebarTaskStatus? {
        switch kind {
        case let .request(status), let .stopped(status): status
        case .checksFailed: nil
        case .report: .unread
        }
    }

    var canMarkRead: Bool {
        switch kind {
        case .request: false
        case .stopped, .report: session.hasUnreadUpdate
        case .checksFailed: false
        }
    }
}

struct DeskFamily: Equatable, Identifiable, Sendable {
    struct Member: Equatable, Identifiable, Sendable {
        let session: SessionRecord
        let status: SidebarTaskStatus
        var id: UUID { session.id }
    }

    let root: SessionRecord
    let status: SidebarTaskStatus?
    var members: [Member] = []
    var agents = 0
    var id: UUID { root.id }

    var running: Int { (status.map(DeskProjection.runs) == true ? 1 : 0) + members.filter { DeskProjection.runs($0.status) }.count }
}

struct DeskScheduledRun: Equatable, Identifiable, Sendable {
    enum Kind: Equatable, Sendable {
        case ran
        case failed
        case upcoming
    }

    let schedule: ScheduledTask
    let at: Date
    let kind: Kind
    var id: String { "\(schedule.id):\(at.timeIntervalSinceReferenceDate)" }

    var isRecurringToCome: Bool { kind == .upcoming && schedule.trigger.isRecurring }
}

enum DeskTodayItem: Equatable, Identifiable, Sendable {
    case run(DeskScheduledRun)
    case event(CalendarEvent)

    var id: String {
        switch self {
        case let .run(run): run.id
        case let .event(event): Self.eventID(event.id)
        }
    }

    var isAllDay: Bool {
        if case let .event(event) = self { event.isAllDay } else { false }
    }

    var start: Date {
        switch self {
        case let .run(run): run.at
        case let .event(event): event.start
        }
    }

    var end: Date {
        switch self {
        case let .run(run): run.at.addingTimeInterval(CalendarScheduleSlot.drawnLength)
        case let .event(event): event.end
        }
    }

    static func eventID(_ key: CalendarEventKey) -> String {
        "event " + [key.calendar.accountID.uuidString, key.calendar.calendarID, key.eventID,
                    key.occurrence.map { "\($0.timeIntervalSinceReferenceDate)" } ?? ""].joined(separator: " ")
    }
}

enum DeskAxisItem: Equatable, Identifiable, Sendable {
    case line(DeskTodayItem)
    case ran(start: Date, end: Date, count: Int)

    var id: String {
        switch self {
        case let .line(item): item.id
        case let .ran(start, _, _): "ran \(start.timeIntervalSinceReferenceDate)"
        }
    }

    var start: Date {
        switch self {
        case let .line(item): item.start
        case let .ran(start, _, _): start
        }
    }

    var end: Date {
        switch self {
        case let .line(item): item.end
        case let .ran(_, end, _): end
        }
    }
}

struct Desk: Equatable, Sendable {
    var waiting: [DeskWaitingItem] = []
    var families: [DeskFamily] = []
    var finished: [SessionRecord] = []
    var today: [DeskScheduledRun] = []
    var events: [CalendarEvent] = []
    var eventsLeft = 0
    var showsEvents = false
    var running = 0

    var remainingToday: Int {
        today.filter { $0.kind == .upcoming && !$0.schedule.trigger.isRecurring }.count + eventsLeft
    }

    var todayItems: [DeskTodayItem] {
        let timed = today.map { (at: $0.at, item: DeskTodayItem.run($0)) }
            + events.filter { !$0.isAllDay }.map { (at: $0.start, item: DeskTodayItem.event($0)) }
        return events.filter(\.isAllDay).map(DeskTodayItem.event)
            + timed.sorted { $0.at != $1.at ? $0.at < $1.at : $0.item.id < $1.item.id }.map(\.item)
    }

    var ranToday: Int { today.filter { $0.kind == .ran }.count }

    var recurringToday: Int { today.filter(\.isRecurringToCome).count }

    func shownToday(showsRecurring: Bool) -> [DeskTodayItem] {
        showsRecurring ? todayItems : todayItems.filter { item in
            if case let .run(run) = item { !run.isRecurringToCome } else { true }
        }
    }

    func listedToday(showsRan: Bool, showsRecurring: Bool) -> [DeskTodayItem] {
        let shown = shownToday(showsRecurring: showsRecurring)
        return showsRan ? shown : shown.filter { item in
            if case let .run(run) = item { run.kind != .ran } else { true }
        }
    }

    func axisItems(showsRan: Bool, showsRecurring: Bool, calendar: Calendar = .current) -> [DeskAxisItem] {
        let timed = shownToday(showsRecurring: showsRecurring).filter { !$0.isAllDay }
        guard !showsRan else { return timed.map(DeskAxisItem.line) }
        var lines: [DeskAxisItem] = []
        var hours: [Date: (end: Date, count: Int)] = [:]
        for item in timed {
            guard case let .run(run) = item, run.kind == .ran else { lines.append(.line(item)); continue }
            let hour = calendar.dateInterval(of: .hour, for: run.at) ?? DateInterval(start: run.at, duration: 3_600)
            let end = min(item.end, hour.end)
            let folded = hours[hour.start]
            hours[hour.start] = (max(folded?.end ?? end, end), (folded?.count ?? 0) + 1)
        }
        return (lines + hours.map { DeskAxisItem.ran(start: $0.key, end: $0.value.end, count: $0.value.count) })
            .sorted { $0.start != $1.start ? $0.start < $1.start : $0.id < $1.id }
    }

    mutating func setEvents(_ events: [CalendarEvent], now: Date) {
        self.events = events
        showsEvents = true
        eventsLeft = events.filter { !$0.isAllDay && $0.end > now }.count
    }

    var isQuiet: Bool { waiting.isEmpty && families.isEmpty && finished.isEmpty }
}

enum DeskProjection {
    static func desk(
        sessions: [SessionRecord], details: [UUID: TaskAttentionDetail] = [:], shellBusy: Set<UUID> = [],
        archivedParents: Set<UUID> = [], agents: (UUID) -> Int = { _ in 0 },
        pullRequest: (UUID) -> TaskPullRequest? = { _ in nil },
        schedules: [(schedule: ScheduledTask, nextRun: Date)] = [], now: Date = Date(), calendar: Calendar = .current
    ) -> Desk {
        let listed = Set(sessions.map(\.id))
        var parents: [UUID: UUID] = [:]
        let hasSubtasks = parentIDs(of: sessions, archivedParents: archivedParents)
        for session in sessions {
            guard let parent = session.parentTaskID, listed.contains(parent) else { continue }
            parents[session.id] = parent
        }
        func top(of id: UUID) -> UUID {
            var current = id
            var seen: Set<UUID> = [id]
            while let parent = parents[current], seen.insert(parent).inserted { current = parent }
            return current
        }

        var desk = Desk()
        var waiting: [(item: DeskWaitingItem, urgent: Bool)] = []
        var members: [UUID: [DeskFamily.Member]] = [:]
        var topStates: [UUID: (state: TaskAttentionState, status: SidebarTaskStatus?)] = [:]
        var activeTops: Set<UUID> = []

        for session in sessions {
            let detail = details[session.id]
            let isShellBusy = shellBusy.contains(session.id)
            let state = TaskAttentionProjection.state(of: session, detail: detail, isShellBusy: isShellBusy)
            let status = SidebarTaskIndicatorProjection.status(of: session, detail: detail, isShellBusy: isShellBusy)
            let topID = top(of: session.id)
            if topID == session.id { topStates[session.id] = (state, status) }

            let kind = waitingKind(of: session, state: state, status: status, hasSubtasks: hasSubtasks,
                                   pullRequest: pullRequest)
            if let kind {
                let urgent = if case .request = kind { true } else { false }
                waiting.append((DeskWaitingItem(session: session, kind: kind), urgent))
            }
            switch state {
            case .waiting:
                if topID != session.id, let status { members[topID, default: []].append(.init(session: session, status: status)) }
            case .active:
                desk.running += 1
                activeTops.insert(topID)
                if topID != session.id {
                    members[topID, default: []].append(.init(session: session, status: status ?? .running))
                }
            case .unread:
                if kind == nil { desk.finished.append(session) }
            case .idle:
                break
            }
        }

        desk.waiting = waiting.sorted { lhs, rhs in
            if lhs.urgent != rhs.urgent { return lhs.urgent }
            return isMoreRecent(lhs.item.session, than: rhs.item.session)
        }.map(\.item)

        desk.families = sessions.filter { activeTops.contains($0.id) }
            .sorted(by: isMoreRecent)
            .map { root in
                let own = topStates[root.id]
                let family = (members[root.id] ?? []).sorted { lhs, rhs in
                    if lhs.status.urgency != rhs.status.urgency { return lhs.status.urgency < rhs.status.urgency }
                    return isMoreRecent(lhs.session, than: rhs.session)
                }
                let ownStatus: SidebarTaskStatus? = own?.state == .active ? (own?.status ?? .running)
                    : (own?.state == .waiting ? own?.status : nil)
                return DeskFamily(root: root, status: ownStatus, members: family,
                                  agents: agents(root.id) + family.reduce(0) { $0 + agents($1.session.id) })
            }
        desk.finished.sort(by: isMoreRecent)
        desk.today = todayRuns(schedules: schedules, now: now, calendar: calendar)
        return desk
    }

    static func waitingCount(
        sessions: [SessionRecord], details: [UUID: TaskAttentionDetail] = [:], shellBusy: Set<UUID> = [],
        archivedParents: Set<UUID> = [], pullRequest: (UUID) -> TaskPullRequest? = { _ in nil }
    ) -> Int {
        let hasSubtasks = parentIDs(of: sessions, archivedParents: archivedParents)
        return sessions.count { session in
            let detail = details[session.id]
            let isShellBusy = shellBusy.contains(session.id)
            let state = TaskAttentionProjection.state(of: session, detail: detail, isShellBusy: isShellBusy)
            guard state != .active else { return false }
            let status = SidebarTaskIndicatorProjection.status(of: session, detail: detail, isShellBusy: isShellBusy)
            return waitingKind(of: session, state: state, status: status, hasSubtasks: hasSubtasks,
                               pullRequest: pullRequest) != nil
        }
    }

    private static func parentIDs(of sessions: [SessionRecord], archivedParents: Set<UUID>) -> Set<UUID> {
        archivedParents.union(sessions.compactMap(\.parentTaskID))
    }

    private static func waitingKind(
        of session: SessionRecord, state: TaskAttentionState, status: SidebarTaskStatus?, hasSubtasks: Set<UUID>,
        pullRequest: (UUID) -> TaskPullRequest?
    ) -> DeskWaitingItem.Kind? {
        switch state {
        case .waiting:
            return status.map { .request($0) }
        case .active:
            return nil
        case .unread:
            if let status, stops(status) { return .stopped(status) }
            if let failing = failingChecks(pullRequest(session.id)) { return .checksFailed(failing) }
            return session.parentTaskID == nil && hasSubtasks.contains(session.id) ? .report : nil
        case .idle:
            return failingChecks(pullRequest(session.id)).map { .checksFailed($0) }
        }
    }

    static func runs(_ status: SidebarTaskStatus) -> Bool { status == .running || status == .reconnecting }

    static func stops(_ status: SidebarTaskStatus) -> Bool {
        switch status {
        case .failed, .usageLimit: true
        default: false
        }
    }

    static func failingChecks(_ pullRequest: TaskPullRequest?) -> TaskPullRequest? {
        guard let pullRequest, pullRequest.state == .open || pullRequest.state == .draft,
              pullRequest.checks == .failing else { return nil }
        return pullRequest
    }

    static func todayRuns(
        schedules: [(schedule: ScheduledTask, nextRun: Date)], now: Date, calendar: Calendar = .current
    ) -> [DeskScheduledRun] {
        var runs: [DeskScheduledRun] = []
        for (schedule, nextRun) in schedules {
            for run in schedule.state.runs where run.at <= now && calendar.isDate(run.at, inSameDayAs: now) {
                switch run.outcome {
                case .started: runs.append(DeskScheduledRun(schedule: schedule, at: run.at, kind: .ran))
                case .failed: runs.append(DeskScheduledRun(schedule: schedule, at: run.at, kind: .failed))
                case .deferred, .expired, .skipped: break
                }
            }
            if schedule.isEnabled, nextRun > now, calendar.isDate(nextRun, inSameDayAs: now) {
                runs.append(DeskScheduledRun(schedule: schedule, at: nextRun, kind: .upcoming))
            }
        }
        return runs.sorted { $0.at != $1.at ? $0.at < $1.at : $0.schedule.name < $1.schedule.name }
    }

    static func today(of now: Date, calendar: Calendar = .current) -> DateInterval {
        let start = calendar.startOfDay(for: now)
        return DateInterval(start: start, end: calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400))
    }

    static func unreadMail(_ threads: [MailThreadSummary]) -> [MailThreadSummary] {
        threads.filter(\.isUnread).sorted { $0.date > $1.date }
    }

    private static func isMoreRecent(_ lhs: SessionRecord, than rhs: SessionRecord) -> Bool {
        lhs.updatedAt != rhs.updatedAt ? lhs.updatedAt > rhs.updatedAt : lhs.id.uuidString < rhs.id.uuidString
    }
}
