import Foundation

enum NewTaskHomeView: String, CaseIterable, Sendable {
    case now
    case projects

    static let key = "YardletHomeView"
    static let runningOpenKey = "YardletHomeRunningOpen"
}

enum DeskLines {
    static let members = 4
    static let mail = 3
    static let finished = 5
}

enum DeskDay {
    static func time(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    @MainActor static func spoken(_ date: Date) -> String { CalendarText.time(date, calendar: .current) }

    static var titles: [Date.FormatStyle] {
        [
            .dateTime.month(.wide).day().weekday(.wide),
            .dateTime.month(.abbreviated).day().weekday(.abbreviated),
            .dateTime.month(.abbreviated).day(),
        ]
    }
}

enum DeskWaitingTone: Equatable, Sendable {
    case approval
    case attention
    case failure
    case report
}

struct DeskWaitingDetail: Equatable, Sendable {
    let text: String
    var isCommand = false
}

extension DeskWaitingItem {
    func tone(asking request: NewTaskHomeRequestLine?) -> DeskWaitingTone {
        switch kind {
        case let .request(status): status.asking(request) == .awaitingApproval ? .approval : .attention
        case .stopped(.failed), .checksFailed: .failure
        case .stopped: .attention
        case .report: .report
        }
    }

    func label(asking request: NewTaskHomeRequestLine?) -> String {
        switch kind {
        case let .request(status): status.asking(request).homeName
        case let .stopped(status): status.homeName
        case .checksFailed: L10n.string("Checks failed")
        case .report: L10n.string("Coordinator report")
        }
    }

    func detail(asking request: NewTaskHomeRequestLine?, answerLine: (UUID) -> String?) -> DeskWaitingDetail? {
        switch kind {
        case .request:
            request.map { DeskWaitingDetail(text: $0.text, isCommand: $0.kind == .command) }
        case let .stopped(status):
            status.homeDetail.map { DeskWaitingDetail(text: $0) }
        case let .checksFailed(pullRequest):
            DeskWaitingDetail(text: L10n.format("Pull request #%lld: checks failed", pullRequest.number))
        case .report:
            answerLine(session.id).map { DeskWaitingDetail(text: $0) }
        }
    }

    func ask(asking request: NewTaskHomeRequestLine?, detail: DeskWaitingDetail?) -> String {
        if let detail, !detail.isCommand { return detail.text }
        if let reason = request?.reason { return reason }
        if case .stopped(.failed) = kind { return L10n.string("Stopped without giving a reason") }
        return label(asking: request)
    }
}

extension DeskFamily {
    var facts: [String] {
        var facts: [String] = []
        func count(_ value: Int, _ key: String) { if value > 0 { facts.append(L10n.format(key, value)) } }
        if members.isEmpty {
            if let status, !DeskProjection.runs(status) { facts.append(status.homeName) }
        } else {
            let statuses = members.map(\.status) + [status].compactMap { $0 }
            count(running, "%lld running in the family")
            count(statuses.filter { $0 == .awaitingApproval }.count, "%lld to approve")
            count(statuses.filter { $0 == .needsInput }.count, "%lld to answer")
            count(statuses.filter { $0 == .waitingInBrowser }.count, "%lld in the browser")
        }
        if agents == 1 { facts.append(L10n.string("1 agent")) } else { count(agents, "%lld agents") }
        return facts
    }
}

extension DeskScheduledRun.Kind {
    var note: String {
        switch self {
        case .ran: L10n.string("Ran")
        case .failed: L10n.string("Failed")
        case .upcoming: L10n.string("Scheduled")
        }
    }
}

extension CalendarEvent {
    func deskNote(now: Date) -> String {
        let when: String? = if end <= now {
            L10n.string("Event ended")
        } else if isAllDay {
            nil
        } else if start <= now {
            L10n.string("Event under way")
        } else {
            RelativeTime.ahead(start, of: now)
        }
        guard awaitsAnswer, end > now else { return when ?? "" }
        return [L10n.string("Not replied"), when].compactMap { $0 }.joined(separator: " · ")
    }
}

extension Desk {
    var summary: String {
        var parts = [waiting.isEmpty ? L10n.string("Nothing waiting") : L10n.format("%lld waiting", waiting.count)]
        if running > 0 { parts.append(L10n.format("%lld running now", running)) }
        if remainingToday > 0 {
            parts.append(showsEvents ? L10n.format("%lld left today with the calendar", remainingToday)
                         : L10n.format("%lld left today", remainingToday))
        }
        return parts.joined(separator: " · ")
    }

    var listed: [DeskZone: [String]] {
        [.waiting: waiting.map(\.id.uuidString), .running: families.map(\.id.uuidString),
         .finished: finished.map(\.id.uuidString)]
    }

    func keeping(_ places: [DeskZone: [String]]) -> Desk {
        var desk = self
        desk.waiting = NewTaskHomeListsProjection.keepingPlaces(places[.waiting] ?? [], of: waiting) { $0.id.uuidString }
        desk.families = NewTaskHomeListsProjection.keepingPlaces(places[.running] ?? [], of: families) { $0.id.uuidString }
        desk.finished = NewTaskHomeListsProjection.keepingPlaces(places[.finished] ?? [], of: finished) { $0.id.uuidString }
        return desk
    }

    static func places(_ kept: [DeskZone: [String]], listing listed: [DeskZone: [String]]) -> [DeskZone: [String]] {
        kept.merging(listed) { kept, listed in NewTaskHomeListsProjection.places(kept, listing: listed) }
    }
}

extension NewTaskHomeActivity {
    func desk(pullRequest monitored: @escaping (UUID) -> TaskPullRequest?) -> Desk {
        DeskProjection.desk(
            sessions: sessions, details: details, shellBusy: shellBusy, archivedParents: archivedParents, agents: agents,
            pullRequest: pullRequest ?? monitored, schedules: schedules, now: now)
    }

    func deskPlace(of session: SessionRecord) -> String {
        let name = placeName(session)
        return session.parentTaskID == nil ? name : name + " · " + L10n.string("Subtask")
    }
}
