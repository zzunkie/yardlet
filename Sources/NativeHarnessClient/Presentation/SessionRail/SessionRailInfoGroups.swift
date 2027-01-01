import Foundation
import YardletRemote

enum SessionRailInfoGroup: String, CaseIterable, Identifiable, Sendable {
    case previews
    case work
    case running
    case outputs
    case suggestions
    case harness

    var id: String { rawValue }

    var kinds: [SessionRailCardKind] {
        switch self {
        case .previews: [.preview]
        case .work: [.progress, .environment, .changes]
        case .running: [.agents, .backgroundTasks]
        case .outputs: [.outputs]
        case .suggestions: [.suggestions]
        case .harness: [.settings, .connectors, .usage, .context]
        }
    }

    var title: String {
        switch self {
        case .previews: L10n.string("Preview")
        case .work: L10n.string("Changes")
        case .running: L10n.string("Background tasks")
        case .outputs: L10n.string("Outputs")
        case .suggestions: L10n.string("Suggested tasks")
        case .harness: L10n.string("Usage")
        }
    }

    var showsTitle: Bool { self == .running || self == .outputs }

    var canHide: Bool { kinds.allSatisfy(\.canHide) }

    static func titleLeading(inset: CGFloat, icon: CGFloat, gap: CGFloat, scale: CGFloat) -> CGFloat {
        inset + icon * scale + gap
    }

    static func ordered(_ preferences: SessionRailPreferences) -> [SessionRailInfoGroup] {
        let order = preferences.resolvedOrder
        guard order != SessionRailCardKind.defaultOrder else { return allCases }
        func rank(_ group: SessionRailInfoGroup) -> Int {
            group.kinds.compactMap { order.firstIndex(of: $0) }.min() ?? order.count
        }
        return allCases.enumerated().sorted { a, b in
            let x = rank(a.element), y = rank(b.element)
            return x != y ? x < y : a.offset < b.offset
        }.map(\.element)
    }
}

extension SessionRailPreferences {
    func isHidden(_ group: SessionRailInfoGroup) -> Bool { group.canHide && group.kinds.allSatisfy(isHidden) }

    mutating func setHidden(_ group: SessionRailInfoGroup, _ isHidden: Bool) {
        group.kinds.forEach { setHidden($0, isHidden) }
    }

    mutating func move(_ group: SessionRailInfoGroup, by offset: Int, among shown: [SessionRailInfoGroup]) {
        guard offset != 0, let index = shown.firstIndex(of: group), shown.indices.contains(index + offset) else { return }
        let neighbor = shown[index + offset]
        var groups = SessionRailInfoGroup.ordered(self).filter { $0 != group }
        guard let at = groups.firstIndex(of: neighbor) else { return }
        groups.insert(group, at: offset < 0 ? at : at + 1)
        let kinds = groups.flatMap(\.kinds)
        for kind in kinds + resolvedOrder.filter({ !kinds.contains($0) }) { move(kind, before: nil) }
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
        var remaining: UsageLimitRemaining
        var resetsAt: Date?

        var label: String { SessionRailContent.shortWindowName(name) }
        var fraction: Double { remaining.fraction }
        var text: String { remaining.text }
        var isLow: Bool { remaining.isLow }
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
            window.remaining.map { Limit(id: window.id, name: window.name, remaining: $0, resetsAt: window.resetsAt) }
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

    var showsConnectorsInfo: Bool { connectors != nil && receivesYardletTools }

    var infoUsage: SessionRailInfoUsage { SessionRailInfoUsage.make(self) }

    func hasInfo(_ group: SessionRailInfoGroup) -> Bool {
        switch group {
        case .work, .harness: true
        default: group.kinds.contains { has($0) }
        }
    }

    func infoGroups(_ preferences: SessionRailPreferences) -> [SessionRailInfoGroup] {
        SessionRailInfoGroup.ordered(preferences).filter { hasInfo($0) && !preferences.isHidden($0) }
    }
}

enum SessionRailAccountLabel {
    static func label(_ choice: AccountChoice, among choices: [AccountChoice]) -> String {
        var others = choices
        if let index = others.firstIndex(of: choice) { others.remove(at: index) }
        let title = choice.title
        guard let local = localPart(title) else { return choice.fullTitle }
        let sharesLocal = others.contains { other in
            other.title.caseInsensitiveCompare(title) != .orderedSame
                && localPart(other.title)?.caseInsensitiveCompare(local) == .orderedSame
        }
        let base = sharesLocal ? title : local
        let sharesEmail = others.contains { $0.title.caseInsensitiveCompare(title) == .orderedSame }
        guard sharesEmail, let organization = choice.organizationTitle else { return base }
        return "\(base) (\(organization))"
    }

    static func label(named name: String, among choices: [AccountChoice]) -> String {
        guard let choice = choices.first(where: { $0.fullTitle == name }) else { return name }
        return label(choice, among: choices)
    }

    private static func localPart(_ title: String) -> String? {
        guard let at = title.firstIndex(of: "@"), at != title.startIndex else { return nil }
        return String(title[..<at])
    }
}
