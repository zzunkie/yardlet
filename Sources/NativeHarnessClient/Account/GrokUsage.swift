import Foundation
import YardletRemote

enum GrokUsage {
    static let arguments = ["usage", "--json"]
    static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    static func metrics(fromOutput output: String, exitCode: Int32, calendar: Calendar = utcCalendar) -> [AccountUsageMetric]? {
        guard exitCode == 0, let value = answer(in: output), let billing = billing(in: value, depth: 0) else { return nil }
        var rows: [AccountUsageMetric] = []
        if let percent = number(billing, "creditUsagePercent", "credit_usage_percent"), percent.isFinite {
            let used = min(max(percent / 100, 0), 1)
            rows.append(AccountUsageMetric(
                id: "grok:monthly", label: L10n.string("Monthly limit"), usedFraction: used,
                detail: UsageLimitRemaining(usedFraction: used).text,
                resetsAt: periodStart(billing).flatMap { calendar.date(byAdding: .month, value: 1, to: $0) },
                evidence: .exactQuota))
        }
        if let cap = number(billing, "onDemandCap", "on_demand_cap"), cap.isFinite, cap > 0,
           let spent = number(billing, "onDemandUsed", "on_demand_used"), spent.isFinite {
            let used = min(max(spent / cap, 0), 1)
            rows.append(AccountUsageMetric(
                id: "grok:on-demand", label: L10n.string("On-demand spending"), usedFraction: used,
                detail: UsageLimitRemaining(usedFraction: used).text, resetsAt: nil, evidence: .exactQuota))
        }
        return rows.isEmpty ? nil : rows
    }

    private static func answer(in output: String) -> JSONValue? {
        let decode = { (text: Substring) in try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }
        if let whole = decode(Substring(output.trimmingCharacters(in: .whitespacesAndNewlines))) { return whole }
        if let line = output.split(whereSeparator: \.isNewline).reversed().first(where: { $0.hasPrefix("{") }),
           let value = decode(line) { return value }
        guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}"), start < end else { return nil }
        return decode(output[start...end])
    }

    private static func billing(in value: JSONValue, depth: Int) -> [String: JSONValue]? {
        guard let object = value.objectValue else { return nil }
        let markers = ["creditUsagePercent", "credit_usage_percent", "onDemandCap", "on_demand_cap"]
        if markers.contains(where: { object[$0].map { $0 != .null } ?? false }) { return object }
        guard depth < 3 else { return nil }
        return object.sorted { $0.key < $1.key }.lazy.compactMap { billing(in: $0.value, depth: depth + 1) }.first
    }

    private static func number(_ object: [String: JSONValue], _ keys: String...) -> Double? {
        for key in keys {
            switch object[key] {
            case let .string(text)?: if let value = Double(text) { return value }
            case let value?: if let number = value.doubleValue { return number }
            case nil: continue
            }
        }
        return nil
    }

    private static func periodStart(_ object: [String: JSONValue]) -> Date? {
        switch object["billingPeriodStart"] ?? object["billing_period_start"] {
        case let .string(text)?:
            if let seconds = Double(text) { return epoch(seconds) }
            let formatter = ISO8601DateFormatter()
            for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds],
                                                         [.withFullDate]] {
                formatter.formatOptions = options
                if let date = formatter.date(from: text) { return date }
            }
            return nil
        case let value?: return value.doubleValue.flatMap(epoch)
        case nil: return nil
        }
    }

    private static func epoch(_ value: Double) -> Date? {
        guard value.isFinite, value > 0 else { return nil }
        return Date(timeIntervalSince1970: value > 100_000_000_000 ? value / 1_000 : value)
    }
}
