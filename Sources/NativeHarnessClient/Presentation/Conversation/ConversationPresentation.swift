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

    mutating func showProviderRetry(_ retry: HarnessProviderRetry?) {
        guard let retry, let last = turns.indices.last, turns[last].status == .running else { return }
        turns[last].progress = .reconnecting(ProviderNoticeText.retry(retry))
    }

    var firstHistoryMatch: String? {
        turns.first { turn in
            [turn.prompt, turn.notices, turn.work, turn.answers].contains { $0.contains(where: \.isHistoryMatch) }
        }?.id
    }

    func turnID(holding callID: String) -> String? {
        turns.first { turn in
            [turn.prompt, turn.notices, turn.work, turn.answers].contains { $0.contains { $0.isCall(callID) } }
        }?.id
    }
}

extension ConversationItem {
    func isCall(_ callID: String) -> Bool {
        switch source {
        case let .codex(codexItem, _): return codexItem.id == callID
        case let .transcript(entry):
            if case let .activity(activity, _) = entry.content { return activity.id == callID }
            return false
        }
    }
}

enum ConversationEarlierTurns: Equatable, Sendable {
    case none
    case provider(cursor: String)
    case providerFile
    case local(hiddenCount: Int)
}

struct ConversationTurn: Identifiable, Equatable, Sendable, CustomReflectable {
    private final class Storage: @unchecked Sendable {
        let id: String
        var status: ConversationTurnStatus
        var timing: ConversationTurnTiming
        var prompt: [ConversationItem]
        var notices: [ConversationItem]
        var plan: ConversationPlan?
        var work: [ConversationItem]
        var answers: [ConversationItem]
        var requests: [ConversationRequest]
        var outcome: ConversationTurnOutcome?
        var progress: ConversationTurnProgress
        var hasWorkDetails: Bool
        var hasMoreItems: Bool
        var showsHeader: Bool
        var actions: ConversationTurnActions
        var recordOrder: [String]

        init(
            id: String,
            status: ConversationTurnStatus,
            timing: ConversationTurnTiming,
            prompt: [ConversationItem],
            notices: [ConversationItem],
            plan: ConversationPlan?,
            work: [ConversationItem],
            answers: [ConversationItem],
            requests: [ConversationRequest],
            outcome: ConversationTurnOutcome?,
            progress: ConversationTurnProgress,
            hasWorkDetails: Bool,
            hasMoreItems: Bool,
            showsHeader: Bool,
            actions: ConversationTurnActions,
            recordOrder: [String]
        ) {
            self.id = id
            self.status = status
            self.timing = timing
            self.prompt = prompt
            self.notices = notices
            self.plan = plan
            self.work = work
            self.answers = answers
            self.requests = requests
            self.outcome = outcome
            self.progress = progress
            self.hasWorkDetails = hasWorkDetails
            self.hasMoreItems = hasMoreItems
            self.showsHeader = showsHeader
            self.actions = actions
            self.recordOrder = recordOrder
        }

        func copy() -> Storage {
            Storage(
                id: id, status: status, timing: timing, prompt: prompt, notices: notices, plan: plan, work: work,
                answers: answers, requests: requests, outcome: outcome, progress: progress,
                hasWorkDetails: hasWorkDetails, hasMoreItems: hasMoreItems, showsHeader: showsHeader, actions: actions,
                recordOrder: recordOrder
            )
        }
    }

    private var storage: Storage

    init(
        id: String,
        status: ConversationTurnStatus,
        timing: ConversationTurnTiming,
        prompt: [ConversationItem] = [],
        notices: [ConversationItem] = [],
        plan: ConversationPlan? = nil,
        work: [ConversationItem] = [],
        answers: [ConversationItem] = [],
        requests: [ConversationRequest] = [],
        outcome: ConversationTurnOutcome? = nil,
        progress: ConversationTurnProgress = .none,
        hasWorkDetails: Bool = false,
        hasMoreItems: Bool = false,
        showsHeader: Bool = false,
        actions: ConversationTurnActions = ConversationTurnActions(),
        recordOrder: [String] = []
    ) {
        storage = Storage(
            id: id, status: status, timing: timing, prompt: prompt, notices: notices, plan: plan, work: work,
            answers: answers, requests: requests, outcome: outcome, progress: progress, hasWorkDetails: hasWorkDetails,
            hasMoreItems: hasMoreItems, showsHeader: showsHeader, actions: actions, recordOrder: recordOrder
        )
    }

    private mutating func ensureUnique() {
        if !isKnownUniquelyReferenced(&storage) { storage = storage.copy() }
    }

    var customMirror: Mirror { Mirror(reflecting: storage) }

    var id: String { storage.id }
    var status: ConversationTurnStatus {
        get { storage.status }
        set { ensureUnique(); storage.status = newValue }
    }
    var timing: ConversationTurnTiming {
        get { storage.timing }
        set { ensureUnique(); storage.timing = newValue }
    }
    var prompt: [ConversationItem] {
        get { storage.prompt }
        set { ensureUnique(); storage.prompt = newValue }
    }
    var notices: [ConversationItem] {
        get { storage.notices }
        set { ensureUnique(); storage.notices = newValue }
    }
    var plan: ConversationPlan? {
        get { storage.plan }
        set { ensureUnique(); storage.plan = newValue }
    }
    var work: [ConversationItem] {
        get { storage.work }
        set { ensureUnique(); storage.work = newValue }
    }
    var answers: [ConversationItem] {
        get { storage.answers }
        set { ensureUnique(); storage.answers = newValue }
    }
    var requests: [ConversationRequest] {
        get { storage.requests }
        set { ensureUnique(); storage.requests = newValue }
    }
    var outcome: ConversationTurnOutcome? {
        get { storage.outcome }
        set { ensureUnique(); storage.outcome = newValue }
    }
    var progress: ConversationTurnProgress {
        get { storage.progress }
        set { ensureUnique(); storage.progress = newValue }
    }
    var hasWorkDetails: Bool {
        get { storage.hasWorkDetails }
        set { ensureUnique(); storage.hasWorkDetails = newValue }
    }
    var hasMoreItems: Bool {
        get { storage.hasMoreItems }
        set { ensureUnique(); storage.hasMoreItems = newValue }
    }
    var showsHeader: Bool {
        get { storage.showsHeader }
        set { ensureUnique(); storage.showsHeader = newValue }
    }
    var actions: ConversationTurnActions {
        get { storage.actions }
        set { ensureUnique(); storage.actions = newValue }
    }
    var recordOrder: [String] {
        get { storage.recordOrder }
        set { ensureUnique(); storage.recordOrder = newValue }
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        let left = lhs.storage, right = rhs.storage
        if left === right { return true }
        return left.id == right.id && left.status == right.status && left.progress == right.progress
            && left.outcome == right.outcome
            && left.hasWorkDetails == right.hasWorkDetails && left.hasMoreItems == right.hasMoreItems
            && left.showsHeader == right.showsHeader
            && left.work.count == right.work.count && left.answers.count == right.answers.count
            && left.prompt.count == right.prompt.count && left.notices.count == right.notices.count
            && left.requests.count == right.requests.count && left.recordOrder.count == right.recordOrder.count
            && left.answers == right.answers && left.requests == right.requests && left.timing == right.timing
            && left.work.last == right.work.last && left.prompt == right.prompt && left.notices == right.notices
            && left.plan == right.plan && left.actions == right.actions
            && left.work == right.work && left.recordOrder == right.recordOrder
    }

    static let comparedPropertyCount = 16

    func sharesStorage(with other: ConversationTurn) -> Bool { storage === other.storage }

    func isUnchanged(from earlier: ConversationTurn) -> Bool {
        let left = storage, right = earlier.storage
        if left === right { return true }
        return left.id == right.id && left.status == right.status && left.progress == right.progress
            && left.outcome == right.outcome
            && left.hasWorkDetails == right.hasWorkDetails && left.hasMoreItems == right.hasMoreItems
            && left.showsHeader == right.showsHeader && left.timing == right.timing && left.plan == right.plan
            && left.actions == right.actions
            && left.prompt.sharesStorage(with: right.prompt) && left.notices.sharesStorage(with: right.notices)
            && left.work.sharesStorage(with: right.work) && left.answers.sharesStorage(with: right.answers)
            && left.requests.sharesStorage(with: right.requests) && left.recordOrder.sharesStorage(with: right.recordOrder)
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

    var words: String {
        switch self {
        case .running: L10n.string("Running")
        case .completed: L10n.string("Completed")
        case .interrupted: L10n.string("Interrupted")
        case .failed: L10n.string("Failed")
        case .unknown: L10n.string("Unknown")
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

    var error: ConversationTurnError? {
        if case let .error(error) = self { error } else { nil }
    }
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

struct ConversationItem: Identifiable, Equatable, Sendable, CustomReflectable {
    private final class Storage: @unchecked Sendable {
        let id: String
        var kind: ConversationItemKind
        var phase: ConversationItemPhase
        var isHistoryMatch: Bool
        var source: ConversationItemSource
        var details: ConversationCopyDetails?
        var promptAttachments: CodexPromptAttachments?
        var taskMessage: TaskMessage?
        var backgroundTaskNotice: ClaudeTaskNotification?
        var isSystemNotice: Bool
        var isSentWhileWorking: Bool
        var isUnmarkedAnswer: Bool
        var wasRefusedForApproval: Bool
        var isSummary: Bool
        var recordedAt: Date?
        var isReadByQuestionCard: Bool

        init(
            id: String,
            kind: ConversationItemKind,
            phase: ConversationItemPhase,
            isHistoryMatch: Bool,
            source: ConversationItemSource,
            details: ConversationCopyDetails?,
            promptAttachments: CodexPromptAttachments?,
            taskMessage: TaskMessage?,
            backgroundTaskNotice: ClaudeTaskNotification?,
            isSystemNotice: Bool,
            isSentWhileWorking: Bool,
            isUnmarkedAnswer: Bool,
            wasRefusedForApproval: Bool,
            isSummary: Bool,
            recordedAt: Date?,
            isReadByQuestionCard: Bool
        ) {
            self.id = id
            self.kind = kind
            self.phase = phase
            self.isHistoryMatch = isHistoryMatch
            self.source = source
            self.details = details
            self.promptAttachments = promptAttachments
            self.taskMessage = taskMessage
            self.backgroundTaskNotice = backgroundTaskNotice
            self.isSystemNotice = isSystemNotice
            self.isSentWhileWorking = isSentWhileWorking
            self.isUnmarkedAnswer = isUnmarkedAnswer
            self.wasRefusedForApproval = wasRefusedForApproval
            self.isSummary = isSummary
            self.recordedAt = recordedAt
            self.isReadByQuestionCard = isReadByQuestionCard
        }

        func copy() -> Storage {
            Storage(
                id: id, kind: kind, phase: phase, isHistoryMatch: isHistoryMatch, source: source,
                details: details, promptAttachments: promptAttachments, taskMessage: taskMessage,
                backgroundTaskNotice: backgroundTaskNotice, isSystemNotice: isSystemNotice,
                isSentWhileWorking: isSentWhileWorking, isUnmarkedAnswer: isUnmarkedAnswer,
                wasRefusedForApproval: wasRefusedForApproval, isSummary: isSummary, recordedAt: recordedAt,
                isReadByQuestionCard: isReadByQuestionCard
            )
        }
    }

    private var storage: Storage

    init(
        id: String,
        kind: ConversationItemKind,
        phase: ConversationItemPhase,
        isHistoryMatch: Bool = false,
        source: ConversationItemSource,
        copyDetails: String? = nil,
        promptAttachments: CodexPromptAttachments? = nil,
        taskMessage: TaskMessage? = nil,
        backgroundTaskNotice: ClaudeTaskNotification? = nil,
        isSystemNotice: Bool = false,
        isSentWhileWorking: Bool = false,
        isUnmarkedAnswer: Bool = false,
        wasRefusedForApproval: Bool = false,
        isSummary: Bool = false,
        recordedAt: Date? = nil,
        isReadByQuestionCard: Bool = false
    ) {
        storage = Storage(
            id: id, kind: kind, phase: phase, isHistoryMatch: isHistoryMatch, source: source,
            details: copyDetails.map(ConversationCopyDetails.text),
            promptAttachments: promptAttachments, taskMessage: taskMessage, backgroundTaskNotice: backgroundTaskNotice,
            isSystemNotice: isSystemNotice, isSentWhileWorking: isSentWhileWorking, isUnmarkedAnswer: isUnmarkedAnswer,
            wasRefusedForApproval: wasRefusedForApproval, isSummary: isSummary, recordedAt: recordedAt,
            isReadByQuestionCard: isReadByQuestionCard
        )
    }

    private mutating func ensureUnique() {
        if !isKnownUniquelyReferenced(&storage) { storage = storage.copy() }
    }

    static let comparedPropertyCount = 16

    var customMirror: Mirror { Mirror(reflecting: storage) }

    var id: String { storage.id }
    var kind: ConversationItemKind {
        get { storage.kind }
        set { ensureUnique(); storage.kind = newValue }
    }
    var phase: ConversationItemPhase {
        get { storage.phase }
        set { ensureUnique(); storage.phase = newValue }
    }
    var isHistoryMatch: Bool {
        get { storage.isHistoryMatch }
        set { ensureUnique(); storage.isHistoryMatch = newValue }
    }
    var source: ConversationItemSource {
        get { storage.source }
        set { ensureUnique(); storage.source = newValue }
    }
    var copyDetails: String? {
        get {
            switch storage.details {
            case .ofSource: storage.source.copyDetails
            case let .text(text): text
            case nil: nil
            }
        }
        set { details = newValue.map(ConversationCopyDetails.text) }
    }
    var details: ConversationCopyDetails? {
        get { storage.details }
        set { ensureUnique(); storage.details = newValue }
    }
    var hasCopyDetails: Bool { storage.details != nil }
    var promptAttachments: CodexPromptAttachments? {
        get { storage.promptAttachments }
        set { ensureUnique(); storage.promptAttachments = newValue }
    }
    var taskMessage: TaskMessage? {
        get { storage.taskMessage }
        set { ensureUnique(); storage.taskMessage = newValue }
    }
    var backgroundTaskNotice: ClaudeTaskNotification? {
        get { storage.backgroundTaskNotice }
        set { ensureUnique(); storage.backgroundTaskNotice = newValue }
    }
    var isSystemNotice: Bool {
        get { storage.isSystemNotice }
        set { ensureUnique(); storage.isSystemNotice = newValue }
    }
    var isSentWhileWorking: Bool {
        get { storage.isSentWhileWorking }
        set { ensureUnique(); storage.isSentWhileWorking = newValue }
    }
    var isUnmarkedAnswer: Bool {
        get { storage.isUnmarkedAnswer }
        set { ensureUnique(); storage.isUnmarkedAnswer = newValue }
    }
    var wasRefusedForApproval: Bool {
        get { storage.wasRefusedForApproval }
        set { ensureUnique(); storage.wasRefusedForApproval = newValue }
    }
    var isSummary: Bool {
        get { storage.isSummary }
        set { ensureUnique(); storage.isSummary = newValue }
    }
    var recordedAt: Date? {
        get { storage.recordedAt }
        set { ensureUnique(); storage.recordedAt = newValue }
    }
    var isReadByQuestionCard: Bool {
        get { storage.isReadByQuestionCard }
        set { ensureUnique(); storage.isReadByQuestionCard = newValue }
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        let left = lhs.storage, right = rhs.storage
        if left === right { return true }
        return left.id == right.id && left.phase == right.phase && left.isHistoryMatch == right.isHistoryMatch
            && left.isSystemNotice == right.isSystemNotice && left.isSentWhileWorking == right.isSentWhileWorking
            && left.isUnmarkedAnswer == right.isUnmarkedAnswer
            && left.wasRefusedForApproval == right.wasRefusedForApproval && left.isSummary == right.isSummary
            && left.isReadByQuestionCard == right.isReadByQuestionCard && left.recordedAt == right.recordedAt
            && left.kind == right.kind && left.source == right.source && lhs.copiesTheSame(as: rhs)
            && left.promptAttachments == right.promptAttachments && left.taskMessage == right.taskMessage
            && left.backgroundTaskNotice == right.backgroundTaskNotice
    }

    private func copiesTheSame(as other: ConversationItem) -> Bool {
        switch (details, other.details) {
        case (nil, nil), (.ofSource, .ofSource): true
        case (nil, _), (_, nil): false
        default: copyDetails == other.copyDetails
        }
    }

    var isPersonMessage: Bool {
        guard case .userMessage = kind else { return false }
        return taskMessage == nil && !isNotice
    }

    var isNotice: Bool { backgroundTaskNotice != nil || isSystemNotice }

    func differsOnlyInOutput(from other: ConversationItem) -> Bool {
        guard case var .command(command) = kind, case let .command(next) = other.kind,
              command.output?.isEmpty == false, next.output?.isEmpty == false,
              hasCopyDetails == other.hasCopyDetails else { return false }
        command.output = next.output
        command.liveOutputHeadByteCount = next.liveOutputHeadByteCount
        var item = self
        item.kind = .command(command)
        item.details = other.details
        item.source = other.source
        return item == other
    }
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

    var copyDetails: String? {
        switch self {
        case let .codex(item, turnID):
            return CodexWorkSurfaceProjection.itemHandoff(for: item, turnID: turnID)?.payload
        case let .transcript(entry):
            guard case let .activity(activity, _) = entry.content else { return nil }
            return ConversationActivityProjection.copyDetails(activity)
        }
    }
}

enum ConversationCopyDetails: Equatable, Sendable {
    case text(String)
    case ofSource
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
    var shell: ConversationCommandShell? = nil
}

enum ConversationCommandShell: Equatable, Sendable {
    case bash
    case powerShell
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
    var id: String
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

    var unknownPhase: String? {
        guard case let .codex(item, _) = source, case let .agentMessage(message) = item.content,
              case let .unknown(phase) = message.phase else { return nil }
        return phase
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
