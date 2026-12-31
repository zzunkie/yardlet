import Foundation

struct TokenUsageAmount: Equatable, Sendable {
    var freshInput: Int64 = 0
    var cacheWrite: Int64 = 0
    var cacheRead: Int64 = 0
    var output: Int64 = 0
    var requests: Int = 0
    var kindCost: [TokenUsageKind: Double] = [:]

    var cost: Double? { kindCost.isEmpty ? nil : kindCost.values.reduce(0, +) }

    var total: Int64 { freshInput + cacheWrite + cacheRead + output }

    mutating func add(_ other: TokenUsageAmount) {
        freshInput += other.freshInput
        cacheWrite += other.cacheWrite
        cacheRead += other.cacheRead
        output += other.output
        requests += other.requests
        kindCost.merge(other.kindCost, uniquingKeysWith: +)
    }

    var cacheReadShare: Double? {
        let input = freshInput + cacheWrite + cacheRead
        return input > 0 ? Double(cacheRead) / Double(input) : nil
    }
}

enum TokenUsageKind: CaseIterable, Identifiable, Sendable {
    case cacheRead, freshInput, cacheWrite, output

    var id: Self { self }

    var title: String {
        switch self {
        case .cacheRead: L10n.string("Cache reads")
        case .freshInput: L10n.string("New input")
        case .cacheWrite: L10n.string("Cache writes")
        case .output: L10n.string("Output")
        }
    }

    func tokens(in amount: TokenUsageAmount) -> Int64 {
        switch self {
        case .cacheRead: amount.cacheRead
        case .freshInput: amount.freshInput
        case .cacheWrite: amount.cacheWrite
        case .output: amount.output
        }
    }
}

struct TokenUsageDay: Identifiable, Equatable, Sendable {
    let start: Date
    var amount: TokenUsageAmount
    var id: Date { start }
}

struct TokenUsageRow: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    var detail: String? = nil
    var harness: HarnessKind? = nil
    var amount: TokenUsageAmount
}

enum TokenUsageGrouping: String, CaseIterable, Identifiable, Sendable {
    case model, project, task, account

    var id: Self { self }

    var title: String {
        switch self {
        case .model: L10n.string("Model")
        case .project: L10n.string("Project")
        case .task: L10n.string("Task")
        case .account: L10n.string("Account")
        }
    }
}

enum TokenUsageRange: String, CaseIterable, Identifiable, Sendable {
    case today, week, month

    var id: Self { self }

    var title: String {
        switch self {
        case .today: L10n.string("Today")
        case .week: L10n.string("7 days")
        case .month: L10n.string("30 days")
        }
    }

    var days: Int {
        switch self {
        case .today: 1
        case .week: 7
        case .month: 30
        }
    }
}

struct TokenUsageLimitLine: Identifiable, Equatable, Sendable {
    let id: String
    let account: String
    let address: String
    let harness: HarnessKind
    var windows: [AccountUsageMetric]
    var runsOutAt: [String: Date] = [:]
    var checkedAt: Date?

    func hasReset(now: Date = Date()) -> Bool {
        windows.contains { AccountLimitWindow(metric: $0).hasReset(since: checkedAt, now: now) }
    }
}

struct TokenUsageOverview {
    var days: [TokenUsageDay]
    var limits: [TokenUsageLimitLine]
    var updatedAt: Date
    var rows: (TokenUsageRange, TokenUsageGrouping) -> [TokenUsageRow] = { _, _ in [] }

    var today: TokenUsageAmount { days.last?.amount ?? TokenUsageAmount() }

    func amount(over range: TokenUsageRange) -> TokenUsageAmount {
        days.suffix(range.days).reduce(into: TokenUsageAmount()) { $0.add($1.amount) }
    }
}

enum TokenUsageFormat {
    static func tokens(_ value: Int64) -> String {
        Double(value).formatted(.number.notation(.compactName).precision(.significantDigits(1...3)))
    }

    static func cost(_ value: Double?) -> String {
        guard let value else { return "—" }
        let digits = value >= 100 ? 0 : 2
        return "$" + value.formatted(.number.precision(.fractionLength(digits)))
    }

    static func duration(_ interval: TimeInterval) -> String {
        let units: Set<Duration.UnitsFormatStyle.Unit> = interval >= 86_400 ? [.days, .hours] : [.hours, .minutes]
        return Duration.seconds(max(60, interval)).formatted(.units(allowed: units, width: .abbreviated, maximumUnitCount: 2))
    }

    static func today(_ amount: TokenUsageAmount) -> String {
        var parts = [L10n.format("%@ tokens today", tokens(amount.total))]
        if let cost = amount.cost { parts.append(L10n.format("%@ API equivalent", self.cost(cost))) }
        return parts.joined(separator: " · ")
    }

    static func lastWeek(_ amount: TokenUsageAmount) -> String {
        var parts = [L10n.format("%@ tokens in the last 7 days", tokens(amount.total))]
        if let cost = amount.cost { parts.append(L10n.format("%@ API equivalent", self.cost(cost))) }
        return parts.joined(separator: " · ")
    }

    static func percent(_ share: Double) -> String {
        let percent = share * 100
        if percent > 0, percent < 1 { return "<1%" }
        return percent.formatted(.number.precision(.fractionLength(0))) + "%"
    }
}
