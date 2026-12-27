import Foundation

struct TaskPullRequestBadge: Equatable, Sendable {
    enum Glyph: Equatable, Sendable {
        case pullRequest
        case merged
        case approved
        case changesRequested
        case awaitingReview
        case checksFailing

        var systemName: String {
            switch self {
            case .pullRequest: "arrow.triangle.pull"
            case .merged: "arrow.triangle.merge"
            case .approved: "checkmark.circle"
            case .changesRequested: "xmark.circle"
            case .awaitingReview: "person.crop.circle.badge.clock"
            case .checksFailing: "exclamationmark.circle"
            }
        }
    }

    enum Tone: Equatable, Sendable {
        case neutral
        case success
        case pending
        case failure
        case merged
    }

    let number: Int
    let url: URL
    let glyph: Glyph
    let tone: Tone
    let checksTone: Tone?
    let title: String
    let facts: [String]

    init(_ pullRequest: TaskPullRequest) {
        number = pullRequest.number
        url = pullRequest.url
        title = L10n.format("PR #%@", String(pullRequest.number))
        switch pullRequest.state {
        case nil:
            (glyph, tone) = (.pullRequest, .neutral)
        case .draft:
            (glyph, tone) = (.pullRequest, .neutral)
        case .merged:
            (glyph, tone) = (.merged, .merged)
        case .closed:
            (glyph, tone) = (.pullRequest, .failure)
        case .open:
            switch pullRequest.review {
            case .changesRequested: (glyph, tone) = (.changesRequested, .failure)
            case .awaitingReview: (glyph, tone) = (.awaitingReview, .neutral)
            case .approved: (glyph, tone) = (.approved, .success)
            case nil: (glyph, tone) = (.pullRequest, .success)
            }
        }
        let showsChecks = pullRequest.state == .open || pullRequest.state == .draft
        checksTone = showsChecks ? pullRequest.checks.map {
            switch $0 {
            case .passing: .success
            case .pending: .pending
            case .failing: .failure
            }
        } : nil
        var facts: [String] = []
        if let state = pullRequest.state { facts.append(Self.label(state)) }
        if showsChecks, let checks = pullRequest.checks { facts.append(Self.label(checks)) }
        if pullRequest.state == .open || pullRequest.state == .draft, let review = pullRequest.review {
            facts.append(Self.label(review))
        }
        self.facts = facts
        repository = pullRequest.repository
        subject = pullRequest.title
    }

    private let repository: String?
    let subject: String?

    var menuTitle: String { ([title, subject].compactMap { $0 } + facts).joined(separator: " · ") }

    var help: String {
        let place = repository.map { "\($0) #\(number)" } ?? title
        return place + "\n" + ([L10n.string("Pull request")] + facts).joined(separator: " · ")
    }

    var accessibilityLabel: String { L10n.format("Pull request #%@", String(number)) }
    var accessibilityValue: String { facts.joined(separator: ", ") }

    static func label(_ state: TaskPullRequest.State) -> String {
        switch state {
        case .open: L10n.string("Pull request state open")
        case .draft: L10n.string("Pull request state draft")
        case .merged: L10n.string("Pull request state merged")
        case .closed: L10n.string("Pull request state closed")
        }
    }

    static func label(_ checks: TaskPullRequest.Checks) -> String {
        switch checks {
        case .passing: L10n.string("Checks passing")
        case .failing: L10n.string("Checks failing")
        case .pending: L10n.string("Checks running")
        }
    }

    static func label(_ review: TaskPullRequest.Review) -> String {
        switch review {
        case .changesRequested: L10n.string("Changes requested")
        case .awaitingReview: L10n.string("Waiting for review")
        case .approved: L10n.string("Pull request review approved")
        }
    }
}

struct TaskPullRequestRowMark: Equatable, Sendable {
    let number: Int
    let url: URL
    let glyph: TaskPullRequestBadge.Glyph
    let tone: TaskPullRequestBadge.Tone
    let help: String
    let accessibilityName: String
    var openTitle: String { L10n.format("Open pull request #%@", String(number)) }

    init?(_ pullRequest: TaskPullRequest) {
        guard pullRequest.state != nil else { return nil }
        let badge = TaskPullRequestBadge(pullRequest)
        number = pullRequest.number
        url = pullRequest.url
        if pullRequest.checks == .failing, badge.glyph != .changesRequested,
           pullRequest.state == .open || pullRequest.state == .draft {
            (glyph, tone) = (.checksFailing, .failure)
        } else {
            (glyph, tone) = (badge.glyph, badge.tone)
        }
        help = ([badge.title] + badge.facts).joined(separator: " · ")
        accessibilityName = ([badge.accessibilityLabel] + badge.facts).joined(separator: ", ")
    }
}

struct SidebarMergedNestedTasks: Equatable, Sendable {
    let taskIDs: [UUID]

    init?(nested: [UUID], pullRequest: (UUID) -> TaskPullRequest?, isHeld: (UUID) -> Bool) {
        let merged = nested.filter { pullRequest($0)?.state == .merged && !isHeld($0) }
        guard !merged.isEmpty else { return nil }
        taskIDs = merged
    }

    var title: String {
        taskIDs.count == 1 ? L10n.string("Archive 1 task with a merged pull request…")
            : L10n.format("Archive %lld tasks with merged pull requests…", Int64(taskIDs.count))
    }

    static let listedTitleLimit = 8

    static func confirmationList(_ titles: [String]) -> String {
        let listed = titles.count > listedTitleLimit + 1 ? Array(titles.prefix(listedTitleLimit)) : titles
        var lines = listed.map { "• " + $0 }
        if listed.count < titles.count {
            lines.append(L10n.format("and %lld more", Int64(titles.count - listed.count)))
        }
        return lines.joined(separator: "\n")
    }
}

enum NewTaskFolderConflict {
    static func runningTask(
        in folder: URL?, isInRepository: Bool, startsInNewWorktree: Bool, startsChat: Bool,
        sessions: [SessionRecord]
    ) -> SessionRecord? {
        guard let folder, isInRepository, !startsInNewWorktree, !startsChat else { return nil }
        let key = ProjectSidebarPresentation.folderKey(for: folder)
        return sessions.first { session in
            (session.status == .running || session.status == .waitingForApproval)
                && ProjectSidebarPresentation.folderKey(for: session.workspaceURL) == key
        }
    }
}
