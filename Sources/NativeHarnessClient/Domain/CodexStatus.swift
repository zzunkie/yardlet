import Foundation

struct CodexRateLimitWindow: Codable, Equatable, Sendable {
    var usedPercent: Double
    var windowDurationMinutes: Int64?
    var resetsAt: Int64?
}

struct CodexRateLimitSnapshot: Codable, Equatable, Sendable {
    var limitID: String?
    var limitName: String?
    var primary: CodexRateLimitWindow?
    var secondary: CodexRateLimitWindow?
}

struct CodexAccountRateLimits: Codable, Equatable, Sendable {
    var general: CodexRateLimitSnapshot?
    var models: [CodexRateLimitSnapshot] = []

    init(general: CodexRateLimitSnapshot?, models: [CodexRateLimitSnapshot] = []) {
        self.general = general
        self.models = models
    }

    init(response: JSONValue?) {
        let general = response?["rateLimits"].flatMap(Self.snapshot)
        let keyed = response?["rateLimitsByLimitId"]?.objectValue ?? [:]
        let generalID = general?.limitID ?? "codex"
        self.general = general ?? keyed[generalID].flatMap(Self.snapshot)
        models = keyed.filter { $0.key != generalID }.sorted { $0.key < $1.key }.compactMap { key, value in
            guard var snapshot = Self.snapshot(value),
                  let name = snapshot.limitName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty
            else { return nil }
            snapshot.limitName = name
            snapshot.limitID = snapshot.limitID ?? key
            return snapshot
        }
    }

    private static func snapshot(_ value: JSONValue) -> CodexRateLimitSnapshot? {
        guard value.objectValue != nil else { return nil }
        return CodexRateLimitSnapshot(
            limitID: value["limitId"]?.stringValue, limitName: value["limitName"]?.stringValue,
            primary: window(value["primary"]), secondary: window(value["secondary"]))
    }

    private static func window(_ value: JSONValue?) -> CodexRateLimitWindow? {
        guard let used = value?["usedPercent"]?.doubleValue, used.isFinite else { return nil }
        return CodexRateLimitWindow(
            usedPercent: used,
            windowDurationMinutes: value?["windowDurationMins"]?.doubleValue.map { Int64(saturating: $0) },
            resetsAt: value?["resetsAt"]?.doubleValue.map { Int64(saturating: $0) })
    }
}

struct CodexStatusReading: Equatable, Sendable {
    var rateLimits: CodexAccountRateLimits?
    var isReading = false
}

struct CodexStatusProjection: Equatable {
    static func covers(_ session: SessionRecord) -> Bool { session.harness == .codex }

    enum Row: Equatable {
        case identifiers(label: String, ids: [String])
        case value(label: String, text: String, metadata: String?)
        case rateLimit(label: String, remainingPercent: Double, text: String, metadata: String)
        case section(String)
        case spacer
    }

    struct Words: Equatable {
        var languageCode: String?
        var locale: Locale = .current

        func string(_ key: String) -> String {
            languageCode.map { L10n.string(key, languageCode: $0) } ?? L10n.string(key)
        }

        func format(_ key: String, _ arguments: CVarArg...) -> String {
            String(format: string(key), locale: locale, arguments: arguments)
        }
    }

    let rows: [Row]
    let words: Words

    init(sessionID: String? = nil, threadID: String?, descendantThreadIDs: [String], tokenUsage: CodexThreadTokenUsage?,
         rateLimits: CodexAccountRateLimits?, isReadingRateLimits: Bool = false, selectedModel: String?,
         now: Date = Date(), words: Words = Words()) {
        var rows: [Row] = []
        let sessionID = sessionID ?? threadID
        var seen = Set(sessionID.map { [$0] } ?? [])
        let threadIDs = ([threadID].compactMap { $0 } + descendantThreadIDs).filter { seen.insert($0).inserted }
        if let sessionID {
            rows.append(.identifiers(label: words.string(threadIDs.isEmpty ? "Session/Thread:" : "Session:"), ids: [sessionID]))
        }
        if !threadIDs.isEmpty {
            rows.append(.identifiers(label: words.string(threadIDs.count == 1 ? "Thread:" : "Threads:"), ids: threadIDs))
        }
        if let context = Self.context(tokenUsage, words: words) { rows.append(context) }
        if rateLimits != nil || !isReadingRateLimits {
            rows += Self.rateLimitRows(rateLimits, selectedModel: selectedModel, now: now, words: words)
        }
        self.rows = rows
        self.words = words
    }

    static func descendantThreadIDs(in state: CodexTaskState?) -> [String] {
        var seen = Set<String>(), ids: [String] = []
        for turn in state?.thread?.turns ?? [] {
            for item in turn.items {
                switch item.content {
                case let .collaboration(call) where call.tool == "spawnAgent":
                    for id in call.receiverThreadIDs where seen.insert(id).inserted { ids.append(id) }
                case let .subagentActivity(activity) where activity.kind == "started":
                    if seen.insert(activity.agentThreadID).inserted { ids.append(activity.agentThreadID) }
                default:
                    break
                }
            }
        }
        return ids
    }

    private static func context(_ usage: CodexThreadTokenUsage?, words: Words) -> Row? {
        guard let usage, let window = usage.modelContextWindow, window > 0, usage.last.totalTokens >= 0 else { return nil }
        let used = min(usage.last.totalTokens, window)
        let remaining = max(0, (100 - Double(used) / Double(window) * 100).rounded())
        let thousands = (Double(window) / 1_000).rounded()
        let number = IntegerFormatStyle<Int64>.number.locale(words.locale)
        let total = thousands > 0 ? "\(Int64(thousands).formatted(number))K" : window.formatted(number)
        return .value(label: words.string("Context:"), text: words.format("%lld%% left", Int64(remaining)),
                      metadata: words.format("(%@ used / %@)", used.formatted(number), total))
    }

    private static func rateLimitRows(_ limits: CodexAccountRateLimits?, selectedModel: String?,
                                      now: Date, words: Words) -> [Row] {
        let wanted = normalizedLimitName(selectedModel)
            ?? normalizedLimitName(limits?.general?.limitName).flatMap { $0 == "codex" ? nil : $0 }
        let models = wanted.map { name in limits?.models.filter { normalizedLimitName($0.limitName) == name } ?? [] } ?? []
        let entries = (limits?.general.map { [(name: String?.none, snapshot: $0)] } ?? [])
            + models.map { (name: $0.limitName, snapshot: $0) }

        var rows: [Row] = [], sections = Set<String>()
        for entry in entries {
            for window in AccountLimitWindow.windows(entry.snapshot, words: words) {
                if let name = entry.name {
                    let section = words.format("%@ limit:", name.replacingOccurrences(of: "_", with: "-"))
                    if sections.insert(section).inserted { rows.append(.section(section)) }
                }
                let remaining = window.remainingPercent ?? 0
                let phrase = window.resetsAt.map {
                    words.format("resets %@", resetTime($0, now: now, locale: words.locale))
                } ?? words.string("reset time unavailable")
                rows.append(.rateLimit(label: window.name + ":", remainingPercent: remaining,
                                       text: words.format("%lld%% left", Int64(remaining.rounded())),
                                       metadata: "(\(phrase))"))
            }
        }
        guard rows.isEmpty else { return rows }
        rows.append(.value(label: words.string("Rate limit:"), text: words.string("Unavailable"), metadata: nil))
        if let alert = alert(limits?.general ?? models.first) {
            rows.append(.spacer)
            rows.append(.value(label: words.string("Alert:"), text: words.format(
                "%1$lld%% left on %2$@", Int64(alert.remaining.rounded()), windowLabel(minutes: alert.minutes, words: words)),
                metadata: nil))
        }
        return rows
    }

    private static func alert(_ snapshot: CodexRateLimitSnapshot?) -> (remaining: Double, minutes: Int64?)? {
        let primary = snapshot?.primary, secondary = snapshot?.secondary
        let primaryUsed = primary?.usedPercent ?? 0, secondaryUsed = secondary?.usedPercent ?? 0
        guard max(primaryUsed, secondaryUsed) >= 90 else { return nil }
        let window = secondaryUsed > primaryUsed || (secondaryUsed == primaryUsed
            && (secondary?.windowDurationMinutes ?? 0) > (primary?.windowDurationMinutes ?? 0)) ? secondary : primary
        return (min(max(100 - (window?.usedPercent ?? 0), 0), 100), window?.windowDurationMinutes)
    }

    static func windowLabel(minutes: Int64?, words: Words = Words()) -> String {
        guard let minutes, minutes > 0 else { return words.string("Rate limit") }
        func near(_ target: Double) -> Bool {
            Double(minutes) >= target * 0.95 && Double(minutes) <= target * 1.05
        }
        func multiple(of unit: Double) -> Int64? {
            let count = max(1, (Double(minutes) / unit).rounded())
            return near(count * unit) ? Int64(saturating: count) : nil
        }
        if near(300) { return words.format("%lldh limit", Int64(5)) }
        if let years = multiple(of: 365 * 1_440) { return words.format("%lldy limit", years) }
        if let months = multiple(of: 30 * 1_440) { return words.format("%lldmo limit", months) }
        if minutes % 1_440 == 0 { return words.format("%lldd limit", minutes / 1_440) }
        if minutes % 60 == 0 { return words.format("%lldh limit", minutes / 60) }
        return words.format("%lldm limit", minutes)
    }

    static func resetTime(_ date: Date, now: Date, locale: Locale) -> String {
        let seconds = date.timeIntervalSince(now).rounded(.down)
        if seconds <= 0 { return RelativeTime.now(locale: locale) }
        if seconds < 86_400 { return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale)) }
        return date.formatted(Date.FormatStyle().month(.abbreviated).day().locale(locale))
    }

    static func normalizedLimitName(_ name: String?) -> String? {
        guard let name else { return nil }
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: #"[_\s.]+"#, with: "-", options: .regularExpression)
        return normalized.isEmpty ? nil : normalized
    }
}
