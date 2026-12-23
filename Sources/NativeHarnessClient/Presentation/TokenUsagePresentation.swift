import Foundation

struct TokenUsageBreakdownBars {
    private let usesCost: Bool
    private let peak: Double

    init(_ rows: [TokenUsageRow]) {
        let usesCost = rows.contains { $0.amount.cost != nil }
        self.usesCost = usesCost
        let values = rows.map { usesCost ? $0.amount.cost ?? 0 : Double($0.amount.total) }
        peak = max(values.max() ?? 0, 0.000_001)
    }

    func share(_ row: TokenUsageRow) -> Double? {
        if usesCost { return row.amount.cost.map { $0 / peak } }
        return Double(row.amount.total) / peak
    }
}

struct TokenUsageDayScale {
    let usesCost: Bool
    let peak: Double

    init(_ days: [TokenUsageDay]) {
        let usesCost = days.contains { $0.amount.cost != nil }
        self.usesCost = usesCost
        peak = max(days.map { Self.value($0, usesCost: usesCost) }.max() ?? 0, 1)
    }

    var peakText: String { usesCost ? TokenUsageFormat.cost(peak) : TokenUsageFormat.tokens(Int64(peak)) }

    func share(_ day: TokenUsageDay) -> Double { Self.value(day, usesCost: usesCost) / peak }

    private static func value(_ day: TokenUsageDay, usesCost: Bool) -> Double {
        usesCost ? day.amount.cost ?? 0 : Double(day.amount.total)
    }
}

struct TokenUsageClosestLimit: Equatable, Sendable {
    let line: TokenUsageLimitLine
    let metric: AccountUsageMetric

    var name: String { "\(line.address) · \(metric.label)" }
    var runsOutAt: Date? { line.runsOutAt[metric.id] }

    static func closest(_ lines: [TokenUsageLimitLine], limit: Int) -> [TokenUsageClosestLimit] {
        let all = lines.flatMap { line in line.windows.map { TokenUsageClosestLimit(line: line, metric: $0) } }
        func left(_ limit: TokenUsageClosestLimit) -> Double {
            AccountLimitWindow(metric: limit.metric).remainingPercent ?? 100
        }
        return Array(all.sorted { lhs, rhs in
            switch (lhs.runsOutAt, rhs.runsOutAt) {
            case let (l?, r?): l < r
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): left(lhs) < left(rhs)
            }
        }.prefix(limit))
    }
}

extension TokenUsageDay {
    var line: String {
        let date = start.formatted(.dateTime.month(.abbreviated).day().weekday(.abbreviated))
        var parts = [date, L10n.format("%@ tokens", TokenUsageFormat.tokens(amount.total))]
        if let cost = amount.cost { parts.append(L10n.format("%@ API equivalent", TokenUsageFormat.cost(cost))) }
        return parts.joined(separator: " · ")
    }
}

extension TokenUsageKind {
    func color(dark: Bool) -> Int {
        switch (self, dark) {
        case (.cacheRead, false): 0x86B6EF
        case (.freshInput, false): 0x3987E5
        case (.cacheWrite, false): 0x1C5CAB
        case (.output, false): 0x0D366B
        case (.cacheRead, true): 0x184F95
        case (.freshInput, true): 0x2A78D6
        case (.cacheWrite, true): 0x6DA7EC
        case (.output, true): 0xB7D3F6
        }
    }
}

extension TokenUsagePrices {
    static var footnote: String {
        let tables = tables.map { table in
            let copied = (try? Date(table.copied, strategy: .iso8601.year().month().day()))
                .map { $0.formatted(date: .numeric, time: .omitted) } ?? table.copied
            return "\(table.provider) \(copied)"
        }.joined(separator: ", ")
        return L10n.format("API equivalent is an estimate at public API prices (%@), not what a subscription pays.", tables)
    }
}
