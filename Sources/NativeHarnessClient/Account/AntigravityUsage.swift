import Foundation
import YardletRemote

enum AntigravityUsage {
    static let subcommandMinimum = "1.5.22"
    static let subcommandArguments = ["usage", "--json"]
    static let printArguments = ["--print", "/usage", "--output-format", "json"]

    static func arguments(forVersion version: String?) -> [String] {
        guard let version, let parsed = HarnessRuntimeVersion(version),
              let minimum = HarnessRuntimeVersion(subcommandMinimum), parsed.isAtLeast(minimum) else {
            return printArguments
        }
        return subcommandArguments
    }

    static func metrics(fromOutput output: String) -> [AccountUsageMetric]? {
        guard let value = answer(in: output), value["status"]?.stringValue == "SUCCESS",
              let groups = value["command"]?["data"]?["groups"]?.arrayValue else { return nil }
        let rows = groups.flatMap { group -> [AccountUsageMetric] in
            let name = group["name"]?.stringValue.map(shortName)
            return (group["buckets"]?.arrayValue ?? []).compactMap { bucket in
                guard bucket["disabled"]?.boolValue != true, let id = bucket["id"]?.stringValue,
                      let remaining = bucket["remaining_fraction"]?.doubleValue, remaining.isFinite else { return nil }
                let left = min(max(remaining, 0), 1)
                let minutes = windowMinutes(bucket["window"]?.stringValue)
                    ?? windowMinutes(id.split(separator: "-").last.map(String.init))
                let window = HarnessAccountBroker.usageWindowLabel(
                    minutes: minutes, fallback: bucket["name"]?.stringValue ?? L10n.string("Usage"))
                return AccountUsageMetric(
                    id: "antigravity:\(id)", label: name.map { "\($0) · \(window)" } ?? window,
                    usedFraction: 1 - left, detail: UsageLimitRemaining(fraction: left).text,
                    resetsAt: bucket["reset_time"]?.stringValue.flatMap(date), evidence: .exactQuota,
                    windowMinutes: minutes, modelGroup: name)
            }
        }
        return rows.isEmpty ? nil : rows
    }

    private static func answer(in output: String) -> JSONValue? {
        let decode = { (text: Substring) in try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }
        if let whole = decode(Substring(output.trimmingCharacters(in: .whitespacesAndNewlines))) { return whole }
        return output.split(whereSeparator: \.isNewline).reversed()
            .first { $0.hasPrefix("{") }.flatMap(decode)
    }

    private static func shortName(_ group: String) -> String {
        let trimmed = group.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasSuffix(" models") else { return trimmed }
        return String(trimmed.dropLast(" models".count))
    }

    private static func windowMinutes(_ window: String?) -> Double? {
        guard let window = window?.lowercased() else { return nil }
        switch window {
        case "weekly": return 10_080
        case "daily": return 1_440
        default: break
        }
        guard let count = Int(window.dropLast()), count > 0 else { return nil }
        switch window.last {
        case "h": return Double(count) * 60
        case "d": return Double(count) * 1_440
        default: return nil
        }
    }

    private static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }
}
