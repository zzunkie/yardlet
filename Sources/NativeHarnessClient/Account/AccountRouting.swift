import Foundation
import YardletRemote

enum AccountRouting {
    static let nearlySpentFraction = 0.10
    static let minimumTimeFraction = 0.01

    struct Window: Equatable, Sendable {
        let label: String
        let usedFraction: Double
        let resetsAt: Date?
        let left: Double
        let pace: Double

        var isNearlySpent: Bool { left <= AccountRouting.nearlySpentFraction }
        var isUsedUp: Bool { left <= 0 }
    }

    struct Headroom: Equatable, Sendable {
        let windows: [Window]

        var pace: Double { windows.first?.pace ?? 1 }
        var deciding: Window? {
            let spent = windows.filter(\.isNearlySpent)
            guard !spent.isEmpty else { return windows.first }
            return spent.max { ($0.resetsAt ?? .distantFuture) < ($1.resetsAt ?? .distantFuture) }
        }
        var isNearlySpent: Bool { windows.contains(where: \.isNearlySpent) }
        var isUsedUp: Bool { windows.contains(where: \.isUsedUp) }
        var freesUpAt: Date? {
            let spent = windows.filter(\.isNearlySpent)
            guard !spent.isEmpty, spent.allSatisfy({ $0.resetsAt != nil }) else { return nil }
            return spent.compactMap(\.resetsAt).max()
        }
    }

    struct Candidate {
        let choice: AccountChoice
        let runningTasks: Int
        let isNewTaskAccount: Bool
        var offersModel: Bool? = nil
    }

    enum Basis: String, Codable, Equatable, Sendable {
        case headroom
        case noReading
        case nearlySpent
    }

    struct Pick {
        let choice: AccountChoice
        let headroom: Headroom?
        let basis: Basis
        let runningTasks: Int
    }

    static func headroom(of usage: [AccountUsageMetric], model: String?, now: Date) -> Headroom? {
        let windows = limits(of: usage.filter { $0.evidence == .exactQuota }, stopping: model)
            .compactMap { metric -> Window? in
                guard let used = metric.usedFraction, used.isFinite else { return nil }
                let hasReset = metric.resetsAt.map { $0 <= now } ?? false
                let left = hasReset ? 1 : min(max(1 - used, 0), 1)
                var timeLeft = 1.0
                if !hasReset, let resetsAt = metric.resetsAt, let minutes = metric.windowMinutes, minutes > 0 {
                    timeLeft = min(max(resetsAt.timeIntervalSince(now) / (minutes * 60), minimumTimeFraction), 1)
                }
                return Window(label: metric.label, usedFraction: hasReset ? 0 : min(max(used, 0), 1),
                              resetsAt: hasReset ? nil : metric.resetsAt, left: left, pace: left / timeLeft)
            }
            .sorted { $0.pace < $1.pace }
        return windows.isEmpty ? nil : Headroom(windows: windows)
    }

    static func applies(_ metric: AccountUsageMetric, to model: String?) -> Bool {
        guard let scoped = metric.model?.trimmingCharacters(in: .whitespaces).lowercased(), !scoped.isEmpty else {
            return true
        }
        guard let model = model?.trimmingCharacters(in: .whitespaces).lowercased(), !model.isEmpty else { return true }
        return model.contains(scoped) || scoped.contains(model)
    }

    private static func limits(of usage: [AccountUsageMetric], stopping model: String?) -> [AccountUsageMetric] {
        let groups = Set(usage.compactMap(\.modelGroup).filter { covers($0, model) })
        return usage.filter { metric in
            applies(metric, to: model) && (groups.isEmpty || metric.modelGroup.map(groups.contains) ?? true)
        }
    }

    private static func covers(_ group: String, _ model: String?) -> Bool {
        guard let model = model?.trimmingCharacters(in: .whitespaces).lowercased() else { return false }
        return group.lowercased().components(separatedBy: " and ").contains { family in
            let family = family.trimmingCharacters(in: .whitespaces)
            return !family.isEmpty && model.contains(family)
        }
    }

    static func pick(_ candidates: [Candidate], model: String?, now: Date) -> Pick? {
        guard let pick = ranked(candidates, model: model, now: now), pick.headroom?.isUsedUp != true else { return nil }
        return pick
    }

    static func ranked(_ candidates: [Candidate], model: String?, now: Date) -> Pick? {
        struct Read {
            let offset: Int
            let candidate: Candidate
            let headroom: Headroom?
        }
        let read = candidates.filter { $0.offersModel != false && $0.choice.snapshot?.state != .paymentRequired }.enumerated().map { offset, candidate in
            Read(offset: offset, candidate: candidate,
                 headroom: candidate.choice.snapshot.flatMap {
                     headroom(of: $0.usageStillKnown(at: now), model: model, now: now)
                 })
        }
        func earlier(_ lhs: Read, _ rhs: Read) -> Bool {
            if lhs.candidate.isNewTaskAccount != rhs.candidate.isNewTaskAccount { return lhs.candidate.isNewTaskAccount }
            return lhs.offset < rhs.offset
        }
        func pick(_ read: Read, _ basis: Basis) -> Pick {
            Pick(choice: read.candidate.choice, headroom: read.headroom, basis: basis,
                 runningTasks: read.candidate.runningTasks)
        }
        let roomy = read.filter { $0.headroom.map { !$0.isNearlySpent } ?? false }
        if let best = roomy.max(by: { lhs, rhs in
            let left = score(lhs.headroom, running: lhs.candidate.runningTasks)
            let right = score(rhs.headroom, running: rhs.candidate.runningTasks)
            return left == right ? earlier(rhs, lhs) : left < right
        }) {
            return pick(best, .headroom)
        }
        if let first = read.filter({ $0.headroom == nil }).min(by: { lhs, rhs in
            lhs.candidate.runningTasks == rhs.candidate.runningTasks
                ? earlier(lhs, rhs) : lhs.candidate.runningTasks < rhs.candidate.runningTasks
        }) {
            return pick(first, .noReading)
        }
        return read.filter { $0.headroom?.isNearlySpent == true }.min { lhs, rhs in
            let leftUsedUp = lhs.headroom?.isUsedUp == true, rightUsedUp = rhs.headroom?.isUsedUp == true
            if leftUsedUp != rightUsedUp { return rightUsedUp }
            let left = lhs.headroom?.freesUpAt ?? .distantFuture
            let right = rhs.headroom?.freesUpAt ?? .distantFuture
            if left != right { return left < right }
            let leftPace = lhs.headroom?.pace ?? 0, rightPace = rhs.headroom?.pace ?? 0
            return leftPace == rightPace ? earlier(lhs, rhs) : leftPace > rightPace
        }.map { pick($0, .nearlySpent) }
    }

    private static func score(_ headroom: Headroom?, running: Int) -> Double {
        (headroom?.pace ?? 0) / Double(1 + max(running, 0))
    }

    static func mostRoom(_ candidates: [Candidate], now: Date) -> Window? {
        candidates.flatMap { candidate in
            modelPools(of: candidate.choice.quotas).compactMap { pool -> Window? in
                guard let room = headroom(of: pool, model: nil, now: now), !room.isNearlySpent else { return nil }
                return room.deciding
            }
        }
        .max { ($0.left, $1.label) < ($1.left, $0.label) }
    }

    private static func modelPools(of usage: [AccountUsageMetric]) -> [[AccountUsageMetric]] {
        let shared = usage.filter { $0.model == nil && $0.modelGroup == nil }
        let own = Dictionary(grouping: usage.filter { $0.model != nil || $0.modelGroup != nil }) { $0.model ?? $0.modelGroup }
        return (shared.isEmpty ? [] : [shared]) + own.values.map { shared + $0 }
    }

    static let promptCacheLifetime: TimeInterval = 60 * 60

    enum MoveState: Equatable, Sendable {
        case nearlySpent
        case stoppedByLimit(resetsAt: Date?)
    }

    enum Move: Equatable, Sendable {
        case stay
        case move
        case waitForReset
    }

    static func move(_ state: MoveState, cacheExpiresAt: Date, hasRoomElsewhere: Bool, now: Date) -> Move {
        switch state {
        case .nearlySpent:
            return hasRoomElsewhere && now >= cacheExpiresAt ? .move : .stay
        case let .stoppedByLimit(resetsAt):
            if let resetsAt, resetsAt <= cacheExpiresAt || !hasRoomElsewhere { return .waitForReset }
            return hasRoomElsewhere ? .move : .stay
        }
    }
}

struct PlanLimit: LocalizedError, Equatable, Sendable {
    let accountID: String
    let accountName: String
    let model: String?
    let resetsAt: Date?
    let hasCredits: Bool

    init?(_ choice: AccountChoice, model: String?, now: Date = Date()) {
        guard let usage = choice.snapshot?.usage,
              let room = AccountRouting.headroom(of: usage, model: model, now: now), room.isUsedUp else { return nil }
        accountID = choice.id
        accountName = choice.fullTitle
        self.model = model
        let exhausted = room.windows.filter(\.isUsedUp)
        resetsAt = exhausted.contains { $0.resetsAt == nil } ? nil : exhausted.compactMap(\.resetsAt).max()
        hasCredits = usage.contains { $0.hasCredits == true }
    }

    var message: String {
        guard let resetsAt else {
            return L10n.format("%@ has 0%% of its plan limit remaining. Reset time unavailable.", accountName)
        }
        return L10n.format("%@ has 0%% of its plan limit remaining. Resets %@.", accountName,
                           ProviderNoticeText.resetTime(resetsAt))
    }

    var toolMessage: String {
        guard let resetsAt else {
            return L10n.format("%@ has used 100%% of its plan limit. Reset time unavailable.", accountName)
        }
        return L10n.format("%@ has used 100%% of its plan limit. Resets %@.", accountName,
                           ProviderNoticeText.resetTime(resetsAt))
    }

    var warning: String {
        hasCredits ? L10n.string("Sending now may use your remaining credits.")
            : L10n.string("Sending now may incur extra charges.")
    }

    var errorDescription: String? { message }
}

struct AccountAssignment: Codable, Equatable, Sendable {
    enum Origin: String, Codable, Sendable {
        case automatic
        case agent
        case newTaskAccount
    }

    let accountID: String
    let accountName: String
    let origin: Origin
    let basis: AccountRouting.Basis?
    let windowLabel: String?
    let usedFraction: Double?
    let resetsAt: Date?
    let freesUpAt: Date?
    let runningTasks: Int
    let assignedAt: Date
    let replacedAccountName: String?

    init(choice: AccountChoice, origin: Origin, pick: AccountRouting.Pick? = nil,
         headroom: AccountRouting.Headroom? = nil, runningTasks: Int = 0, replacing: AccountChoice? = nil,
         at date: Date = Date()) {
        accountID = choice.id
        accountName = choice.title
        self.origin = origin
        replacedAccountName = replacing?.title
        basis = pick?.basis
        let decided = pick?.headroom ?? headroom
        let window = decided?.deciding
        windowLabel = window?.label
        usedFraction = window?.usedFraction
        resetsAt = window?.resetsAt
        freesUpAt = pick?.basis == .nearlySpent ? decided?.freesUpAt : nil
        self.runningTasks = pick?.runningTasks ?? runningTasks
        assignedAt = date
    }

    var toolLine: String {
        var why: [String] = []
        if let replacedAccountName { why.append("switched from \(replacedAccountName), nearly out of its limit") }
        switch origin {
        case .automatic:
            why.append(basis == .nearlySpent ? "chosen automatically: every account is nearly out, this one frees up first"
                : basis == .noReading ? "chosen automatically: no usage reading" : "chosen automatically")
        case .agent: why.append("as asked")
        case .newTaskAccount: why.append("the account new tasks start on; no other account is in automatic assignment")
        }
        if let windowLabel, let usedFraction {
            var window = Self.usedLine(windowLabel, usedFraction)
            if let resetsAt { window += ", resets \(Self.iso(resetsAt))" }
            why.append(window)
        }
        if let freesUpAt { why.append("frees up \(Self.iso(freesUpAt))") }
        if runningTasks > 0 { why.append("\(runningTasks) running on it") }
        return "Account: \(accountName) (\(why.joined(separator: "; ")))"
    }

    func reasonLine(now: Date = Date()) -> String {
        var parts: [String] = if let replacedAccountName {
            [L10n.format("Switched from %@: nearly out of its limit", replacedAccountName)]
        } else {
            switch origin {
            case .automatic: [L10n.string("Chosen automatically")]
            case .agent: [L10n.string("Chosen by the agent")]
            case .newTaskAccount: [L10n.string("Account for new tasks")]
            }
        }
        if let windowLabel, let usedFraction {
            parts.append("\(windowLabel) \(UsageLimitRemaining(usedFraction: usedFraction).text)")
            if let resetsAt { parts.append(L10n.format("Resets %@", ProviderNoticeText.resetTime(resetsAt, now: now))) }
        }
        if basis == .nearlySpent, let freesUpAt {
            parts.append(L10n.format("Frees up %@", ProviderNoticeText.resetTime(freesUpAt, now: now)))
        }
        return parts.joined(separator: " · ")
    }

    var switchLine: String? {
        replacedAccountName.map { L10n.format("Switched to %@: %@ was nearly out of its limit", accountName, $0) }
    }

    static func usedLine(_ label: String, _ usedFraction: Double) -> String {
        "\(label) \(AccountLimitWindow.wholeUsedPercent(ofShare: usedFraction))% used"
    }

    static func iso(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current))
    }
}
