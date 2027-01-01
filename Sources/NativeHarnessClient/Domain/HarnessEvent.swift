import Foundation

struct HarnessSessionHandle: Codable, Equatable, Sendable {
    let harness: HarnessKind
    let localSessionID: UUID
    let providerSessionID: String
    let workspaceURL: URL
}

struct CreateHarnessSessionRequest: Codable, Equatable, Sendable {
    let localSessionID: UUID
    let workspaceURL: URL
    let initialPrompt: String?
    var title: String?
}

struct PermissionRequestAction: Codable, Equatable, Sendable {
    let id: String
    let label: String
    let decision: PermissionDecision
    let kind: String?
    var labelText: LocalizedText? = nil

    init(id: String, label: String, decision: PermissionDecision, kind: String?) {
        self.id = id
        self.label = label
        self.decision = decision
        self.kind = kind
    }

    init(id: String, text: LocalizedText, decision: PermissionDecision, kind: String?) {
        self.init(id: id, label: text.resolved, decision: decision, kind: kind)
        labelText = text
    }
}

struct PermissionQuestionOption: Codable, Equatable, Sendable {
    let label: String
    let description: String?
    let preview: String?

    init(label: String, description: String? = nil, preview: String? = nil) {
        self.label = label
        self.description = description
        self.preview = preview
    }
}

struct PermissionQuestion: Codable, Equatable, Sendable {
    let question: String
    let header: String?
    let options: [PermissionQuestionOption]
    let allowsMultipleSelections: Bool
    let allowsCustomAnswer: Bool
    let requiresAnswer: Bool

    init(
        question: String,
        header: String? = nil,
        options: [PermissionQuestionOption],
        allowsMultipleSelections: Bool = false,
        allowsCustomAnswer: Bool = false,
        requiresAnswer: Bool = false
    ) {
        self.question = question
        self.header = header
        self.options = options
        self.allowsMultipleSelections = allowsMultipleSelections
        self.allowsCustomAnswer = allowsCustomAnswer
        self.requiresAnswer = requiresAnswer
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        question = try container.decode(String.self, forKey: .question)
        header = try container.decodeIfPresent(String.self, forKey: .header)
        options = try container.decode([PermissionQuestionOption].self, forKey: .options)
        allowsMultipleSelections = try container.decode(Bool.self, forKey: .allowsMultipleSelections)
        allowsCustomAnswer = try container.decodeIfPresent(Bool.self, forKey: .allowsCustomAnswer) ?? false
        requiresAnswer = try container.decodeIfPresent(Bool.self, forKey: .requiresAnswer) ?? false
    }
}

enum PermissionRequestStructure: Codable, Equatable, Sendable {
    case questions([PermissionQuestion])
    case plan(String)
    case mcpForm(schema: JSONValue, order: [String]?)
}

extension PermissionRequestStructure {
    var takesAnswer: Bool {
        switch self {
        case .questions, .mcpForm: true
        case .plan: false
        }
    }
}

struct PermissionQuestionAnswer: Codable, Equatable, Sendable {
    let question: String
    let selectedLabels: [String]
    var customAnswer: String? = nil

    init(question: String, selectedLabels: [String], customAnswer: String? = nil) {
        self.question = question
        self.selectedLabels = selectedLabels
        self.customAnswer = customAnswer
    }

    var values: [String] { selectedLabels + (customAnswer.map { [$0] } ?? []) }
}

struct HarnessAnsweredQuestions: Codable, Equatable, Sendable {
    let questions: [PermissionQuestion]
    let answers: [PermissionQuestionAnswer]
    var answeredAt: Date? = nil
}

enum PermissionStructuredAnswer: Equatable, Sendable {
    case questions([PermissionQuestionAnswer])
    case denial(reason: String)
    case form(action: CodexMCPElicitationAction, content: JSONValue? = nil)

    var decision: PermissionDecision {
        switch self {
        case .questions: .allow
        case .denial: .deny
        case let .form(action, _): action == .accept ? .allow : .deny
        }
    }
}

struct PermissionRequest: Codable, Equatable, Sendable {
    let id: String
    let title: String
    let detail: String?
    let command: String?
    let actions: [PermissionRequestAction]
    let structured: PermissionRequestStructure?
    let toolCallID: String?
    let preview: PermissionRequestPreview?
    let requiresInAppAnswer: Bool

    init(
        id: String,
        title: String,
        detail: String?,
        command: String?,
        actions: [PermissionRequestAction] = [],
        structured: PermissionRequestStructure? = nil,
        toolCallID: String? = nil,
        preview: PermissionRequestPreview? = nil,
        requiresInAppAnswer: Bool = false
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.command = command
        self.actions = actions
        self.structured = structured
        self.toolCallID = toolCallID
        self.preview = preview
        self.requiresInAppAnswer = requiresInAppAnswer
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case detail
        case command
        case actions
        case structured
        case toolCallID
        case preview
        case requiresInAppAnswer
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        detail = try container.decodeIfPresent(String.self, forKey: .detail)
        command = try container.decodeIfPresent(String.self, forKey: .command)
        actions = try container.decodeIfPresent(
            [PermissionRequestAction].self,
            forKey: .actions
        ) ?? []
        structured = try container.decodeIfPresent(
            PermissionRequestStructure.self,
            forKey: .structured
        )
        toolCallID = try container.decodeIfPresent(String.self, forKey: .toolCallID)
        preview = try? container.decodeIfPresent(PermissionRequestPreview.self, forKey: .preview)
        requiresInAppAnswer = try container.decodeIfPresent(Bool.self, forKey: .requiresInAppAnswer) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(detail, forKey: .detail)
        try container.encodeIfPresent(command, forKey: .command)
        try container.encode(actions, forKey: .actions)
        try container.encodeIfPresent(structured, forKey: .structured)
        try container.encodeIfPresent(toolCallID, forKey: .toolCallID)
        try container.encodeIfPresent(preview, forKey: .preview)
        if requiresInAppAnswer { try container.encode(true, forKey: .requiresInAppAnswer) }
    }
}

enum PermissionDecision: String, Codable, Equatable, Sendable {
    case allow
    case deny
}

enum HarnessActivityOutcome: String, Codable, Sendable {
    case failed
    case stopped
}

struct HarnessActivityDiff: Codable, Equatable, Sendable {
    let path: String
    let oldText: String?
    let newText: String?
    let unified: String?
    var edits: [Edit]? = nil

    struct Edit: Codable, Equatable, Sendable {
        let oldText: String?
        let newText: String?
    }

    init(
        path: String,
        oldText: String? = nil,
        newText: String? = nil,
        unified: String? = nil,
        edits: [Edit]? = nil
    ) {
        self.path = path
        self.oldText = oldText
        self.newText = newText
        self.unified = unified
        self.edits = edits
    }

    var replacements: [Edit] {
        edits ?? [Edit(oldText: oldText, newText: newText)]
    }
}

struct HarnessActivity: Codable, Equatable, Sendable {
    let id: String
    let kind: String
    let title: String
    let detail: String?
    var outcome: HarnessActivityOutcome? = nil
    var input: String? = nil
    var output: String? = nil
    var diff: HarnessActivityDiff? = nil
    var additionalDiffs: [HarnessActivityDiff]? = nil
    var isBackground: Bool? = nil
    var subtask: HarnessSubtaskReference? = nil
    var answeredQuestions: HarnessAnsweredQuestions? = nil
    var images: [TranscriptImageAttachment]? = nil

    init(
        id: String,
        kind: String,
        title: String,
        detail: String? = nil,
        outcome: HarnessActivityOutcome? = nil,
        input: String? = nil,
        output: String? = nil,
        diff: HarnessActivityDiff? = nil,
        additionalDiffs: [HarnessActivityDiff]? = nil,
        isBackground: Bool? = nil,
        subtask: HarnessSubtaskReference? = nil,
        answeredQuestions: HarnessAnsweredQuestions? = nil,
        images: [TranscriptImageAttachment]? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.outcome = outcome
        self.input = input
        self.output = output
        self.diff = diff
        self.additionalDiffs = additionalDiffs
        self.isBackground = isBackground
        self.subtask = subtask
        self.answeredQuestions = answeredQuestions
        self.images = images
    }

    var diffs: [HarnessActivityDiff] {
        (diff.map { [$0] } ?? []) + (additionalDiffs ?? [])
    }

    var hasSeparatedContent: Bool {
        input != nil || output != nil || diff != nil
    }
}

enum HarnessEventPayload: Codable, Equatable, Sendable {
    case sessionStarted(HarnessSessionHandle)
    case assistantDelta(String)
    case assistantMessageCompleted(String)
    case reasoningDelta(String)
    case reasoningCompleted(String)
    case progressUpdateCompleted(String)
    case activityStarted(HarnessActivity)
    case activityUpdated(HarnessActivity)
    case activityCompleted(HarnessActivity)
    case permissionRequested(PermissionRequest)
    case permissionExpired(String)
    case planUpdated(String)
    case usageUpdated(HarnessProtocolUsage)
    case turnCompleted
    case sessionStatusChanged(SessionStatus)
    case error(message: String, recoverable: Bool, transient: Bool? = nil)
    case providerCapabilitiesChanged
    case rateLimitUpdated(HarnessRateLimit)
    case usageLimitReached(HarnessRateLimit)
    case providerRetrying(HarnessProviderRetry)
    case turnCutOff(TurnCut)
    case turnStopped
    case contextCompaction(HarnessContextCompaction)
    case followUpDelivery(HarnessFollowUpDelivery)
    case providerStartedTurn(messageID: String?)
    case nextMessageSuggestion(String)
}

struct HarnessEventEnvelope: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let localSessionID: UUID
    let timestamp: Date
    let sequence: UInt64
    let payload: HarnessEventPayload
    let rawProviderEvent: Data?

    init(
        id: UUID = UUID(),
        localSessionID: UUID,
        timestamp: Date = Date(),
        sequence: UInt64,
        payload: HarnessEventPayload,
        rawProviderEvent: Data? = nil
    ) {
        self.id = id
        self.localSessionID = localSessionID
        self.timestamp = timestamp
        self.sequence = sequence
        self.payload = payload
        self.rawProviderEvent = rawProviderEvent
    }

    var withoutProviderData: HarnessEventEnvelope {
        HarnessEventEnvelope(id: id, localSessionID: localSessionID, timestamp: timestamp, sequence: sequence, payload: payload)
    }

    var onceTold: HarnessEventEnvelope {
        if case .turnCompleted = payload { return self }
        return rawProviderEvent == nil ? self : withoutProviderData
    }
}
