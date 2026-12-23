import Foundation

struct DeskReading {
    var placement: Placement
    var summary: String
    var sections: [DeskZone: Section]
    var listed: [DeskZone: [String]]
    var targets: [TaskPullRequestTarget]

    init(_ desk: Desk, of activity: NewTaskHomeActivity, folder: URL? = nil, layout: DeskLayout, unfolded: Set<Fold> = [],
         replyTaskID: UUID? = nil, mail: [MailThreadSummary] = []) {
        let placement: Placement = desk.isQuiet ? .quiet : layout == .one ? .one : .two
        let words = Words(activity: activity, replyTaskID: replyTaskID)
        var sections: [DeskZone: Section] = [:]
        if placement != .quiet {
            sections[.waiting] = Section(
                title: L10n.string("Waiting on you (home)"), count: desk.waiting.isEmpty ? nil : "\(desk.waiting.count)",
                dot: desk.waiting.isEmpty ? nil : .orange,
                rows: desk.waiting.isEmpty ? [.nothingWaiting]
                    : desk.waiting.map { .waiting(words.waiting($0, lines: placement == .one ? 1 : 2)) })
        }
        if !desk.families.isEmpty {
            sections[.running] = Section(
                title: L10n.string("Running (home)"), count: "\(desk.running)", dot: .accent,
                rows: desk.families.map { .family(words.family($0, showsMembers: placement == .two)) })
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
        sections[.today] = Self.today(desk, unfolded: unfolded, mail: mail)
        self.placement = placement
        self.sections = sections
        summary = desk.summary
        listed = desk.listed
        targets = NewTaskHomeListsProjection.pullRequestCandidates(folder: folder, sessions: activity.sessions)
            .map { TaskPullRequestTarget(session: $0) }
    }

    private static func today(_ desk: Desk, unfolded: Set<Fold>, mail: [MailThreadSummary]) -> Section? {
        var rows: [Row] = desk.listedToday(showsRan: unfolded.contains(.ran), showsRecurring: unfolded.contains(.recurring))
            .compactMap { item in
                guard case let .run(run) = item else { return nil }
                return .run(RunRow(id: run.id, schedule: run.schedule.id, name: run.schedule.name,
                                   time: DeskDay.time(run.at), note: run.kind.note, isPast: run.kind != .upcoming,
                                   failed: run.kind == .failed))
            }
        if desk.recurringToday > 0 {
            rows.append(.fold(.recurring, words: unfolded.contains(.recurring) ? L10n.string("Fold recurring runs")
                              : L10n.format("%lld recurring runs left", desk.recurringToday)))
        }
        if desk.ranToday > 0 {
            rows.append(.fold(.ran, words: unfolded.contains(.ran) ? L10n.string("Show less")
                              : L10n.format("%lld of today's runs already ran", desk.ranToday)))
        }
        if !mail.isEmpty {
            rows.append(.mail(mail.count))
            rows += mail.prefix(DeskLines.mail).map { thread in
                .message(MessageRow(id: thread.id, sender: thread.primarySender, subject: thread.subject))
            }
        }
        guard !rows.isEmpty else { return nil }
        let left = desk.remainingToday
        return Section(title: L10n.string("Today"), count: left == 0 ? nil : L10n.format("%lld left", left), rows: rows)
    }

    enum Placement: Equatable {
        case quiet
        case one
        case two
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
        case fold(Fold, words: String)
        case mail(Int)
        case message(MessageRow)

        var id: String {
            switch self {
            case .nothingWaiting: "nothing"
            case let .waiting(row): row.id.uuidString
            case let .family(row): row.id.uuidString
            case let .finished(row): row.id.uuidString
            case let .run(row): row.id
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
        var note: String
        var isPast: Bool
        var failed: Bool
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
