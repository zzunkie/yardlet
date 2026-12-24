import Foundation

struct ConversationPresentation: Equatable, Sendable {
    let harness: HarnessKind
    var turns: [ConversationTurn]
    var earlier: ConversationEarlierTurns = .none
    var pendingRequestIDs: Set<String> = []
    var tokenUsage: CodexThreadTokenUsage? = nil
    var limitCardEntryID: UUID? = nil

    func composerPlan(hasWaitingRequest: Bool) -> ConversationPlan? {
        guard !hasWaitingRequest, let turn = turns.last, let plan = turn.plan, !plan.steps.isEmpty,
              turn.status == .running || plan.completedCount < plan.steps.count else { return nil }
        return plan
    }

    func latestLimitCard(in entries: [TranscriptEntry]?) -> UUID? {
        if let entries { return UsageLimitContinuation.card(in: entries)?.id }
        if let limitCardEntryID { return limitCardEntryID }
        guard case let .usageLimit(_, entryID)? = turns.last?.outcome else { return nil }
        return entryID
    }
}

enum ConversationEarlierTurns: Equatable, Sendable {
    case none
    case provider(cursor: String)
    case providerFile
    case local(hiddenCount: Int)
}

struct ConversationTurn: Identifiable, Equatable, Sendable {
    let id: String
    var status: ConversationTurnStatus
    var timing: ConversationTurnTiming
    var prompt: [ConversationItem] = []
    var notices: [ConversationItem] = []
    var plan: ConversationPlan? = nil
    var work: [ConversationItem] = []
    var answers: [ConversationItem] = []
    var requests: [ConversationRequest] = []
    var outcome: ConversationTurnOutcome? = nil
    var progress: ConversationTurnProgress = .none
    var hasWorkDetails: Bool = false
    var hasMoreItems: Bool = false
    var showsHeader: Bool = false
    var actions: ConversationTurnActions = ConversationTurnActions()
    var recordOrder: [String] = []

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.status == rhs.status && lhs.progress == rhs.progress
            && lhs.outcome == rhs.outcome
            && lhs.hasWorkDetails == rhs.hasWorkDetails && lhs.hasMoreItems == rhs.hasMoreItems
            && lhs.showsHeader == rhs.showsHeader
            && lhs.work.count == rhs.work.count && lhs.answers.count == rhs.answers.count
            && lhs.prompt.count == rhs.prompt.count && lhs.notices.count == rhs.notices.count
            && lhs.requests.count == rhs.requests.count && lhs.recordOrder.count == rhs.recordOrder.count
            && lhs.answers == rhs.answers && lhs.requests == rhs.requests && lhs.timing == rhs.timing
            && lhs.work.last == rhs.work.last && lhs.prompt == rhs.prompt && lhs.notices == rhs.notices
            && lhs.plan == rhs.plan && lhs.actions == rhs.actions
            && lhs.work == rhs.work && lhs.recordOrder == rhs.recordOrder
    }

    static let comparedPropertyCount = 16

    func isUnchanged(from earlier: ConversationTurn) -> Bool {
        id == earlier.id && status == earlier.status && progress == earlier.progress && outcome == earlier.outcome
            && hasWorkDetails == earlier.hasWorkDetails && hasMoreItems == earlier.hasMoreItems
            && showsHeader == earlier.showsHeader && timing == earlier.timing && plan == earlier.plan
            && actions == earlier.actions
            && prompt.sharesStorage(with: earlier.prompt) && notices.sharesStorage(with: earlier.notices)
            && work.sharesStorage(with: earlier.work) && answers.sharesStorage(with: earlier.answers)
            && requests.sharesStorage(with: earlier.requests) && recordOrder.sharesStorage(with: earlier.recordOrder)
    }
}

enum ConversationTurnStatus: Equatable, Sendable {
    case running
    case completed
    case interrupted
    case failed
    case unknown(String?)

    var isTerminal: Bool {
        switch self {
        case .completed, .interrupted, .failed: true
        case .running, .unknown: false
        }
    }
}

struct ConversationTurnTiming: Equatable, Sendable {
    var startedAt: Date? = nil
    var completedAt: Date? = nil
    var durationMilliseconds: Int64? = nil
    var isApproximate: Bool = false
}

enum ConversationTurnProgress: Equatable, Sendable {
    case none
    case thinking
    case reconnecting(String)
}

enum ConversationTurnOutcome: Equatable, Sendable {
    case error(ConversationTurnError)
    case usageLimit(HarnessRateLimit, entryID: UUID)
}

struct ConversationTurnError: Equatable, Sendable {
    var title: String?
    var message: String
    var isRecoverable: Bool
    var entryID: UUID? = nil

    var summary: String { TranscriptRecoveryProjection.errorSummary(message) }
}

struct ConversationTurnActions: Equatable, Sendable {
    var editDraft: CodexComposerDraft? = nil
    var canEdit: Bool = false
    var canFork: Bool = false
    var canRetry: Bool = false
    var planToImplement: String? = nil
    var questionsToAnswer: [CodexAsyncQuestion] = []
    var answeredQuestions: ConversationAnsweredAsyncQuestions? = nil
    var editLatest: ConversationMessageTarget? = nil
    var restoreFiles: ConversationMessageTarget? = nil
    var editsTurnInComposer: Bool = false

    var failedRequestDraft: CodexComposerDraft? { canEdit ? editDraft : nil }
}

struct ConversationMessageTarget: Equatable, Sendable {
    let entryID: UUID
    let text: String
}

struct ConversationPlan: Equatable, Sendable {
    struct Step: Identifiable, Equatable, Sendable {
        let id: String
        var text: String
        var status: StepStatus
    }

    enum StepStatus: Equatable, Sendable {
        case pending
        case inProgress
        case completed
        case unknown(String)
    }

    var explanation: String?
    let steps: [Step]
    var source: ConversationItemSource? = nil
    let completedCount: Int
    let headlineStep: Step?

    init(explanation: String?, steps: [Step], source: ConversationItemSource? = nil) {
        self.explanation = explanation
        self.steps = steps
        self.source = source
        completedCount = steps.count { $0.status == .completed }
        headlineStep = steps.first { $0.status == .inProgress }
            ?? steps.first { $0.status != .completed } ?? steps.last
    }

    init(codex plan: CodexPlanState) {
        self.init(explanation: plan.explanation, steps: plan.steps.map { step in
            let status: StepStatus = switch step.status {
            case .pending: .pending
            case .inProgress: .inProgress
            case .completed: .completed
            case let .unknown(value): .unknown(value)
            }
            return Step(id: step.id, text: step.text, status: status)
        })
    }
}

struct ConversationItem: Identifiable, Equatable, Sendable {
    let id: String
    var kind: ConversationItemKind
    var phase: ConversationItemPhase
    var isHistoryMatch: Bool = false
    var source: ConversationItemSource
    var copyDetails: String? = nil
    var promptAttachments: CodexPromptAttachments? = nil
    var taskMessage: TaskMessage? = nil
    var backgroundTaskNotice: ClaudeTaskNotification? = nil
    var isSystemNotice: Bool = false
    var isSentWhileWorking: Bool = false
    var isUnmarkedAnswer: Bool = false
    var wasRefusedForApproval: Bool = false
    var isSummary: Bool = false
    var recordedAt: Date? = nil
    var isReadByQuestionCard: Bool = false

    var isPersonMessage: Bool {
        guard case .userMessage = kind else { return false }
        return taskMessage == nil && !isNotice
    }

    var isNotice: Bool { backgroundTaskNotice != nil || isSystemNotice }
}

enum ConversationItemPhase: Equatable, Sendable {
    case running
    case completed
    case failed
    case stopped
}

enum ConversationItemSource: Equatable, Sendable {
    case codex(CodexItemState, turnID: String)
    case transcript(TranscriptEntry)
}

enum ConversationItemKind: Equatable, Sendable {
    case userMessage(text: String, images: [TranscriptImageAttachment])
    case scheduledTaskMessage(ConversationScheduledTaskMessage)
    case shellCommand(ClaudeBashMessage, entryID: UUID)
    case answer(text: String, isStreaming: Bool)
    case commentary(text: String, isStreaming: Bool)
    case reasoning(summary: String?, detail: String?, isStreaming: Bool)
    case proposedPlan(text: String, isWriting: Bool)
    case command(ConversationCommand)
    case fileChange(ConversationFileChange)
    case tool(ConversationTool)
    case subagent(ConversationSubagent)
    case taskSuggestion(ConversationTaskSuggestion)
    case scheduleCreated(ConversationScheduleCreation)
    case settingChanged(ConversationSettingChange)
    case notice(CodexNoticeItem)
    case compaction(HarnessContextCompaction)
    case request(ConversationRequest)
    case outcome(ConversationTurnOutcome)
}

struct ConversationCommand: Equatable, Sendable {
    var words: [ConversationLineWords]? = nil
    var command: String
    var workingDirectory: String?
    var status: String
    var output: String?
    var exitCode: Int64?
    var durationMilliseconds: Int64?
    var liveOutputHeadByteCount: Int?
    var isApproved: Bool = false
    var isBackground: Bool = false
    var actions: [ConversationCommandAction] = []
    var description: String? = nil
    var task: ConversationCommandTask? = nil
}

struct ConversationCommandTask: Equatable, Sendable {
    var activityID: String
    var reference: HarnessSubtaskReference
}

struct ConversationFileChange: Equatable, Sendable {
    var rows: [CodexFileChangeCardProjection.Row]
    var handoffs: [CodexChangeHandoff]
    var errorMessage: String? = nil
    var isApproved: Bool = false
    var placesRowsInWorkspace: Bool = false
}

struct ConversationTool: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case activity(String)
        case mcp
        case dynamic
        case webSearch
        case imageView
        case imageGeneration
        case sleep
        case review
        case hook
        case unknown(type: String?)
        case worded([ConversationLineWords])
    }

    var kind: Kind
    var name: String
    var status: String? = nil
    var input: String? = nil
    var output: String? = nil
    var diff: HarnessActivityDiff? = nil
    var diffs: [HarnessActivityDiff] = []
    var lineCounts: CodexFileChangeCardProjection.LineCounts? = nil
    var loadsDetailOnOpen = false
    var errorMessage: String? = nil
    var isBackground: Bool = false
    var isApproved: Bool = false
    var detail: String? = nil
    var mcpResult: CodexMCPResultProjection? = nil
    var images: [TranscriptImageAttachment] = []
    var connector: ConnectorToolLabels.Label? = nil
    var view: ConversationConnectorView? = nil
    var widget: ConversationWidget? = nil

    var drawsView: Bool { view != nil || widget != nil }
}

struct ConversationSubagent: Equatable, Sendable {
    var title: String
    var status: String?
    var detail: String?
    var routes: [ConversationSubagentRoute]
    var isApproved: Bool = false
    var kind: String? = nil
    var input: String? = nil
    var output: String? = nil
    var isBackground: Bool = false
    var model: String? = nil
    var harnessLabel: String? = nil

    static func name(asked prompt: String?) -> String? {
        guard let line = prompt?.split(whereSeparator: \.isNewline).first?.trimmingCharacters(in: .whitespaces),
              !line.isEmpty else { return nil }
        return line.count > 80 ? String(line.prefix(79)) + "…" : line
    }
}

enum ConversationSubagentRoute: Equatable, Sendable {
    case codexThread(String)
    case harnessSubtask(HarnessSubtaskReference, activityID: String)
    case yardletAgent(agentID: String?, prompt: String)
}

struct ConversationRequest: Identifiable, Equatable, Sendable {
    let id: String
    var title: String
    var detail: String? = nil
    var command: String? = nil
    var preview: PermissionRequestPreview? = nil
    var form: ConversationRequestForm? = nil
    var state: ConversationRequestState
    var responses: [ConversationRequestResponse] = []
    var toolCallID: String? = nil
    var providerActions: [PermissionRequestAction] = []
    var unanswerableReason: String? = nil
    var method: String? = nil
    var recordedAnswers: [String: ConversationQuestionAnswer]? = nil
    var hostMessage: String? = nil
    var source: ConversationRequestSource

    var asksForAnswer: Bool {
        switch form {
        case .choices, .freeText, .mcpForm: true
        case .planReview, nil: false
        }
    }

    var isAnsweredQuestion: Bool {
        isQuestion && (state == .answered || state == .allowed)
    }

    var isQuestion: Bool {
        switch form {
        case .choices, .freeText: true
        case .planReview, .mcpForm, nil: false
        }
    }

    var codexContext: CodexRequestContextProjection? {
        switch source {
        case let .codexApproval(approval): CodexRequestContextProjection(params: approval.raw)
        case let .codexServerRequest(request): CodexRequestContextProjection(params: request.params)
        case .transcript: hostMessage.map { CodexRequestContextProjection(messages: [$0]) }
        }
    }
}

enum ConversationRequestState: Equatable, Sendable {
    case pending
    case allowed
    case denied
    case answered
    case expired(message: String?)
    case rejected(message: String)
}

enum ConversationRequestForm: Equatable, Sendable {
    case choices([PermissionQuestion])
    case planReview(String)
    case freeText([ConversationRequestQuestion])
    case mcpForm(CodexMCPElicitationForm)
}

struct ConversationRequestQuestion: Identifiable, Equatable, Sendable {
    let id: String
    var text: String?
    var header: String? = nil
    var options: [PermissionQuestionOption] = []
    var allowsCustomAnswer: Bool = true
    var isSecret: Bool = false
}

struct ConversationQuestionAnswer: Equatable, Sendable {
    var options: [String] = []
    var custom: String? = nil

    var values: [String] { options + (custom.map { [$0] } ?? []) }

    func text(isSecret: Bool) -> String {
        isSecret ? String(repeating: "•", count: 8) : values.joined(separator: ", ")
    }
}

struct ConversationAnsweredAsyncQuestions: Equatable, Sendable {
    let questions: [CodexAsyncQuestion]
    let answers: [String: ConversationQuestionAnswer]
}

struct ConversationRequestResponse: Equatable, Sendable {
    enum Role: Equatable, Sendable {
        case primary
        case secondary
        case destructive
    }

    var title: String
    var role: Role
    var route: ConversationRequestRoute
    var text: LocalizedText? = nil
}

extension ConversationRequestResponse {
    init(_ text: LocalizedText, role: Role, route: ConversationRequestRoute) {
        self.init(title: text.resolved, role: role, route: route, text: text)
    }
}

enum ConversationRequestRoute: Equatable, Sendable {
    case decision(PermissionDecision)
    case providerAction(PermissionRequestAction)
    case structured
    case answer(PermissionStructuredAnswer)
    case codex(CodexServerRequestResponse)

    var isPlainDenial: Bool {
        switch self {
        case .decision(.deny): true
        case let .providerAction(action):
            action.decision == .deny && PermissionActionPreference.scope(id: action.id, intent: action.kind) != .broad
        default: false
        }
    }
}

enum ConversationRequestSource: Equatable, Sendable {
    case codexApproval(CodexApprovalState)
    case codexServerRequest(CodexServerRequestState)
    case transcript(TranscriptEntry)
}

extension ConversationItem {
    var sentText: String? {
        switch kind {
        case let .userMessage(text, _): text
        case let .scheduledTaskMessage(message): message.instructions
        default: nil
        }
    }

    var isVisibleAgentOutput: Bool {
        switch kind {
        case let .answer(text, _), let .commentary(text, _), let .proposedPlan(text, _):
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default:
            false
        }
    }
}

enum ConversationTurnPart: Identifiable, Equatable, Sendable {
    case item(ConversationItem)
    case request(ConversationRequest)
    case plan(ConversationPlan)
    case outcome(ConversationTurnOutcome)

    var id: String {
        switch self {
        case let .item(item): item.id
        case let .request(request): request.recordID
        case let .plan(plan): plan.recordID ?? "plan"
        case let .outcome(outcome): outcome.recordID ?? "outcome"
        }
    }
}

extension ConversationTurn {
    var partsInRecordOrder: [ConversationTurnPart] {
        guard !recordOrder.isEmpty else { return [] }
        var parts: [String: ConversationTurnPart] = [:]
        for item in prompt + notices + work + answers { parts[item.id] = .item(item) }
        for request in requests { parts[request.recordID] = .request(request) }
        if let plan, let id = plan.recordID { parts[id] = .plan(plan) }
        if let outcome, let id = outcome.recordID { parts[id] = .outcome(outcome) }
        return recordOrder.compactMap { parts[$0] }
    }
}

extension ConversationRequest {
    var recordID: String {
        if case let .transcript(entry) = source { return entry.id.uuidString }
        return id
    }
}

extension ConversationPlan {
    var recordID: String? {
        if case let .transcript(entry)? = source { return entry.id.uuidString }
        return nil
    }
}

extension ConversationTurnOutcome {
    var recordID: String? {
        switch self {
        case let .error(error): error.entryID?.uuidString
        case let .usageLimit(_, entryID): entryID.uuidString
        }
    }
}
