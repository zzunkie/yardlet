import Foundation

enum EventWatchKind: String, CaseIterable, Codable, Hashable, Sendable {
    case mail = "mail.received"
    case calendar = "calendar.changed"
    case pullRequest = "github.pull_request"
    case issue = "github.issue"
    case check = "ci.check"
    case webPage = "web.changed"
}

struct EventWatchSpec: Codable, Hashable, Sendable {
    var kind: EventWatchKind
    var account: String?
    var repository: String?
    var branch: String?
    var url: String?

    init(kind: EventWatchKind, account: String? = nil, repository: String? = nil, branch: String? = nil,
         url: String? = nil) {
        self.kind = kind
        self.account = account
        self.repository = repository
        self.branch = branch
        self.url = url
    }

    var key: String {
        [kind.rawValue, account ?? "", repository ?? "", branch ?? "", url ?? ""].joined(separator: "|")
    }
}

struct EventWatchItem: Codable, Equatable, Sendable {
    var fingerprint: String
    var references: Set<String> = []
    var title: String
    var detail: String = ""
    var occurredAt: Date? = nil
    var link: String? = nil
}

struct EventWatchCheck: Equatable, Sendable {
    var items: [EventWatchItem]
    var mark: String? = nil
}

enum EventWatchFailure: Error, Equatable, Sendable {
    case signInRequired(String)
    case refused(String)
    case unavailable(String)

    var blocksWork: Bool {
        if case .signInRequired = self { return true }
        return false
    }

    var message: String {
        switch self {
        case let .signInRequired(text), let .refused(text), let .unavailable(text): text
        }
    }
}

protocol EventWatchSource: Sendable {
    func check(_ spec: EventWatchSpec, mark: String?, now: Date) async throws -> EventWatchCheck
}

struct EventWatchRegistration: Equatable, Hashable, Sendable {
    var actor: String
    var name: String
    var spec: EventWatchSpec

    var id: String { actor + "#" + name + "#" + spec.key }
}

struct EventWake: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        var watchID: String
        var name: String
        var spec: EventWatchSpec
        var item: EventWatchItem
    }

    var actor: String
    var entries: [Entry]

    var readsOutsideContent: Bool { true }

    var summary: String {
        let lines = entries.map { entry -> String in
            var line = "- [\(entry.spec.kind.rawValue)] " + EventWake.oneLine(entry.item.title)
            let detail = EventWake.oneLine(entry.item.detail)
            if !detail.isEmpty { line += ": " + detail }
            if let link = entry.item.link { line += " (\(link))" }
            return line
        }
        return lines.joined(separator: "\n")
    }

    static func oneLine(_ text: String) -> String {
        let joined = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        return joined.count > EventWatchPolicy.lineCharacters
            ? String(joined.prefix(EventWatchPolicy.lineCharacters)) + "…" : joined
    }
}

struct EventWatchBlocker: Equatable, Sendable {
    var registration: EventWatchRegistration
    var message: String
}

enum EventWatchPolicy {
    static let checkInterval: TimeInterval = 5 * 60
    static let webCheckInterval: TimeInterval = 30 * 60
    static let burstWindow: TimeInterval = 2 * 60
    static let retryAfterDeclined: TimeInterval = 10 * 60
    static let itemsPerWake = 20
    static let itemsPerCheck = 50
    static let seenRetention: TimeInterval = 60 * 86_400
    static let lineCharacters = 240
    static let calendarLookBack: TimeInterval = 86_400
    static let calendarLookAhead: TimeInterval = 60 * 86_400
    static let pageBytes = 2_000_000

    static func interval(for kind: EventWatchKind) -> TimeInterval {
        kind == .webPage ? webCheckInterval : checkInterval
    }

    static func backoff(failures: Int, kind: EventWatchKind) -> TimeInterval {
        interval(for: kind) * Double(min(1 << min(max(failures - 1, 0), 4), 16))
    }
}
