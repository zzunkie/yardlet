import Foundation

enum SidebarTaskStatus: Equatable, Sendable {
    case awaitingApproval
    case needsInput
    case waitingInBrowser
    case failed(message: String?)
    case usageLimit(HarnessRateLimit)
    case running
    case reconnecting
    case unread

    var urgency: Int {
        switch self {
        case .awaitingApproval: 0
        case .needsInput: 1
        case .waitingInBrowser: 2
        case .failed: 3
        case .usageLimit: 4
        case .running: 5
        case .reconnecting: 6
        case .unread: 7
        }
    }

    var accessibilityName: String {
        switch self {
        case .awaitingApproval: L10n.string("Needs approval")
        case .needsInput: L10n.string("Needs answer")
        case .waitingInBrowser: L10n.string("Waiting in the browser")
        case let .failed(message):
            L10n.string(message.map(ProviderSignIn.asksToSignIn) == true ? "Not signed in" : "Task encountered a system error")
        case let .usageLimit(limit): ProviderNoticeText.limitHeadline(limit)
        case .running: L10n.string("Running")
        case .reconnecting: L10n.string("Reconnecting")
        case .unread: L10n.string("Unread response")
        }
    }

    var help: String {
        switch self {
        case let .failed(message?) where ProviderSignIn.asksToSignIn(message):
            return ProviderSignIn.prompt
        case let .failed(message?):
            let summary = TranscriptRecoveryProjection.errorSummary(message)
            return summary.isEmpty ? accessibilityName : accessibilityName + "\n" + summary
        case let .usageLimit(limit):
            return [accessibilityName, ProviderNoticeText.limitReset(limit)].compactMap { $0 }.joined(separator: "\n")
        default:
            return accessibilityName
        }
    }
}

enum SidebarRowTrailingItem: Equatable, Sendable {
    case scheduled
    case worktree
    case pullRequest(TaskPullRequestRowMark)
    case cpu(Int)
    case status(SidebarTaskStatus)
}

enum SidebarCPUWords {
    static func help(_ percent: Int) -> String {
        L10n.format("Processes are using %lld%% CPU (10-second average)", percent)
    }

    static func spoken(_ percent: Int) -> String { L10n.format("CPU %lld%%", percent) }
}

enum SidebarTaskIndicatorProjection {
    static func status(
        of session: SessionRecord,
        detail: TaskAttentionDetail? = nil,
        isShellBusy: Bool = false
    ) -> SidebarTaskStatus? {
        if let request = TaskAttentionProjection.waitingRequest(of: session, detail: detail) {
            return request == .input ? .needsInput : .awaitingApproval
        }
        if detail?.browserWait != nil { return .waitingInBrowser }
        if session.status == .running || isShellBusy { return .running }
        if detail?.isReconnecting == true { return .reconnecting }
        if let limit = detail?.usageLimit { return .usageLimit(limit) }
        if session.status == .failed || session.completionState == .failed {
            return .failed(message: detail?.errorMessage)
        }
        if session.hasUnreadUpdate { return .unread }
        return nil
    }

    static func summary(of sessions: [SessionRecord], details: [UUID: TaskAttentionDetail] = [:],
                        shellBusy: Set<UUID> = []) -> SidebarTaskStatus? {
        sessions
            .compactMap { status(of: $0, detail: details[$0.id], isShellBusy: shellBusy.contains($0.id)) }
            .min { $0.urgency < $1.urgency }
    }

    static func trailingItems(
        isScheduledRun: Bool = false,
        isWorktree: Bool = false,
        pullRequest: TaskPullRequestRowMark? = nil,
        cpuPercent: Int? = nil,
        status: SidebarTaskStatus?
    ) -> [SidebarRowTrailingItem] {
        var items: [SidebarRowTrailingItem] = []
        if isScheduledRun { items.append(.scheduled) }
        if isWorktree { items.append(.worktree) }
        if let pullRequest { items.append(.pullRequest(pullRequest)) }
        if let cpuPercent { items.append(.cpu(cpuPercent)) }
        if let status { items.append(.status(status)) }
        return items
    }

    static func cpuPercent(for taskIDs: some Sequence<UUID>, busyCPU: [UUID: Int]) -> Int? {
        guard !busyCPU.isEmpty else { return nil }
        var total: Int?
        for id in taskIDs {
            if let percent = busyCPU[id] { total = (total ?? 0) + percent }
        }
        return total
    }
}
