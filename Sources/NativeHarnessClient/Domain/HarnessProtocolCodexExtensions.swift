import Foundation

struct HarnessProtocolCodexPresentationReadParams: Codable, Equatable, Sendable {
    let localSessionID: UUID
    let refresh: Bool
    var livePatches: Bool? = nil
}

extension HarnessCapabilityID {
    static let codexPresentationPatches = Self(rawValue: "yardlet.codex.presentation.patches")
}

enum HarnessProtocolCodexPresentationEvent {
    static let updated = "presentation.updated"
    static let patched = "presentation.patched"
    static let superseded = "presentation.superseded"
}

enum HarnessProtocolCodexSubmissionKind: String, Codable, Equatable, Sendable {
    case start
    case steer
}

struct HarnessProtocolCodexComposerSubmitParams: Codable, Equatable, Sendable {
    let localSessionID: UUID
    let clientTurnID: String
    let inputs: [JSONValue]
    let submission: HarnessProtocolCodexSubmissionKind
    let expectedTurnID: String?
}

struct HarnessProtocolCodexComposerState: Codable, Equatable, Sendable {
    let activeTurnID: String?
}

struct HarnessProtocolCodexTurnsLoadParams: Codable, Equatable, Sendable {
    let localSessionID: UUID
    let cursor: String?
    let limit: Int64?
}

struct HarnessProtocolCodexItemsLoadParams: Codable, Equatable, Sendable {
    let localSessionID: UUID
    let turnID: String?
    let cursor: String?
    let limit: Int64?
}

struct HarnessProtocolCodexPlanStep: Codable, Equatable, Sendable {
    let id: String
    let text: String
    let status: String
}

struct HarnessProtocolCodexPlan: Codable, Equatable, Sendable {
    let explanation: String?
    let steps: [HarnessProtocolCodexPlanStep]
}

struct HarnessProtocolCodexTokenUsage: Codable, Equatable, Sendable {
    let inputTokens: Int64
    let cachedInputTokens: Int64
    let cacheWriteInputTokens: Int64
    let outputTokens: Int64
    let reasoningOutputTokens: Int64
    let totalTokens: Int64
}

struct HarnessProtocolCodexThreadTokenUsage: Codable, Equatable, Sendable {
    let total: HarnessProtocolCodexTokenUsage
    let last: HarnessProtocolCodexTokenUsage
    let modelContextWindow: Int64?
}

struct HarnessProtocolCodexItem: Codable, Equatable, Sendable {
    let id: String
    let lifecycle: Int
    let type: String
    let startedAt: Date?
    let completedAt: Date?
    let raw: JSONValue
    var rendered: JSONValue? = nil
}

struct HarnessProtocolCodexTurn: Codable, Equatable, Sendable {
    let id: String
    let status: String
    let startedAt: Date?
    let completedAt: Date?
    let durationMilliseconds: Int64?
    let itemsView: String
    let items: [HarnessProtocolCodexItem]
    let itemsNextCursor: String?
    let plan: HarnessProtocolCodexPlan?
    let tokenUsage: HarnessProtocolCodexThreadTokenUsage?
    let error: JSONValue?
    let raw: JSONValue
    var diff: String? = nil
    var retryingError: JSONValue? = nil
}

struct HarnessProtocolCodexThread: Codable, Equatable, Sendable {
    let id: String
    let sessionID: String?
    let name: String?
    let preview: String
    let workspacePath: String?
    let cliVersion: String?
    let modelProvider: String?
    let parentThreadID: String?
    let forkedFromID: String?
    let status: String
    let activeFlags: [String]
    let canAcceptDirectInput: Bool?
    let createdAt: Date?
    let updatedAt: Date?
    let turns: [HarnessProtocolCodexTurn]
    let turnsNextCursor: String?
    let turnsBackwardsCursor: String?
    let itemsBackwardsCursor: String?
    let raw: JSONValue
}

struct HarnessProtocolCodexServerRequest: Codable, Equatable, Sendable {
    let id: String
    let method: String
    let kind: String
    let threadID: String?
    let turnID: String?
    let itemID: String?
    let params: JSONValue?
    let resolution: String
    let result: JSONValue?
    let rejectionCode: Int64?
    let rejectionMessage: String?
}

struct HarnessProtocolCodexApproval: Codable, Equatable, Sendable {
    let id: String
    let method: String
    let threadID: String
    let turnID: String?
    let itemID: String?
    let resolution: String
    let result: JSONValue?
    let raw: JSONValue?
}

struct HarnessProtocolCodexPresentationSnapshot: Codable, Equatable, Sendable {
    let localSessionID: UUID
    let activeTurnID: String?
    let thread: HarnessProtocolCodexThread?
    let approvals: [HarnessProtocolCodexApproval]
    let serverRequests: [HarnessProtocolCodexServerRequest]
    let answerableServerRequestIDs: [String]
    let lastAppliedSequence: UInt64?
    var revision: UInt64? = nil
}

struct HarnessProtocolCodexPresentationPatch: Codable, Equatable, Sendable {
    let localSessionID: UUID
    let revision: UInt64
    let baseRevision: UInt64
    let activeTurnID: String?
    let lastAppliedSequence: UInt64?
    let answerableServerRequestIDs: [String]
    let thread: HarnessProtocolCodexThreadPatch?
    let approvals: [HarnessProtocolCodexApproval]
    let removedApprovalIDs: [String]
    let serverRequests: [HarnessProtocolCodexServerRequest]
    let removedServerRequestIDs: [String]
}

struct HarnessProtocolCodexThreadPatch: Codable, Equatable, Sendable {
    let fields: HarnessProtocolCodexThread?
    let turnIDs: [String]?
    let turns: [HarnessProtocolCodexTurnPatch]
}

struct HarnessProtocolCodexTurnPatch: Codable, Equatable, Sendable {
    let id: String
    let fields: HarnessProtocolCodexTurn?
    let itemIDs: [String]?
    let items: [HarnessProtocolCodexItem]
}

struct HarnessProtocolCodexTurnPage: Codable, Equatable, Sendable {
    let turns: [HarnessProtocolCodexTurn]
    let nextCursor: String?
    let backwardsCursor: String?
}

struct HarnessProtocolCodexItemPageEntry: Codable, Equatable, Sendable {
    let turnID: String
    let item: HarnessProtocolCodexItem
}

struct HarnessProtocolCodexItemPage: Codable, Equatable, Sendable {
    let entries: [HarnessProtocolCodexItemPageEntry]
    let nextCursor: String?
    let backwardsCursor: String?
}

struct HarnessProtocolCodexThreadReadParams: Codable, Equatable, Sendable {
    let threadID: String
    var newestTurns: Int64? = nil
}

struct HarnessProtocolCodexThreadReadResult: Codable, Equatable, Sendable {
    let thread: HarnessProtocolCodexThread
}

struct HarnessProtocolCodexThreadTurnsReadParams: Codable, Equatable, Sendable {
    let threadID: String
    let cursor: String?
    let limit: Int64
}

struct HarnessProtocolCodexHistoryParams: Codable, Equatable, Sendable {
    let workspacePath: String
    let cursor: String?
    let limit: Int64
}

struct HarnessProtocolCodexHistoryPageParams: Codable, Equatable, Sendable {
    let cursor: String?
    let limit: Int64
    var archived: Bool? = nil
}

struct HarnessProtocolCodexHistorySearchParams: Codable, Equatable, Sendable {
    let workspacePath: String
    let query: String
    let cursor: String?
    let limit: Int64
}

struct HarnessProtocolCodexThreadReference: Codable, Equatable, Sendable {
    let providerSessionID: String
}

struct HarnessProtocolCodexHistoryOccurrencesParams: Codable, Equatable, Sendable {
    let providerSessionID: String
    let query: String
    let cursor: String?
    let limit: Int64
}

struct HarnessProtocolCodexThreadSummary: Codable, Equatable, Sendable {
    let id: String
    let title: String
    let preview: String
    let workspacePath: String
    let updatedAt: Date
    let forkedFromID: String?
    var recencyAt: Date? = nil
}

struct HarnessProtocolCodexRecentThreadsPage: Codable, Equatable, Sendable {
    let threads: [HarnessProtocolCodexThreadSummary]
    let nextCursor: String?
}

struct HarnessProtocolCodexThreadSearchMatch: Codable, Equatable, Sendable {
    let thread: HarnessProtocolCodexThreadSummary
    let snippet: String?
}

struct HarnessProtocolCodexThreadSearchPage: Codable, Equatable, Sendable {
    let matches: [HarnessProtocolCodexThreadSearchMatch]
    let nextCursor: String?
}

struct HarnessProtocolCodexSearchOccurrence: Codable, Equatable, Sendable {
    let turnID: String
    let itemID: String
    let snippet: String
    let snippetMatchRange: CodexTextRange
    let turnCursor: String
}

struct HarnessProtocolCodexSearchOccurrencesPage: Codable, Equatable, Sendable {
    let occurrences: [HarnessProtocolCodexSearchOccurrence]
    let nextCursor: String?
}

struct HarnessProtocolCodexCollaborationMode: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let mode: String
    let model: String?
    let reasoningEffort: String?
}

struct HarnessProtocolCodexRunLocation: Codable, Equatable, Sendable {
    let id: String
    let displayName: String
}

struct HarnessProtocolCodexControlsCatalog: Codable, Equatable, Sendable {
    let collaborationModes: [HarnessProtocolCodexCollaborationMode]
    let runLocations: [HarnessProtocolCodexRunLocation]
}

struct HarnessProtocolCodexWorkspaceParams: Codable, Equatable, Sendable {
    let workspacePath: String
}

struct HarnessProtocolCodexSkill: Codable, Equatable, Sendable {
    let name: String
    let displayName: String
    let description: String
    let enabled: Bool
    let scope: String
    let path: String
}

struct HarnessProtocolCodexSkillsCatalog: Codable, Equatable, Sendable {
    let skills: [HarnessProtocolCodexSkill]
}

struct HarnessProtocolCodexPlugin: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let displayName: String
    let description: String?
    let installed: Bool
    let enabled: Bool
    let availability: String
    let marketplace: String
}

struct HarnessProtocolCodexPluginsCatalog: Codable, Equatable, Sendable {
    let plugins: [HarnessProtocolCodexPlugin]
}

struct HarnessProtocolCodexControlsReadParams: Codable, Equatable, Sendable {
    let localSessionID: UUID
}

struct HarnessProtocolCodexCollaborationSetParams: Codable, Equatable, Sendable {
    let localSessionID: UUID
    let modeID: String?
}

struct HarnessProtocolCodexRunLocationSetParams: Codable, Equatable, Sendable {
    let localSessionID: UUID
    let runLocationID: String
}

struct HarnessProtocolCodexForkParams: Codable, Equatable, Sendable {
    let localSessionID: UUID
    let newLocalSessionID: UUID
    var throughTurnID: String? = nil
}

struct HarnessProtocolCodexConversationEditParams: Codable, Equatable, Sendable {
    let localSessionID: UUID
    let edit: ConversationEditState
}

struct HarnessProtocolCodexTurnRetryParams: Codable, Equatable, Sendable {
    let localSessionID: UUID
    let expectedTurnID: String
}

struct HarnessProtocolCodexTurnContinueParams: Codable, Equatable, Sendable {
    let localSessionID: UUID
    var cut: TurnCut? = nil
}

struct HarnessProtocolCodexTurnContinueResult: Codable, Equatable, Sendable {
    let started: Bool
    let activeTurnID: String?
}

struct HarnessProtocolCodexReviewStartParams: Codable, Equatable, Sendable {
    let localSessionID: UUID
    let clientTurnID: String
    var target: CodexReviewTarget? = nil
}

struct HarnessProtocolCodexCompactParams: Codable, Equatable, Sendable {
    let localSessionID: UUID
}

struct HarnessProtocolCodexThreadRenameParams: Codable, Equatable, Sendable {
    let localSessionID: UUID
    let name: String
}

struct HarnessProtocolCodexTaskTitleSuggestParams: Codable, Equatable, Sendable {
    let excerpt: String
}

struct HarnessProtocolCodexTaskTitleSuggestResult: Codable, Equatable, Sendable {
    let title: String
}

enum HarnessProtocolCodexServerResponseKind: String, Codable, Equatable, Sendable {
    case command
    case fileChange = "file_change"
    case permissions
    case toolUserInput = "tool_user_input"
    case mcpElicitation = "mcp_elicitation"
    case dynamicToolCall = "dynamic_tool_call"
    case legacyReview = "legacy_review"
}

struct HarnessProtocolCodexServerResponse: Codable, Equatable, Sendable {
    let kind: HarnessProtocolCodexServerResponseKind
    let decision: JSONValue?
    let permissions: JSONValue?
    let scope: String?
    let strictAutoReview: Bool?
    let answers: [String: [String]]?
    let action: String?
    let content: JSONValue?
    let contentItems: [JSONValue]?
    let success: Bool?
    var meta: JSONValue? = nil
}

struct HarnessProtocolCodexServerRequestRespondParams: Codable, Equatable, Sendable {
    let localSessionID: UUID
    let requestID: String
    let response: HarnessProtocolCodexServerResponse
}
