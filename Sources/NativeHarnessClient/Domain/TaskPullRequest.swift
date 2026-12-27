import Foundation

struct TaskPullRequest: Equatable, Sendable {
    enum State: String, Equatable, Sendable, CaseIterable {
        case open
        case draft
        case merged
        case closed
    }

    enum Checks: String, Equatable, Sendable, CaseIterable {
        case passing
        case failing
        case pending
    }

    enum Review: String, Equatable, Sendable, CaseIterable {
        case changesRequested
        case awaitingReview
        case approved
    }

    enum Source: Equatable, Sendable {
        case transcriptLink
        case branch(String)
    }

    let number: Int
    let url: URL
    let repository: String?
    var source: Source
    var state: State?
    var checks: Checks?
    var review: Review?
    var title: String?

    init(number: Int, url: URL, repository: String?, source: Source = .transcriptLink,
         state: State? = nil, checks: Checks? = nil, review: Review? = nil, title: String? = nil) {
        self.number = number
        self.url = url
        self.repository = repository ?? Self.repository(in: url)
        self.source = source
        self.state = state
        self.checks = checks
        self.review = review
        self.title = title
    }

    init(link: TaskPullRequestLink) {
        self.init(number: link.number, url: link.url, repository: link.repository)
    }

    var hasState: Bool { state != nil }

    var isSettled: Bool { state == .merged }

    func isSamePullRequest(as other: TaskPullRequest) -> Bool {
        number == other.number && Self.canonical(url) == Self.canonical(other.url)
    }

    func named(by link: TaskPullRequestLink) -> TaskPullRequest {
        TaskPullRequest(number: link.number, url: link.url, repository: link.repository ?? repository,
                        source: .transcriptLink, state: state, checks: checks, review: review, title: title)
    }

    static func repository(in url: URL) -> String? {
        let parts = url.path(percentEncoded: false).split(separator: "/").map(String.init)
        guard parts.count >= 4, parts[2] == "pull" else { return nil }
        return parts[0] + "/" + parts[1]
    }

    static func canonical(_ url: URL) -> String {
        url.absoluteString.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}

struct TaskPullRequestLink: Equatable, Sendable {
    let number: Int
    let url: URL
    let repository: String?

    static let marker = Data(#""pr-link""#.utf8)

    init?(line: some DataProtocol) {
        let data = Data(line)
        guard data.range(of: Self.marker) != nil,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["type"] as? String == "pr-link" else { return nil }
        self.init(number: object["prNumber"], url: object["prUrl"], repository: object["prRepository"])
    }

    init?(number numberValue: Any?, url urlValue: Any?, repository repositoryValue: Any?) {
        let number: Int
        if let value = numberValue as? Int {
            number = value
        } else if let text = numberValue as? String, let value = Int(text) {
            number = value
        } else {
            return nil
        }
        guard number > 0, let text = urlValue as? String, let url = URL(string: text),
              url.scheme == "https" || url.scheme == "http", url.host() != nil else { return nil }
        self.number = number
        self.url = url
        let repository = (repositoryValue as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.repository = repository.flatMap { $0.isEmpty ? nil : $0 } ?? TaskPullRequest.repository(in: url)
    }

    init(number: Int, url: URL, repository: String?) {
        self.number = number
        self.url = url
        self.repository = repository
    }

    static let maximumPerTask = 8

    static func latest(in data: Data) -> TaskPullRequestLink? {
        distinct(in: data, limit: 1).first
    }

    static func distinct(_ links: [TaskPullRequestLink], limit: Int = maximumPerTask) -> [TaskPullRequestLink] {
        var seen: Set<String> = []
        return Array(links.filter { seen.insert(TaskPullRequest.canonical($0.url)).inserted }.prefix(limit))
    }

    static func distinct(in data: Data, limit: Int = maximumPerTask) -> [TaskPullRequestLink] {
        var links: [TaskPullRequestLink] = []
        var searchEnd = data.endIndex
        while searchEnd > data.startIndex,
              let found = data.range(of: marker, options: .backwards, in: data.startIndex..<searchEnd) {
            let lineStart = data[data.startIndex..<found.lowerBound].lastIndex(of: 10).map { $0 + 1 } ?? data.startIndex
            let lineEnd = data[found.upperBound..<data.endIndex].firstIndex(of: 10) ?? data.endIndex
            if let link = TaskPullRequestLink(line: data[lineStart..<lineEnd]) {
                links = distinct(links + [link], limit: limit)
                if links.count == limit { break }
            }
            searchEnd = lineStart
        }
        return links
    }
}

struct ClaudePullRequestLinkScan: Equatable, Sendable {
    struct FileIdentity: Equatable, Sendable {
        let device: Int64
        let inode: UInt64
    }

    let file: FileIdentity
    let scannedThrough: Int64
    let links: [TaskPullRequestLink]
    var path: [String]? = nil

    var link: TaskPullRequestLink? { links.first }
}

enum ClaudePullRequestLinkScanner {
    static let chunkBytes = 1 << 20
    static let maximumFirstScanBytes: Int64 = 8 << 20

    static func scan(
        file: ClaudePullRequestLinkScan.FileIdentity,
        size: Int64,
        previous: ClaudePullRequestLinkScan?,
        maximumFirstScanBytes: Int64 = maximumFirstScanBytes,
        read: (_ offset: Int64, _ count: Int) throws -> Data
    ) throws -> ClaudePullRequestLinkScan {
        if let previous, previous.file == file, previous.scannedThrough <= size {
            return try scanForward(previous, size: size, read: read)
        }
        return try scanBackward(file: file, size: size, floor: max(0, size - maximumFirstScanBytes), read: read)
    }

    private static func scanForward(
        _ previous: ClaudePullRequestLinkScan, size: Int64,
        read: (Int64, Int) throws -> Data
    ) throws -> ClaudePullRequestLinkScan {
        var position = previous.scannedThrough
        var links = previous.links
        var scannedThrough = previous.scannedThrough
        var carry = Data()
        while position < size {
            let count = Int(min(Int64(chunkBytes), size - position))
            let bytes = try read(position, count)
            guard !bytes.isEmpty else { break }
            position += Int64(bytes.count)
            carry.append(bytes)
            guard let lastNewline = carry.lastIndex(of: 10) else { continue }
            let whole = carry[carry.startIndex...lastNewline]
            links = TaskPullRequestLink.distinct(TaskPullRequestLink.distinct(in: Data(whole)) + links)
            scannedThrough += Int64(whole.count)
            carry = Data(carry[(lastNewline + 1)...])
        }
        return ClaudePullRequestLinkScan(file: previous.file, scannedThrough: scannedThrough, links: links)
    }

    private static func scanBackward(
        file: ClaudePullRequestLinkScan.FileIdentity, size: Int64, floor: Int64,
        read: (Int64, Int) throws -> Data
    ) throws -> ClaudePullRequestLinkScan {
        var position = size
        var pending = Data()
        var regionEnd: Int64?
        var links: [TaskPullRequestLink] = []
        while position > floor {
            let start = max(floor, position - Int64(chunkBytes))
            let bytes = try read(start, Int(position - start))
            guard bytes.count == Int(position - start) else { break }
            pending = bytes + pending
            position = start
            if regionEnd == nil {
                guard let lastNewline = pending.lastIndex(of: 10) else { continue }
                regionEnd = position + Int64(lastNewline - pending.startIndex) + 1
                pending = Data(pending[...lastNewline])
            }
            let completeFrom: Data.Index
            if position == 0 {
                completeFrom = pending.startIndex
            } else if let newline = pending.firstIndex(of: 10) {
                completeFrom = newline + 1
            } else {
                continue
            }
            links = TaskPullRequestLink.distinct(links + TaskPullRequestLink.distinct(in: Data(pending[completeFrom...])))
            if links.count == TaskPullRequestLink.maximumPerTask { break }
            pending = Data(pending[..<completeFrom])
        }
        return ClaudePullRequestLinkScan(file: file, scannedThrough: regionEnd ?? 0, links: links)
    }
}

struct PullRequestReviewTurn: Equatable, Sendable {
    static let fields = "author,reviews,latestReviews,comments"

    let requesters: [String]
    let answered: [String]

    var isReviewers: Bool { !requesters.isEmpty && answered.count == requesters.count }

    init(_ object: [String: Any]) {
        func login(_ entry: [String: Any]) -> String? {
            ((entry["author"] as? [String: Any])?["login"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        let isOpen = (object["state"] as? String)?.uppercased() == "OPEN"
        let owner = login(object)
        var heard: [String: String] = [:]
        var opinions: [String: (state: String, date: String)] = [:]
        var order: [String] = []
        func hear(_ name: String, at date: String) { heard[name] = max(heard[name] ?? "", date) }
        for review in isOpen ? object["reviews"] as? [[String: Any]] ?? [] : [] {
            guard let name = login(review), let date = review["submittedAt"] as? String else { continue }
            hear(name, at: date)
            guard name != owner, let state = (review["state"] as? String)?.uppercased(),
                  ["APPROVED", "CHANGES_REQUESTED", "DISMISSED"].contains(state),
                  date >= opinions[name]?.date ?? "" else { continue }
            if opinions[name] == nil { order.append(name) }
            opinions[name] = (state, date)
        }
        for comment in object["comments"] as? [[String: Any]] ?? [] {
            guard let name = login(comment), let date = comment["createdAt"] as? String else { continue }
            hear(name, at: date)
        }
        let listed = (object["latestReviews"] as? [[String: Any]]).map { Set($0.compactMap(login)) }
        let replied = owner.flatMap { heard[$0] } ?? ""
        requesters = order.filter { opinions[$0]?.state == "CHANGES_REQUESTED" }
        answered = requesters.filter { name in
            listed?.contains(name) == false || replied > heard[name] ?? ""
        }
    }
}

enum GitHubPullRequestStatus {
    static let fields = "number,url,state,isDraft,reviewDecision,statusCheckRollup,title," + PullRequestReviewTurn.fields

    static func parse(_ data: Data, source: TaskPullRequest.Source) -> TaskPullRequest? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let number = object["number"] as? Int, number > 0,
              let text = object["url"] as? String, let url = URL(string: text) else { return nil }
        let state: TaskPullRequest.State?
        switch (object["state"] as? String)?.uppercased() {
        case "OPEN": state = (object["isDraft"] as? Bool) == true ? .draft : .open
        case "MERGED": state = .merged
        case "CLOSED": state = .closed
        default: state = nil
        }
        let review: TaskPullRequest.Review? = switch (object["reviewDecision"] as? String)?.uppercased() {
        case "CHANGES_REQUESTED": PullRequestReviewTurn(object).isReviewers ? .awaitingReview : .changesRequested
        case "APPROVED": .approved
        default: nil
        }
        return TaskPullRequest(number: number, url: url, repository: nil, source: source, state: state,
                               checks: checks(object["statusCheckRollup"] as? [[String: Any]] ?? []),
                               review: review, title: (object["title"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }

    static func checks(_ rollup: [[String: Any]]) -> TaskPullRequest.Checks? {
        var sawFailure = false
        var sawPending = false
        var sawAny = false
        for check in rollup {
            let value: String
            if check["__typename"] as? String == "StatusContext" || (check["status"] == nil && check["state"] != nil) {
                value = (check["state"] as? String ?? "").uppercased()
            } else {
                let status = (check["status"] as? String ?? "").uppercased()
                value = status == "COMPLETED" ? (check["conclusion"] as? String ?? "").uppercased() : status
            }
            sawAny = true
            switch value {
            case "SUCCESS", "NEUTRAL", "SKIPPED":
                break
            case "FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE":
                sawFailure = true
            default:
                sawPending = true
            }
        }
        guard sawAny else { return nil }
        return sawFailure ? .failing : sawPending ? .pending : .passing
    }
}
