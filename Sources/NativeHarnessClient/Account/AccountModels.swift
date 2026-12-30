import Foundation

enum AccountAuthState: String, Codable, Sendable {
    case signedIn
    case signedOut
    case paymentRequired
    case actionRequired
    case unavailable
    case unknown

    var displayName: String {
        switch self {
        case .signedIn: L10n.string("Signed in")
        case .signedOut: L10n.string("Signed out")
        case .paymentRequired: L10n.string("Subscription payment required")
        case .actionRequired: L10n.string("Action required")
        case .unavailable: L10n.string("Runtime unavailable")
        case .unknown: L10n.string("Unknown")
        }
    }
}

enum UsageEvidenceKind: String, Codable, Sendable {
    case exactQuota
    case accountUsage
    case localSession
    case notExposed

    var displayName: String {
        switch self {
        case .exactQuota: L10n.string("Provider quota")
        case .accountUsage: L10n.string("Account usage")
        case .localSession: L10n.string("Local session usage")
        case .notExposed: L10n.string("Usage not exposed by CLI")
        }
    }
}

struct AccountUsageMetric: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let label: String
    let usedFraction: Double?
    let detail: String
    let resetsAt: Date?
    let evidence: UsageEvidenceKind
    var windowMinutes: Double? = nil
    var model: String? = nil
    var modelGroup: String? = nil
    var hasCredits: Bool? = nil
}

struct AccountUsageResets: Codable, Equatable, Sendable {
    struct Reset: Codable, Equatable, Sendable {
        var id: String?
        var title: String?
        var expiresAt: Date?
    }

    var availableCount: Int
    var resets: [Reset] = []
    var purchaseURL: URL? = nil
    var restores: [String] = []

    var next: Reset? { resets.first }
}

enum AccountUsageResetOutcome: Equatable, Sendable {
    case reset
    case nothingToReset
    case noResets
}

enum UsageResetText {
    static func available(_ count: Int) -> String {
        count == 1 ? L10n.string("1 reset available") : L10n.format("%lld resets available", Int64(count))
    }

    static func left(afterUse resets: AccountUsageResets) -> String {
        let left = max(0, resets.availableCount - 1)
        if left == 0 { return L10n.string("No resets left after this one") }
        return left == 1 ? L10n.string("1 reset left after this one")
            : L10n.format("%lld resets left after this one", Int64(left))
    }

    static func answer(_ state: UsageResetState) -> String? {
        switch state {
        case .using: return nil
        case let .answered(.reset, left):
            guard let left else { return L10n.string("Usage limits reset.") }
            if left == 0 { return L10n.string("Usage limits reset. No resets left.") }
            return left == 1 ? L10n.string("Usage limits reset. 1 reset left.")
                : L10n.format("Usage limits reset. %lld resets left.", Int64(left))
        case .answered(.nothingToReset, _):
            return L10n.string("Your usage doesn't need a reset right now. No reset was used.")
        case .answered(.noResets, _):
            return L10n.string("No resets are available.")
        case let .failed(message):
            return L10n.format("Couldn't reset usage: %@", message)
        }
    }

    static func reset(_ reset: AccountUsageResets.Reset) -> String {
        let title = reset.title ?? L10n.string("Usage reset")
        guard let expiresAt = reset.expiresAt else { return title }
        return title + " · " + L10n.format("Expires %@", expiresAt.formatted(date: .abbreviated, time: .shortened))
    }
}

enum AccountUsageResetError: LocalizedError, Equatable {
    case unsupported
    case unrecognizedAnswer

    var errorDescription: String? {
        switch self {
        case .unsupported: L10n.string("This account's harness can't use a reset from Yardlet.")
        case .unrecognizedAnswer: L10n.string("The harness gave an answer Yardlet doesn't know.")
        }
    }
}

struct LocalSessionUsageOverview: Equatable, Sendable {
    let sessionID: UUID
    let taskTitle: String
    let harness: HarnessKind
    let metrics: [AccountUsageMetric]
}

enum LocalSessionUsageProjection {
    static func overview(for harness: HarnessKind, session: SessionRecord?,
                         state: (UUID) -> CodexTaskState?) -> LocalSessionUsageOverview? {
        guard let session, session.harness == harness else { return nil }
        return overview(session: session, state: state(session.id))
    }

    static func overview(
        session: SessionRecord?,
        state: CodexTaskState?
    ) -> LocalSessionUsageOverview? {
        guard let session,
              session.harness == .codex,
              let usage = state?.thread?.turns.reversed().compactMap(\.tokenUsage).first,
              !usageMetrics(for: usage).isEmpty else {
            return nil
        }
        return LocalSessionUsageOverview(
            sessionID: session.id,
            taskTitle: session.title,
            harness: session.harness,
            metrics: usageMetrics(for: usage)
        )
    }

    private static func usageMetrics(for usage: CodexThreadTokenUsage) -> [AccountUsageMetric] {
        var metrics = [
            metric(id: "local-last-total", label: "Last turn", value: usage.last.totalTokens),
            metric(id: "local-cumulative-total", label: "Cumulative", value: usage.total.totalTokens),
            metric(id: "local-last-input", label: "Input", value: usage.last.inputTokens),
            metric(id: "local-last-cached-input", label: "Cached input", value: usage.last.cachedInputTokens)
        ]
        if let cacheHitFraction = usage.last.cacheHitFraction {
            metrics.append(AccountUsageMetric(
                id: "local-last-cache-hit",
                label: L10n.string("Cache hit"),
                usedFraction: nil,
                detail: L10n.format("%.1f%% of input", cacheHitFraction * 100),
                resetsAt: nil,
                evidence: .localSession
            ))
        }
        metrics.append(contentsOf: [
            metric(id: "local-last-cache-write", label: "Cache write", value: usage.last.cacheWriteInputTokens),
            metric(id: "local-last-output", label: "Output", value: usage.last.outputTokens),
            metric(id: "local-last-reasoning", label: "Reasoning", value: usage.last.reasoningOutputTokens)
        ])
        if let contextWindow = usage.modelContextWindow {
            metrics.append(
                metric(id: "local-context-window", label: "Context window", value: contextWindow)
            )
        }
        return metrics
    }

    private static func metric(
        id: String,
        label: String,
        value: Int64
    ) -> AccountUsageMetric {
        AccountUsageMetric(
            id: id,
            label: L10n.string(label),
            usedFraction: nil,
            detail: L10n.format("%lld tokens", value),
            resetsAt: nil,
            evidence: .localSession
        )
    }
}

struct RememberedAccount: Codable, Equatable, Sendable {
    let label: String
    let organization: String?

    init?(label: String?, organization: String?) {
        guard let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else { return nil }
        self.label = label
        self.organization = organization
    }
}

struct HarnessAccountSnapshot: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let harness: HarnessKind
    let providerID: String?
    var state: AccountAuthState
    var accountLabel: String?
    var accountOrganization: String?
    let accountPlan: String?
    let loginExpiresAt: Date?
    let usageProbeFailed: Bool?
    var detail: String
    let credentialOwner: String
    let checkedAt: Date
    let usage: [AccountUsageMetric]
    let usageResets: AccountUsageResets?
    let canLogin: Bool
    let canLogout: Bool
    let lastAccount: RememberedAccount?

    init(
        id: String,
        harness: HarnessKind,
        providerID: String?,
        state: AccountAuthState,
        accountLabel: String?,
        accountOrganization: String? = nil,
        accountPlan: String? = nil,
        loginExpiresAt: Date? = nil,
        usageProbeFailed: Bool? = nil,
        detail: String,
        credentialOwner: String,
        checkedAt: Date,
        usage: [AccountUsageMetric],
        usageResets: AccountUsageResets? = nil,
        canLogin: Bool,
        canLogout: Bool,
        lastAccount: RememberedAccount? = nil
    ) {
        self.id = id
        self.harness = harness
        self.providerID = providerID
        self.state = state
        self.accountLabel = accountLabel
        self.accountOrganization = accountOrganization
        self.accountPlan = accountPlan
        self.loginExpiresAt = loginExpiresAt
        self.usageProbeFailed = usageProbeFailed
        self.detail = detail
        self.credentialOwner = credentialOwner
        self.checkedAt = checkedAt
        self.usage = usage
        self.usageResets = usageResets
        self.canLogin = canLogin
        self.canLogout = canLogout
        self.lastAccount = lastAccount
    }

    func replacingUsage(_ usage: [AccountUsageMetric], checkedAt: Date? = nil) -> HarnessAccountSnapshot {
        HarnessAccountSnapshot(id: id, harness: harness, providerID: providerID, state: state,
            accountLabel: accountLabel, accountOrganization: accountOrganization, accountPlan: accountPlan,
            loginExpiresAt: loginExpiresAt, usageProbeFailed: usageProbeFailed,
            detail: detail, credentialOwner: credentialOwner, checkedAt: checkedAt ?? self.checkedAt, usage: usage,
            usageResets: usageResets, canLogin: canLogin, canLogout: canLogout, lastAccount: lastAccount)
    }

    func expiryWarning(now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard harness == .claudeCode, state == .signedIn, let loginExpiresAt,
              loginExpiresAt.timeIntervalSince(now) <= 10 * 86_400 else { return nil }
        guard loginExpiresAt > now else { return L10n.string("Sign-in expired") }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: loginExpiresAt)).day ?? 0
        switch days {
        case 0: return L10n.string("Sign-in expires today")
        case 1: return L10n.string("Sign-in expires tomorrow")
        default: return L10n.format("Sign-in expires in %lld days", Int64(min(days, 10)))
        }
    }

    static func unavailable(for descriptor: HarnessDescriptor) -> HarnessAccountSnapshot {
        HarnessAccountSnapshot(
            id: descriptor.id == .pi ? "pi:openai-codex" : descriptor.id.rawValue,
            harness: descriptor.id,
            providerID: descriptor.id == .pi ? "openai-codex" : nil,
            state: .unavailable,
            accountLabel: nil,
            detail: L10n.string("Choose or install a runtime first."),
            credentialOwner: descriptor.displayName,
            checkedAt: Date(),
            usage: [],
            canLogin: false,
            canLogout: false
        )
    }
}

extension HarnessAccountSnapshot {
    var quotas: [AccountUsageMetric] { usage.filter { $0.evidence == .exactQuota } }
    func provesPaidSubscription(afterSignIn: Bool = false) -> Bool {
        usageProbeFailed != true && (afterSignIn || !quotas.isEmpty)
    }

    func usageStillKnown(at now: Date) -> [AccountUsageMetric] {
        guard usageProbeFailed == true else { return usage }
        return usage.filter { metric in metric.resetsAt.map { $0 > now } ?? true }
    }

    var usageTotals: [AccountUsageMetric] {
        usage.filter { $0.evidence != .exactQuota && !$0.id.hasPrefix(HarnessAccountBroker.dailyUsageIDPrefix) }
    }
}

enum AccountConnectionPresentation {
    static func usesProviderLanguage(_ harness: HarnessKind) -> Bool {
        harness == .openCode || harness == .pi || harness == .hermes
    }

    static func status(for snapshot: HarnessAccountSnapshot) -> String {
        guard usesProviderLanguage(snapshot.harness) else {
            return snapshot.state.displayName
        }
        switch snapshot.state {
        case .signedIn:
            return L10n.string("Provider connected")
        case .signedOut:
            return L10n.string("Provider not connected")
        case .actionRequired:
            return L10n.string("Provider action required")
        case .paymentRequired, .unavailable:
            return snapshot.state.displayName
        case .unknown:
            return L10n.string("Provider status unknown")
        }
    }

    static func state(of accounts: [AccountChoice]) -> AccountAuthState {
        accounts.contains { $0.snapshot?.state == .signedIn } ? .signedIn
            : accounts.compactMap(\.snapshot?.state).first ?? .unknown
    }

    static func status(of accounts: [AccountChoice]) -> String {
        let state = state(of: accounts)
        return state == .signedIn ? L10n.string("Connected") : state.displayName
    }

    static func connectAction(for harness: HarnessKind) -> String {
        usesProviderLanguage(harness)
            ? L10n.string("Connect provider")
            : L10n.string("Sign in")
    }

    static func disconnectAction(for harness: HarnessKind) -> String {
        usesProviderLanguage(harness)
            ? L10n.string("Disconnect provider")
            : L10n.string("Sign out")
    }

    static func providerBadge(for harness: HarnessKind) -> String {
        L10n.string("Runtime-owned")
    }

    static func providerTitle(for harness: HarnessKind) -> String {
        switch harness {
        case .hermes:
            L10n.string("Hermes provider setup")
        default:
            L10n.string("Provider settings")
        }
    }
}

enum AccountAccessibilityProjection {
    static func value(for snapshot: HarnessAccountSnapshot?) -> String {
        guard let snapshot else {
            return L10n.string("Checking account status…")
        }
        var parts = [AccountConnectionPresentation.status(for: snapshot)]
        if let accountLabel = snapshot.accountLabel,
           !accountLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(accountLabel)
        }
        parts.append(snapshot.detail)
        if let providerID = snapshot.providerID, !providerID.isEmpty {
            parts.append(ProviderConnection.providerDisplayName(providerID))
        }
        if !snapshot.credentialOwner.isEmpty {
            parts.append(L10n.format("Stored by: %@", snapshot.credentialOwner))
        }
        return parts
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: ", ")
    }
}

enum AccountUsageAccessibilityProjection {
    static func value(for metric: AccountUsageMetric) -> String {
        var parts = [metric.evidence.displayName, metric.shownDetail]
        if let resetsAt = metric.resetsAt {
            parts.append(L10n.format(
                "Resets %@",
                resetsAt.formatted(date: .abbreviated, time: .shortened)
            ))
        }
        return parts
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: ", ")
    }
}

enum AccountConnectionOperation: Equatable, Sendable {
    case connect
    case disconnect
    case install
}

enum AccountConnectionInteraction: Equatable, Sendable {
    case guided
    case terminalRequired
}

enum AccountConnectionPhase: Equatable, Sendable {
    case preparing
    case browserHandoff
    case inputRequired
    case completed
    case failed
    case cancelled

    func title(of operation: AccountConnectionOperation) -> String {
        switch operation {
        case .install:
            switch self {
            case .preparing, .browserHandoff, .inputRequired: L10n.string("Installing…")
            case .completed: L10n.string("Installed")
            case .failed: L10n.string("Installation could not be completed")
            case .cancelled: L10n.string("Installation cancelled")
            }
        case .disconnect:
            switch self {
            case .preparing: L10n.string("Signing out…")
            case .browserHandoff: L10n.string("Continue in your browser")
            case .inputRequired: L10n.string("Continue signing out in the terminal")
            case .completed: L10n.string("Signed out")
            case .failed: L10n.string("Sign-out could not be completed")
            case .cancelled: L10n.string("Sign-out cancelled")
            }
        case .connect:
            switch self {
            case .preparing: L10n.string("Preparing secure connection…")
            case .browserHandoff: L10n.string("Continue in your browser")
            case .inputRequired: L10n.string("One more setup step is required")
            case .completed: L10n.string("Connection flow completed")
            case .failed: L10n.string("Connection could not be completed")
            case .cancelled: L10n.string("Connection cancelled")
            }
        }
    }
}

struct AccountInteractiveCommand: Sendable {
    let executableURL: URL
    let arguments: [String]
    let initialInput: String?
    let initialInputTrigger: String?
    let environment: [String: String]
    let opensBrowser: Bool
    let startupMessage: String?
    let operation: AccountConnectionOperation
    let interaction: AccountConnectionInteraction

    init(
        executableURL: URL,
        arguments: [String],
        initialInput: String?,
        initialInputTrigger: String? = nil,
        environment: [String: String] = [:],
        startupMessage: String? = nil,
        opensBrowser: Bool = false,
        operation: AccountConnectionOperation = .connect,
        interaction: AccountConnectionInteraction = .guided
    ) {
        self.executableURL = executableURL
        self.arguments = arguments
        self.initialInput = initialInput
        self.initialInputTrigger = initialInputTrigger
        self.environment = environment
        self.opensBrowser = opensBrowser
        self.startupMessage = startupMessage
        self.operation = operation
        self.interaction = interaction
    }
}
