import Foundation

struct UsageLimitAutoContinue: Codable, Equatable, Sendable {
    enum ArmedBy: String, Codable, Sendable {
        case setting
        case accountMove
    }

    let resetsAt: Date
    let providerSessionID: String?
    let connection: ProviderConnection?
    var armedBy: ArmedBy? = nil

    func waits(for reset: Date?) -> Bool {
        Self.isSameReset(reset, resetsAt)
    }

    static func isSameReset(_ one: Date?, _ other: Date?) -> Bool {
        guard let one, let other else { return false }
        return abs(one.timeIntervalSince(other)) < 60
    }

    static func wait(until date: Date, isolation: isolated (any Actor)? = #isolation, now: () -> Date = { Date() },
                     sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async {
        while !Task.isCancelled {
            let left = date.timeIntervalSince(now())
            guard left > 0, (try? await sleep(min(.seconds(left), .seconds(60)))) != nil else { return }
        }
    }

    static let preferenceKey = "Yardlet.usageLimitAutoContinue"

    static func load(from defaults: UserDefaults) -> [UUID: Self] {
        guard let data = defaults.data(forKey: preferenceKey),
              let saved = try? JSONDecoder().decode([String: Self].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: saved.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } })
    }

    static func save(_ armed: [UUID: Self], to defaults: UserDefaults) {
        guard !armed.isEmpty, let data = try? JSONEncoder().encode(
            Dictionary(uniqueKeysWithValues: armed.map { ($0.key.uuidString, $0.value) })) else {
            defaults.removeObject(forKey: preferenceKey)
            return
        }
        defaults.set(data, forKey: preferenceKey)
    }
}

enum UsageLimitAutoContinuePreference {
    static let key = "YardletContinueAtUsageLimit"
    static let horizon: TimeInterval = 24 * 60 * 60

    static func isOn(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}

enum UsageLimitContinuation {
    static let afterReset = YardletSystemNotice.usageLimitReset.text

    static let afterAccountSwitch = YardletSystemNotice.usageLimitSwitchedAccount.text

    static func card(in entries: [TranscriptEntry]) -> TranscriptEntry? {
        for entry in entries.reversed() {
            switch entry.content {
            case .usageLimit: return entry
            case let .user(text, _) where ClaudeTaskNotification.parse(text) != nil: continue
            default: return nil
            }
        }
        return nil
    }
}

enum ProviderNoticeText {
    static func limitHeadline(_ limit: HarnessRateLimit) -> String {
        switch limit.window {
        case .session: L10n.string("Session limit reached")
        case .weekly: L10n.string("Weekly limit reached")
        case .model: limit.model.map { L10n.format("%@ limit reached", $0) } ?? L10n.string("Usage limit reached")
        case .overage, nil: L10n.string("Usage limit reached")
        }
    }

    static func limitReset(_ limit: HarnessRateLimit, now: Date = Date()) -> String? {
        guard let resetsAt = limit.resetsAt else { return nil }
        let time = resetTime(resetsAt, now: now)
        if resetsAt <= now {
            return switch limit.window {
            case .session: L10n.format("Your session limit reset at %@.", time)
            case .weekly: L10n.format("Your weekly limit reset at %@.", time)
            case .model: limit.model.map { L10n.format("Your %1$@ limit reset at %2$@.", $0, time) }
                ?? L10n.format("Your usage limit reset at %@.", time)
            case .overage, nil: L10n.format("Your usage limit reset at %@.", time)
            }
        }
        return switch limit.window {
        case .session: L10n.format("Your session limit resets at %@.", time)
        case .weekly: L10n.format("Your weekly limit resets at %@.", time)
        case .model: limit.model.map { L10n.format("Your %1$@ limit resets at %2$@.", $0, time) }
            ?? L10n.format("Your usage limit resets at %@.", time)
        case .overage, nil: L10n.format("Your usage limit resets at %@.", time)
        }
    }

    static func resetTime(_ date: Date, now: Date = Date()) -> String {
        Calendar.current.isDate(date, inSameDayAs: now)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    static func limitWarning(_ limit: HarnessRateLimit, now: Date = Date()) -> String {
        let percent = limit.usedFraction.map { Int64(min(100, max(0, ($0 * 100).rounded(.down)))) }
        let usage: String = switch (limit.window, percent) {
        case let (.session, percent?): L10n.format("You've used %lld%% of your session limit", percent)
        case (.session, nil): L10n.string("Approaching your session limit")
        case let (.weekly, percent?): L10n.format("You've used %lld%% of your weekly limit", percent)
        case (.weekly, nil): L10n.string("Approaching your weekly limit")
        case let (.model, percent?):
            limit.model.map { L10n.format("You've used %2$lld%% of your %1$@ limit", $0, percent) }
                ?? L10n.format("You've used %lld%% of your usage limit", percent)
        case let (_, percent?): L10n.format("You've used %lld%% of your usage limit", percent)
        case (_, nil): L10n.string("Approaching your usage limit")
        }
        guard let resetsAt = limit.resetsAt else { return usage }
        return usage + " · " + L10n.format("Resets %@", resetTime(resetsAt, now: now))
    }

    static func retry(_ retry: HarnessProviderRetry) -> String {
        let attempt = L10n.format("Retrying (%lld/%lld)", Int64(retry.attempt), Int64(retry.maxRetries))
        let cause: String? = switch retry.cause {
        case .overloaded: L10n.string("API overloaded")
        case .rateLimited: L10n.string("Rate limited")
        case .serverError: L10n.string("Server error")
        case .connection: L10n.string("Network error")
        case .other: nil
        }
        return cause.map { "\($0) · \(attempt)" } ?? attempt
    }

    static func compaction(_ compaction: HarnessContextCompaction) -> String {
        switch compaction.phase {
        case .started:
            return L10n.string("Compacting session…")
        case .failed:
            return L10n.string("Compaction failed")
        case .completed:
            if let saved = compaction.savedTokens {
                return L10n.format("Compacted session · saved %@ tokens",
                    ConversationSessionStatusProjection.compactTokenCount(saved))
            }
            if let before = compaction.tokensBefore {
                return L10n.format("Compacted session · from %@ tokens",
                    ConversationSessionStatusProjection.compactTokenCount(before))
            }
            return L10n.string("Compacted session")
        }
    }

    static func idleCompactionNote(_ compaction: HarnessContextCompaction) -> String? {
        guard compaction.whileIdle == true else { return nil }
        switch compaction.phase {
        case .started: return L10n.string("Compacting while idle, before the prompt cache expires")
        case .completed: return L10n.string("Compacted while idle, before the prompt cache expired · turn off in Settings › General")
        case .failed: return nil
        }
    }
}
