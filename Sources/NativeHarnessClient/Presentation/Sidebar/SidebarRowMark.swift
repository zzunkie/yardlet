import Foundation

enum SidebarRowMark: Equatable, Sendable {
    case needsAnswer
    case blocked
    case newReply
    case running

    var title: String {
        switch self {
        case .needsAnswer: L10n.string("Needs answer")
        case .blocked: L10n.string("Blocked")
        case .newReply: L10n.string("Unread response")
        case .running: L10n.string("Running")
        }
    }

    var showsWords: Bool { self == .needsAnswer || self == .blocked }
}

enum SidebarRowMarkProjection {
    static func mark(
        of session: SessionRecord,
        detail: TaskAttentionDetail? = nil,
        isShellBusy: Bool = false,
        pullRequest: TaskPullRequestRowMark? = nil
    ) -> SidebarRowMark? {
        if TaskAttentionProjection.waitingRequest(of: session, detail: detail) != nil || detail?.browserWait != nil {
            return .needsAnswer
        }
        if isBlocked(session, detail: detail, pullRequest: pullRequest) { return .blocked }
        if session.hasUnreadUpdate { return .newReply }
        if session.status == .running || isShellBusy { return .running }
        return nil
    }

    static func mark(
        of sessions: [SessionRecord],
        details: [UUID: TaskAttentionDetail] = [:],
        shellBusy: Set<UUID> = []
    ) -> SidebarRowMark? {
        sessions
            .compactMap { mark(of: $0, detail: details[$0.id], isShellBusy: shellBusy.contains($0.id)) }
            .min { rank($0) < rank($1) }
    }

    static func mark(_ own: SidebarRowMark?, with pullRequest: TaskPullRequestRowMark?) -> SidebarRowMark? {
        own != .needsAnswer && blocks(pullRequest) ? .blocked : own
    }

    static func blocks(_ pullRequest: TaskPullRequestRowMark?) -> Bool {
        pullRequest?.glyph == .checksFailing || pullRequest?.glyph == .changesRequested
    }

    private static func isBlocked(_ session: SessionRecord, detail: TaskAttentionDetail?,
                                  pullRequest: TaskPullRequestRowMark?) -> Bool {
        session.status == .failed || session.completionState == .failed || detail?.usageLimit != nil
            || detail?.isReconnecting == true || blocks(pullRequest)
    }

    private static func rank(_ mark: SidebarRowMark) -> Int {
        switch mark {
        case .needsAnswer: 0
        case .blocked: 1
        case .newReply: 2
        case .running: 3
        }
    }
}
