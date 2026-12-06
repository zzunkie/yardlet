import Foundation

enum IdleCompactionPreference {
    static let key = "YardletIdleCompaction"

    static func isOn(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}

struct ClaudePromptCacheState: Equatable, Sendable {
    enum Lifetime: String, Sendable {
        case fiveMinutes = "5m"
        case oneHour = "1h"

        var seconds: TimeInterval { self == .oneHour ? 3_600 : 300 }
    }

    var requestAt: Date
    var lifetime: Lifetime
    var usedCache: Bool
    var promptTokens: UInt64
    var outputTokens: UInt64 = 0

    var contextTokens: UInt64 { promptTokens + outputTokens }

    var expiresAt: Date { requestAt.addingTimeInterval(lifetime.seconds) }

    init?(responseStart usage: JSONValue?, at date: Date, previous: Self?) {
        guard let usage, usage.objectValue != nil else { return nil }
        func number(_ value: JSONValue?) -> UInt64 { ClaudeEventProjector.unsigned(value) ?? 0 }
        let written = number(usage["cache_creation_input_tokens"])
        let read = number(usage["cache_read_input_tokens"])
        let split = usage["cache_creation"]
        let lifetime: Lifetime? = if number(split?["ephemeral_5m_input_tokens"]) > 0 {
            .fiveMinutes
        } else if number(split?["ephemeral_1h_input_tokens"]) > 0 {
            .oneHour
        } else {
            nil
        }
        requestAt = date
        self.lifetime = written == 0 ? previous?.lifetime ?? lifetime ?? .fiveMinutes : lifetime ?? .fiveMinutes
        usedCache = written + read > 0
        promptTokens = number(usage["input_tokens"]) + written + read
    }
}

struct ClaudeCompactionSettings: Equatable, Sendable {
    var autoCompact: Bool
    var idleCompaction: Bool
    var minimumContextTokens: UInt64
}

struct IdleCompactionFacts: Equatable, Sendable {
    var cache: ClaudePromptCacheState?
    var rateLimit: HarnessRateLimit.Status?
    var modelChanged = false
    var settings: ClaudeCompactionSettings?
}

enum IdleCompaction {
    static let firesAtFraction = 0.9
    static let latenessAllowed: TimeInterval = 60
    static let leastMinimumTokens: UInt64 = 100_000
    static let defaultMinimumTokens: UInt64 = 200_000
    static let minimumTokensVariable = "CLAUDE_CODE_IDLE_COMPACT_MIN_TOKENS"

    enum Skip: String, Equatable, Sendable {
        case compactionOff = "compaction_off"
        case idleCompactionOff = "idle_compaction_off"
        case prefixChanged = "prefix_changed"
        case notOneHour = "not_one_hour"
        case lapsed
        case small
        case newerRequest = "newer_request"
        case nearLimit = "near_limit"
    }

    static func minimumContextTokens(variable: String?) -> UInt64 {
        let chosen = variable.flatMap { UInt64($0.trimmingCharacters(in: .whitespaces)) } ?? defaultMinimumTokens
        return max(leastMinimumTokens, chosen)
    }

    static func fireDate(for cache: ClaudePromptCacheState?) -> Date? {
        guard let cache, cache.lifetime == .oneHour, cache.usedCache else { return nil }
        return cache.requestAt.addingTimeInterval(cache.lifetime.seconds * firesAtFraction)
    }

    static func skip(armed: ClaudePromptCacheState, due: Date, now: Date, facts: IdleCompactionFacts) -> Skip? {
        guard let settings = facts.settings, settings.autoCompact else { return .compactionOff }
        guard settings.idleCompaction else { return .idleCompactionOff }
        guard !facts.modelChanged else { return .prefixChanged }
        guard let current = facts.cache, current.lifetime == .oneHour else { return .notOneHour }
        guard current.usedCache, now < current.expiresAt,
              now.timeIntervalSince(due) <= latenessAllowed else { return .lapsed }
        guard current.contextTokens >= settings.minimumContextTokens else { return .small }
        guard current.requestAt <= armed.requestAt else { return .newerRequest }
        guard (facts.rateLimit ?? .allowed) == .allowed else { return .nearLimit }
        return nil
    }
}
