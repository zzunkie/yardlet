import Foundation

enum RailInfoSection: String, CaseIterable, Sendable {
    case preview, progress, place, changes, running, outputs, suggestions, account, limits, connectors, usage

    static func shown(in group: SessionRailInfoGroup, of content: SessionRailContent, folds: SessionRailFolds) -> [Self] {
        switch group {
        case .previews: [.preview]
        case .work:
            (content.progress?.plan.steps.isEmpty == false ? [.progress] : []) + [.place]
                + (content.changes.map(hasRows) == true ? [.changes] : [])
        case .running: [.running]
        case .outputs: [.outputs]
        case .suggestions: [.suggestions]
        case .harness:
            [.account] + (content.usage?.windows.isEmpty == false ? [.limits] : [])
                + (content.connectors != nil && !folds.isFolded(.connectors) ? [.connectors] : [])
                + (hasUsageDetails(content) && !folds.isFolded(.usage) ? [.usage] : [])
        }
    }

    static func hasUsageDetails(_ content: SessionRailContent) -> Bool {
        let usage = content.infoUsage
        return usage.limits.contains { $0.resetsAt != nil } || !usage.tokens.isEmpty || usage.costUSD != nil
            || content.usage?.checkedAt != nil
    }

    static func opening(_ detail: SessionRailCardKind, _ isOpen: Bool, in folds: SessionRailFolds) -> SessionRailFolds {
        var next = folds
        if isOpen { for other in [SessionRailCardKind.connectors, .usage] { next.setFolded(other, true) } }
        next.setFolded(detail, !isOpen)
        return next
    }

    private static func hasRows(_ changes: SessionRailContent.Changes) -> Bool {
        changes.summary.map { !$0.isEmpty } == true || changes.pullRequest != nil || !changes.otherPullRequests.isEmpty
    }

    @MainActor
    func isSame(_ a: RailFeed.Reading, _ b: RailFeed.Reading) -> Bool {
        let (left, right) = (a.content, b.content)
        switch self {
        case .preview: return RailCards.isSame(.preview, a, b)
        case .progress: return left.progress == right.progress && left.isWorking == right.isWorking
        case .place: return left.environment == right.environment
        case .changes: return RailCards.isSame(.changes, a, b)
        case .running: return RailCards.isSame(.agents, a, b) && RailCards.isSame(.backgroundTasks, a, b)
        case .outputs: return RailCards.isSame(.outputs, a, b)
        case .suggestions: return RailCards.isSame(.suggestions, a, b)
        case .account:
            return AccountFacts(left) == AccountFacts(right)
        case .limits: return left.usage == right.usage
        case .connectors: return left.connectors == right.connectors
        case .usage:
            let (old, new) = (left.infoUsage, right.infoUsage)
            return old.limits == new.limits && old.tokens == new.tokens && old.costUSD == new.costUSD
                && left.usage?.checkedAt == right.usage?.checkedAt
        }
    }
}

private struct AccountFacts: Equatable {
    let harness: HarnessKind
    let name: String?
    let label: String?
    let hasConnectors: Bool
    let hasDetails: Bool

    init(_ content: SessionRailContent) {
        harness = content.environment.harness
        name = content.settings?.accountName
        label = content.settings?.accountLabel
        hasConnectors = content.connectors != nil
        hasDetails = RailInfoSection.hasUsageDetails(content)
    }
}
