import Foundation

enum SessionRailInfoGroup: String, CaseIterable, Identifiable, Sendable {
    case changes
    case progress
    case running
    case suggestions
    case outputs
    case place
    case settings
    case usage

    var id: String { rawValue }

    var kinds: [SessionRailCardKind] {
        switch self {
        case .changes: [.changes]
        case .progress: [.progress]
        case .running: [.agents, .backgroundTasks]
        case .suggestions: [.suggestions]
        case .outputs: [.preview, .outputs]
        case .place: [.environment]
        case .settings: [.settings, .connectors]
        case .usage: [.context, .usage]
        }
    }

    var title: String {
        switch self {
        case .changes: L10n.string("Changes")
        case .progress: L10n.string("Progress")
        case .running: L10n.string("Running together")
        case .suggestions: L10n.string("Suggested tasks")
        case .outputs: L10n.string("Outputs")
        case .place: L10n.string("Where it runs")
        case .settings: L10n.string("Settings")
        case .usage: L10n.string("Usage")
        }
    }
}

struct SessionRailInfoFolds: Equatable, Sendable {
    private var folded: Set<SessionRailInfoGroup> = []

    func isFolded(_ group: SessionRailInfoGroup) -> Bool { folded.contains(group) }

    mutating func toggle(_ group: SessionRailInfoGroup) {
        if folded.remove(group) == nil { folded.insert(group) }
    }

    mutating func setAll(folded isFolded: Bool) {
        folded = isFolded ? Set(SessionRailInfoGroup.allCases) : []
    }
}

struct SessionRailInfoUsage: Equatable, Sendable {
    struct Context: Equatable, Sendable {
        var usedTokens: UInt64
        var fraction: Double?
    }

    struct Limit: Equatable, Sendable, Identifiable {
        var id: String
        var name: String
        var fraction: Double
        var resetsAt: Date?
    }

    struct Tokens: Equatable, Sendable, Identifiable {
        var id: String { label }
        var label: String
        var tokens: UInt64
    }

    var context: Context?
    var limits: [Limit] = []
    var tokens: [Tokens] = []
    var costUSD: Double?

    var isEmpty: Bool { context == nil && limits.isEmpty && tokens.isEmpty && costUSD == nil }

    static func make(_ content: SessionRailContent) -> SessionRailInfoUsage {
        var usage = SessionRailInfoUsage()
        if let used = content.context?.usedTokens ?? content.contextUsage?.contextUsedTokens {
            usage.context = Context(usedTokens: used, fraction: content.context?.fraction)
        }
        usage.limits = (content.usage?.windows ?? []).compactMap { window in
            window.usedPercent.map { Limit(id: window.id, name: window.name, fraction: min(max($0 / 100, 0), 1),
                                           resetsAt: window.resetsAt) }
        }
        usage.tokens = content.usageBreakdowns.compactMap { breakdown in
            breakdown.total.map { Tokens(label: breakdown.reportedTitle, tokens: $0) }
        }
        usage.costUSD = content.contextUsage?.totalCostUSD
        return usage
    }
}

private extension ComposerUsageBreakdown {
    var reportedTitle: String { title == L10n.string("Usage") ? L10n.string("Last reported") : title }
}

extension SessionRailContent {
    var receivesYardletTools: Bool { AgentToolInjectionRoute.route(for: environment.harness) != nil }

    var switchesAccountMidTask: Bool { TaskAccountSwitch.supports(environment.harness) }

    var hasInfoSettings: Bool {
        guard let settings else { return false }
        if case .selector? = settings.mode { return true }
        return settings.model != nil || settings.permission != nil || settings.accountName != nil
    }

    var showsConnectorsInfo: Bool { connectors != nil && receivesYardletTools }

    var infoUsage: SessionRailInfoUsage { SessionRailInfoUsage.make(self) }

    func hasInfo(_ group: SessionRailInfoGroup) -> Bool {
        switch group {
        case .settings: hasInfoSettings || showsConnectorsInfo
        case .usage: !infoUsage.isEmpty
        default: group.kinds.contains { has($0) }
        }
    }

    func infoGroups(_ preferences: SessionRailPreferences) -> [SessionRailInfoGroup] {
        SessionRailInfoGroup.allCases.filter { group in
            hasInfo(group) && !group.kinds.allSatisfy(preferences.isHidden)
        }
    }

    func infoTrailing(_ group: SessionRailInfoGroup) -> String? {
        switch group {
        case .progress: progress?.summary
        case .running:
            infoRunningCount > 0 ? String(infoRunningCount) : nil
        default: nil
        }
    }

    var infoRunningCount: Int {
        (agents?.agents.count ?? 0) + (backgroundTasks?.rows.count ?? 0) + backgroundTerminals.count
            + sessionJobs.count + schedules.count
    }
}
