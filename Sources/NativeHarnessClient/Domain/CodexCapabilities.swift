import Foundation

struct CodexCollaborationPreset: Codable, Equatable, Identifiable, Sendable {
    let name: String
    let mode: String
    let model: String?
    let reasoningEffort: String?

    var id: String { [name, mode, model ?? "", reasoningEffort ?? ""].joined(separator: "|") }

    static let storageKey = "codex.collaborationMode"

    var storedValue: String? {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func restored(from options: [String: String]) -> Self? {
        guard let data = options[storageKey]?.data(using: .utf8),
              let preset = try? JSONDecoder().decode(Self.self, from: data),
              preset.mode == "default" || preset.mode == "plan" else { return nil }
        return preset
    }

    func matching(_ listed: [CodexCollaborationPreset]) -> CodexCollaborationPreset? {
        listed.first { $0.id == id } ?? listed.first { $0.mode == mode }
    }
}

enum CodexRunLocation: String, Codable, CaseIterable, Equatable, Identifiable, Sendable {
    case askForApproval
    case approveForMe
    case dangerFullAccess
    case custom
    case readOnly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .askForApproval: L10n.string("Ask for approval")
        case .approveForMe: L10n.string("Approve for me")
        case .dangerFullAccess: L10n.string("Full access")
        case .custom: L10n.string("Custom (config.toml)")
        case .readOnly: L10n.string("Read-only")
        }
    }

    var shortName: String {
        self == .custom ? L10n.string("Custom") : displayName
    }

    var choiceDescription: String {
        switch self {
        case .askForApproval: L10n.string("Always ask to edit external files and use the internet")
        case .approveForMe: L10n.string("Only ask for actions detected as potentially unsafe")
        case .dangerFullAccess: L10n.string("Unrestricted access to the internet and any file on your computer")
        case .custom: L10n.string("Uses permissions defined in config.toml")
        case .readOnly: L10n.string("Always ask to edit files and use the internet")
        }
    }

    static func menu(current: Self, config: CodexPermissionConfig) -> [Self] {
        var choices: [Self] = current == .readOnly ? [.readOnly, .askForApproval] : [.askForApproval]
        if config.offersApproveForMe || current == .approveForMe { choices.append(.approveForMe) }
        choices.append(.dangerFullAccess)
        if config.offersCustom || current == .custom { choices.append(.custom) }
        return choices
    }

    static let storageKey = "codex.runLocation"

    static func restored(from options: [String: String]) -> Self {
        stored(options[storageKey])
    }

    static func stored(_ value: String?) -> Self {
        value.flatMap(Self.init(rawValue:)) ?? .askForApproval
    }

    var storedValue: String? { self == .askForApproval ? nil : rawValue }

    var writesWorkspace: Bool {
        switch self {
        case .askForApproval, .approveForMe, .dangerFullAccess: true
        case .readOnly, .custom: false
        }
    }

    var permissionProfile: String? {
        switch self {
        case .askForApproval, .approveForMe: ":workspace"
        case .readOnly: ":read-only"
        case .dangerFullAccess: ":danger-full-access"
        case .custom: nil
        }
    }

    var approvalPolicy: String? {
        switch self {
        case .askForApproval, .approveForMe, .readOnly: "on-request"
        case .dangerFullAccess: "never"
        case .custom: nil
        }
    }

    var approvalsReviewer: String? {
        switch self {
        case .approveForMe: "guardian_subagent"
        case .custom: nil
        case .askForApproval, .readOnly, .dangerFullAccess: "user"
        }
    }

    var permissionParams: [String: JSONValue] {
        var params: [String: JSONValue] = [:]
        if let permissionProfile { params["permissions"] = .string(permissionProfile) }
        if let approvalPolicy { params["approvalPolicy"] = .string(approvalPolicy) }
        if let approvalsReviewer { params["approvalsReviewer"] = .string(approvalsReviewer) }
        return params
    }

    var freedom: Int {
        switch self {
        case .readOnly: ClaudePermissionMode.freedom(ClaudePermissionMode.plan)
        case .askForApproval: ClaudePermissionMode.freedom(nil)
        case .approveForMe: ClaudePermissionMode.freedom(ClaudePermissionMode.auto)
        case .dangerFullAccess, .custom: ClaudePermissionMode.freedom(ClaudePermissionMode.bypassPermissions)
        }
    }

    var isElevated: Bool {
        freedom >= ClaudePermissionMode.freedom(ClaudePermissionMode.bypassPermissions)
    }
}

struct CodexPermissionConfig: Equatable, Sendable {
    var offersApproveForMe = true
    var offersCustom = false

    init(offersApproveForMe: Bool = true, offersCustom: Bool = false) {
        self.offersApproveForMe = offersApproveForMe
        self.offersCustom = offersCustom
    }

    init(tables: [String: [String: String]]) {
        let top = tables[""] ?? [:]
        var values = top
        if let profile = top["profile"], let table = tables["profiles.\(profile)"] {
            values.merge(table) { _, profile in profile }
        }
        let features = tables["features"] ?? [:]
        let guardian = top["features.guardian_approval"] ?? features["guardian_approval"]
        offersApproveForMe = guardian != "false"
        let policy = values["approval_policy"], sandbox = values["sandbox_mode"]
        var reviewer = values["approvals_reviewer"]
        guard policy != nil || sandbox != nil || reviewer != nil else { return }
        if reviewer == "guardian_subagent", !offersApproveForMe { reviewer = "user" }
        let reviews = reviewer == "auto_review" || reviewer == "guardian_subagent"
        let workspace = tables["sandbox_workspace_write"] ?? [:]
        let defaultWorkspace = ["network_access", "exclude_slash_tmp", "exclude_tmpdir_env_var"]
            .allSatisfy { (workspace[$0] ?? "false") == "false" }
        let mode: CodexRunLocation? = switch (sandbox ?? "read-only", policy) {
        case ("read-only", "on-request"?), ("read-only", nil):
            reviewer == nil || reviewer == "user" ? .readOnly : nil
        case ("workspace-write", "on-request"?), ("workspace-write", nil):
            defaultWorkspace ? (reviews ? .approveForMe : .askForApproval) : nil
        case ("danger-full-access", "never"?), ("danger-full-access", nil):
            reviewer == nil || reviewer == "user" ? .dangerFullAccess : nil
        default: nil
        }
        offersCustom = mode == nil || (mode == .approveForMe && !offersApproveForMe)
    }
}

struct CodexSkillSummary: Equatable, Identifiable, Sendable {
    let name: String
    let displayName: String
    let description: String
    let enabled: Bool
    let scope: String
    let path: String

    var id: String { path }
}

struct CodexPluginSummary: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let displayName: String
    let description: String?
    let installed: Bool
    let enabled: Bool
    let availability: String
    let marketplace: String

    var statusLabels: [CodexPluginStatusLabel] {
        var labels = [installed ? CodexPluginStatusLabel.installed : .available]
        if installed, !enabled { labels.append(.disabled) }
        return labels
    }
}

enum CodexPluginStatusLabel: String, Equatable, Identifiable, Sendable {
    case installed
    case available
    case disabled

    var id: String { rawValue }

    var key: String {
        switch self {
        case .installed: "Installed"
        case .available: "Available"
        case .disabled: "Disabled"
        }
    }

    var text: String { L10n.string(key) }
}

struct CodexThreadSummary: Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let preview: String
    let workspaceURL: URL
    let updatedAt: Date
    let forkedFromID: String?
    var recencyAt: Date? = nil

    var lastActivityAt: Date { recencyAt ?? updatedAt }

    func isIn(_ folder: URL) -> Bool { Project.isSamePath(workspaceURL, folder) }
}

struct CodexThreadSearchMatch: Equatable, Identifiable, Sendable {
    let thread: CodexThreadSummary
    let snippet: String?

    var id: String { thread.id }
}

struct CodexThreadSearchPage: Equatable, Sendable {
    let matches: [CodexThreadSearchMatch]
    let nextCursor: String?
}

struct CodexRecentThreadsPage: Equatable, Sendable {
    let threads: [CodexThreadSummary]
    let nextCursor: String?
}

struct CodexTextRange: Codable, Equatable, Sendable {
    let start: Int
    let end: Int

    init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }
}

struct CodexThreadSearchOccurrence: Equatable, Identifiable, Sendable {
    let turnID: String
    let itemID: String
    let snippet: String
    let snippetMatchRange: CodexTextRange
    let turnCursor: String

    var id: String {
        "\(turnID):\(itemID):\(snippetMatchRange.start):\(snippetMatchRange.end)"
    }
}

struct CodexThreadSearchOccurrencesPage: Equatable, Sendable {
    let occurrences: [CodexThreadSearchOccurrence]
    let nextCursor: String?
}

struct CodexCapabilityState: Equatable, Sendable {
    var modelCatalog = CodexModelCatalog()
    var modes: [CodexCollaborationPreset] = []
    var selectedModeID: CodexCollaborationPreset.ID?
    var selectedRunLocation: CodexRunLocation = .askForApproval
    var permissionConfig = CodexPermissionConfig()
    var skills: [CodexSkillSummary] = []
    var plugins: [CodexPluginSummary] = []
    var isLoading = false
    var errors: [String] = []
    var actionMessage: String?
    var hasListedCapabilities = false
    var mcpServers: [HarnessMCPServerStatus]?

    static let empty = CodexCapabilityState()
}

protocol CodexCapabilityProviding: Actor {
    func modelCatalog(for session: HarnessSessionHandle) async throws -> CodexModelCatalog
    func selectModel(_ selection: CodexModelSelection, for session: HarnessSessionHandle) async throws -> CodexModelCatalog
    func collaborationModes() async throws -> [CodexCollaborationPreset]
    func skills(in workspaceURL: URL) async throws -> [CodexSkillSummary]
    func plugins(in workspaceURL: URL) async throws -> [CodexPluginSummary]
    func recentThreads(in workspaceURL: URL) async throws -> [CodexThreadSummary]
    func recentThreadsPage(
        in workspaceURL: URL,
        cursor: String?,
        limit: Int64
    ) async throws -> CodexRecentThreadsPage
    func searchThreads(
        in workspaceURL: URL,
        searchTerm: String,
        cursor: String?,
        limit: Int64
    ) async throws -> CodexThreadSearchPage
    func interactiveThreadsPage(cursor: String?, limit: Int64) async throws -> CodexRecentThreadsPage
    func archivedInteractiveThreadsPage(cursor: String?, limit: Int64) async throws -> CodexRecentThreadsPage
    func searchOccurrences(
        threadID: String,
        searchTerm: String,
        cursor: String?,
        limit: Int64
    ) async throws -> CodexThreadSearchOccurrencesPage
    func selectCollaborationMode(
        _ preset: CodexCollaborationPreset?,
        for session: HarnessSessionHandle
    ) async throws
    func selectRunLocation(
        _ location: CodexRunLocation,
        for session: HarnessSessionHandle
    ) async throws
    func fork(
        _ session: HarnessSessionHandle,
        newLocalSessionID: UUID
    ) async throws -> HarnessSessionHandle
    func fork(
        _ session: HarnessSessionHandle,
        newLocalSessionID: UUID,
        throughTurnID: String?
    ) async throws -> HarnessSessionHandle
    func startWorkingTreeReview(in session: HarnessSessionHandle) async throws
    func compactConversation(in session: HarnessSessionHandle) async throws
    func startReview(_ target: CodexReviewTarget, in session: HarnessSessionHandle) async throws
    func accountRateLimits() async throws -> CodexAccountRateLimits
}

extension CodexCapabilityProviding {
    func startReview(_ target: CodexReviewTarget, in session: HarnessSessionHandle) async throws {
        guard target == .uncommittedChanges else { throw HarnessAdapterError.capabilityUnavailable("Branch review is unavailable") }
        try await startWorkingTreeReview(in: session)
    }

    func compactConversation(in session: HarnessSessionHandle) async throws {
        throw HarnessAdapterError.capabilityUnavailable(L10n.string("Context compaction is unavailable for this runtime."))
    }

    func accountRateLimits() async throws -> CodexAccountRateLimits {
        throw HarnessAdapterError.capabilityUnavailable("Codex rate limits are unavailable")
    }

    func fork(
        _ session: HarnessSessionHandle,
        newLocalSessionID: UUID,
        throughTurnID: String?
    ) async throws -> HarnessSessionHandle {
        guard throughTurnID == nil else {
            throw HarnessAdapterError.capabilityUnavailable("Turn-scoped fork is unavailable")
        }
        return try await fork(session, newLocalSessionID: newLocalSessionID)
    }

    func modelCatalog(for session: HarnessSessionHandle) async throws -> CodexModelCatalog {
        throw HarnessAdapterError.capabilityUnavailable("Codex model catalog is unavailable")
    }

    func selectModel(_ selection: CodexModelSelection, for session: HarnessSessionHandle) async throws -> CodexModelCatalog {
        throw HarnessAdapterError.capabilityUnavailable("Codex model selection is unavailable")
    }

    func recentThreadsPage(
        in workspaceURL: URL,
        cursor: String?,
        limit: Int64
    ) async throws -> CodexRecentThreadsPage {
        guard cursor == nil else {
            return CodexRecentThreadsPage(threads: [], nextCursor: nil)
        }
        return CodexRecentThreadsPage(
            threads: try await recentThreads(in: workspaceURL),
            nextCursor: nil
        )
    }

    func interactiveThreadsPage(cursor: String?, limit: Int64) async throws -> CodexRecentThreadsPage {
        throw HarnessAdapterError.capabilityUnavailable(L10n.string("Codex history is unavailable for this runtime"))
    }

    func archivedInteractiveThreadsPage(cursor: String?, limit: Int64) async throws -> CodexRecentThreadsPage {
        throw HarnessAdapterError.capabilityUnavailable(L10n.string("Codex history is unavailable for this runtime"))
    }

    func searchOccurrences(
        threadID: String,
        searchTerm: String,
        cursor: String?,
        limit: Int64
    ) async throws -> CodexThreadSearchOccurrencesPage {
        throw HarnessAdapterError.capabilityUnavailable(
            L10n.string("Codex history occurrences are unavailable for this runtime")
        )
    }
}
