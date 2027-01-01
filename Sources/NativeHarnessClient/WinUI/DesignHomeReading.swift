import Foundation

struct DesignHomeReading {
    struct Head: Equatable {
        struct Next: Equatable {
            var event: CalendarEvent
            var time: String
            var title: String
            var more: String?

            var name: String { [time + " " + title, more].compactMap { $0 }.joined(separator: ", ") }
        }

        var date: [HomeDay.Part]
        var next: Next?

        var spoken: String { date.map(\.text).joined() }
    }

    struct Card: Equatable {
        enum Choice: Equatable { case approval, answer, open }

        var id: UUID
        var harness: HarnessKind
        var title: String
        var place: String
        var ask: String
        var command: String?
        var request: NewTaskHomeRequestLine?
        var choice: Choice
        var canMarkRead: Bool
        var isAnswering: Bool

        var key: String { "\(id)" }
        var name: String { [harness.displayName, place, ask, command].compactMap { $0 }.joined(separator: ", ") }
    }

    struct Reply: Equatable {
        var id: UUID
        var harness: HarnessKind
        var title: String
        var line: String
        var time: String
        var isIndented = false
        var isAnswering = false
    }

    struct Family: Equatable {
        var id: UUID
        var harness: HarnessKind
        var title: String
        var line: String
        var time: String
        var children: [UUID]
        var isOpen: Bool
    }

    enum News: Equatable {
        case reply(Reply)
        case family(Family)
        case more(words: String, isOpen: Bool)

        var key: String {
            switch self {
            case let .reply(row): "\(row.id)"
            case let .family(row): "family \(row.id)"
            case .more: "more"
            }
        }
    }

    struct Running: Equatable {
        static let key = "running"

        var words: String
        var isOpen: Bool
        var families: [DeskReading.FamilyRow]
    }

    struct Folds: Equatable {
        var showsAllNews = false
        var openFamilies: Set<UUID> = []
        var showsRunning = false
    }

    var head: Head
    var cards: [Card]
    var news: [News]
    var unread: [UUID]
    var running: Running?
    var isQuiet: Bool
    var summary: String
    var listed: [DeskZone: [String]]
    var targets: [TaskPullRequestTarget]

    @MainActor
    init(_ desk: Desk, of activity: NewTaskHomeActivity, folds: Folds = Folds(), replyTaskID: UUID? = nil,
         calendar: DeskCalendar? = nil, locale: Locale = .current) {
        let words = DeskReading.Words(activity: activity, replyTaskID: replyTaskID)
        let next = calendar.flatMap { HomeDay.nextEvent(in: $0.events, now: activity.now) }
        head = Head(date: HomeDay.parts(of: activity.now, locale: locale), next: next.map { next in
            Head.Next(event: next.event, time: DeskDay.spoken(next.event.start), title: CalendarText.title(next.event),
                      more: next.more > 0 ? L10n.format("%lld more today", next.more) : nil)
        })
        cards = desk.waiting.map { Self.card($0, of: activity, words: words) }
        news = Self.news(desk, of: activity, folds: folds, words: words)
        unread = desk.finished.map(\.id)
        running = desk.families.isEmpty ? nil : Running(
            words: L10n.format("%lld running", max(desk.running, desk.families.count)), isOpen: folds.showsRunning,
            families: folds.showsRunning ? desk.families.map { Self.family($0, words: words) } : [])
        isQuiet = desk.waiting.isEmpty && desk.finished.isEmpty
        summary = desk.summary
        listed = desk.listed
        targets = NewTaskHomeListsProjection.pullRequestCandidates(folder: nil, sessions: activity.sessions)
            .map { TaskPullRequestTarget(session: $0) }
    }

    private static func card(_ item: DeskWaitingItem, of activity: NewTaskHomeActivity, words: DeskReading.Words) -> Card {
        var request: NewTaskHomeRequestLine?
        var choice = Card.Choice.open
        if case .request = item.kind {
            request = activity.requestLine(item.session)
            choice = activity.approves(item.session) ? .approval : .answer
        }
        let detail = item.detail(asking: request, answerLine: activity.answerLine)
        return Card(
            id: item.id, harness: item.session.harness, title: item.session.title,
            place: [item.session.title, words.time(item.session.updatedAt)].joined(separator: " · "),
            ask: item.ask(asking: request, detail: detail), command: detail?.isCommand == true ? detail?.text : nil,
            request: request, choice: choice, canMarkRead: item.canMarkRead, isAnswering: words.replyTaskID == item.id)
    }

    private static func news(_ desk: Desk, of activity: NewTaskHomeActivity, folds: Folds, words: DeskReading.Words) -> [News] {
        func reply(_ session: SessionRecord, isIndented: Bool = false) -> News {
            .reply(Reply(id: session.id, harness: session.harness, title: session.title,
                         line: activity.answerLine(session.id) ?? activity.deskPlace(of: session),
                         time: words.time(session.updatedAt), isIndented: isIndented,
                         isAnswering: words.replyTaskID == session.id))
        }
        let rows = HomeNewsRow.rows(finished: desk.finished, among: activity.sessions)
        var news = (folds.showsAllNews ? rows : Array(rows.prefix(DeskLines.finished))).flatMap { row -> [News] in
            switch row {
            case let .reply(session): return [reply(session)]
            case let .family(parent, children):
                let isOpen = folds.openFamilies.contains(parent.id)
                let family = Family(
                    id: parent.id, harness: parent.harness, title: parent.title,
                    line: L10n.format("%lld subtasks finished", children.count),
                    time: words.time(children.map(\.updatedAt).max() ?? parent.updatedAt),
                    children: children.map(\.id), isOpen: isOpen)
                return [.family(family)] + (isOpen ? children.map { reply($0, isIndented: true) } : [])
            }
        }
        if rows.count > DeskLines.finished {
            news.append(.more(words: folds.showsAllNews ? L10n.string("Show less")
                              : L10n.format("Show %lld more", rows.count - DeskLines.finished), isOpen: folds.showsAllNews))
        }
        return news
    }

    private static func family(_ family: DeskFamily, words: DeskReading.Words) -> DeskReading.FamilyRow {
        var row = words.family(family, showsMembers: true)
        row.members = row.members.map { member in
            var member = member
            member.note = member.status.homeName
            return member
        }
        return row
    }
}
