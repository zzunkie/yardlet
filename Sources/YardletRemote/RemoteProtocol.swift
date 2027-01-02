import Foundation

public enum RemoteProtocol {
    public static let maxClientFrameBytes = 65_536
    public static let maxMessageCharacters = 32_000
    public static let pairingScheme = "yardlet-remote"
    public static let secureVersion = 2
    public static let securePort: UInt16 = 47616
    public static let bonjourType = "_yardlet._tcp"
    public static let maxServerMessageBytes = 8 * 1024 * 1024
    public static let answerOption = "answer"
    public static let approvePlanOption = "approvePlan"
    public static let keepPlanningOption = "keepPlanning"
    public static let answerSecretOption = "answerSecret"
    public static let maxAnswerCharacters = 4_000
    public static let maxSecureClientMessageBytes = 8 * 1024 * 1024
    public static let maxImages = 4
    public static let maxImageBytes = 3 * 1024 * 1024
    public static let maxFiles = 20
    public static let maxFileBytes = 500 * 1024 * 1024
    public static let maxUploadPartBytes = 4 * 1024 * 1024
    public static let maxSchedules = 200
    public static let maxOutputs = 50
    public static let maxReadFileBytes = 100 * 1024 * 1024
    public static let maxReadPartBytes = 4 * 1024 * 1024
    public static let maxWriteFileBytes = maxReadPartBytes
    public static let readFileBudgetBytes = 32 * 1024 * 1024
    public static let readFileBudgetWindow: TimeInterval = 10
    public static let maxUnsentBytes = 32 * 1024 * 1024
    public static let maxOwnIDBytes = 64
    public static let maxProviderIDBytes = 256
    public static let maxHeldItems = 512
    public static let pushProviders: Set<String> = ["fcm", "apns", "apns-sandbox"]
}

public enum RemoteErrorCode: String, Codable, Sendable, CaseIterable {
    case badRequest
    case unknownType
    case unsupportedVersion
    case unauthenticated
    case pairingUnavailable
    case pairingInvalid
    case notFound
    case notSubscribed
    case invalidCursor
    case tooManySubscriptions
    case requestNotFound
    case notAllowed
    case unavailable
    case notRunning
    case emptyMessage
    case tooLarge
    case unsupportedCommand
    case busy
    case rateLimited
    case `internal`
    case unknownDevice
    case linkUnavailable
}

public struct RemoteError: Error, Codable, Equatable, Sendable {
    public var code: RemoteErrorCode
    public var message: String
    public var reason: RemoteRefusal?
    public var setting: String?

    public init(_ code: RemoteErrorCode, _ message: String = "", reason: RemoteRefusal? = nil, setting: String? = nil) {
        self.code = code
        self.message = message.isEmpty ? code.rawValue : message
        self.reason = reason
        self.setting = setting
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try container.decode(RemoteErrorCode.self, forKey: .code)
        message = try container.decode(String.self, forKey: .message)
        reason = (try? container.decodeIfPresent(String.self, forKey: .reason)).flatMap(RemoteRefusal.init(rawValue:))
        setting = try? container.decodeIfPresent(String.self, forKey: .setting)
    }
}

extension RemoteError {
    public static let pageMoved = RemoteError(.notAllowed, "The page moved")
    public static let watchEnded = RemoteError(.notAllowed, "The watch ended")
    public static let notWatched = RemoteError(.notAllowed, "Watch the tab first")

    public var pageWentOn: Bool { [.pageMoved, .watchEnded, .notWatched].contains(self) }
}

public enum RemoteRefusal: String, Codable, Sendable, CaseIterable {
    case harness
    case setting
    case confirmation
    case terminal
    case fileWrites
    case fileChanged
    case account
    case worktree
    case attachments
    case upload
    case signIn
    case folderMissing
    case notConnected
    case otherApp
    case editing
    case changing
    case queue
    case running
    case hostOnly
    case failed
    case form
    case mailCalendar
}

public enum RemoteCloseCode: UInt16, Sendable {
    case normal = 1000
    case protocolError = 1002
    case unsupportedData = 1003
    case messageTooBig = 1009
    case unauthenticated = 4401
    case revoked = 4403
    case idle = 4408
    case macOffline = 4404
    case unsupportedVersion = 4426
    case replaced = 4409
    case rateLimited = 4429
    case unavailable = 4503
}

public struct RemoteProject: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case project
        case folder
        case chats
    }

    public var id: String
    public var name: String
    public var kind: Kind
    public var pinned: Bool?
    public var canCreateTask: Bool?

    public init(id: String, name: String, kind: Kind, canCreateTask: Bool? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.canCreateTask = canCreateTask
    }
}

public struct RemoteNewTask: Codable, Equatable, Sendable {
    public var harness: String
    public var harnessName: String

    public init(harness: String, harnessName: String) {
        self.harness = harness
        self.harnessName = harnessName
    }
}

public enum RemoteAttention: String, Codable, Sendable {
    case waiting
    case unread
    case active
    case idle
}

public enum RemoteIndicator: String, Codable, Sendable {
    case awaitingApproval
    case needsInput
    case failed
    case usageLimit
    case running
    case unread
}

public enum RemotePendingRequest: String, Codable, Sendable {
    case approval
    case input
}

public struct RemoteTask: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var harness: String
    public var harnessName: String
    public var projectId: String?
    public var attention: RemoteAttention
    public var indicator: RemoteIndicator?
    public var pendingRequest: RemotePendingRequest?
    public var unread: Bool
    public var running: Bool
    public var pinned: Bool
    public var lastActivityAt: Int64
    public var parentTaskId: String?
    public var answerLine: String?
    public var latestTurnStartedAt: Int64?
    public var completed: Bool?
    public var pendingSummary: String?
    public var pendingKind: String?
    public var codeField: RemoteHandoffCodeField?
    public var acceptsImages: Bool?
    public var steers: Bool?
    public var pullRequest: RemoteTaskPullRequest?
    public var canOpenOriginalConversation: Bool?
    public var originalConversation: Bool?
    public var canReturnToChats: Bool?
    public var attached: Bool?
    public var hasProviderSession: Bool?
    public var accountName: String?
    public var notices: RemoteTaskNotices?
    public var acceptsFiles: Bool?
    public var previousTitles: [String]?

    public init(
        id: String, title: String, harness: String, harnessName: String, projectId: String?,
        attention: RemoteAttention, indicator: RemoteIndicator? = nil, pendingRequest: RemotePendingRequest? = nil,
        unread: Bool = false, running: Bool = false, pinned: Bool = false, lastActivityAt: Int64,
        parentTaskId: String? = nil
    ) {
        self.id = id
        self.title = title
        self.harness = harness
        self.harnessName = harnessName
        self.projectId = projectId
        self.attention = attention
        self.indicator = indicator
        self.pendingRequest = pendingRequest
        self.unread = unread
        self.running = running
        self.pinned = pinned
        self.lastActivityAt = lastActivityAt
        self.parentTaskId = parentTaskId
    }
}

public struct RemoteSnapshot: Equatable, Sendable {
    public var projects: [RemoteProject]
    public var tasks: [RemoteTask]
    public var newestRequestIDs: [String: String]
    public var requestSummaries: [String: String]
    public var newTask: RemoteNewTask?
    public var followUp: RemoteFollowUpMode?
    public var scheduledTasks: Bool
    public var scheduleEditing: Bool = false
    public var scheduleTimeZone: String?
    public var taskFiles: Bool
    public var reviewReading: Bool = false
    public var reviewWriting: Bool = false
    public var taskControls: Bool
    public var conversationBodies: Bool = false
    public var nextSteps: Bool = false
    public var fullConversation: Bool
    public var browserTabs: Bool
    public var terminals: Bool
    public var terminalReattach: Bool = false
    public var taskRail: Bool = false
    public var bankedResets: Bool = false
    public var taskActions: Bool = false
    public var tabControls: Bool = false
    public var tabPermissions: Bool = false
    public var tabCopy: Bool = false
    public var tabLists: Bool = false
    public var subtasks: Bool = false
    public var taskNotices: Bool = false
    public var fileRewind: Bool = false
    public var workspaceFileWrites: Bool = false
    public var composerExtensions: Bool = false
    public var hostSettings: Bool = false
    public var hostAccounts: Bool = false
    public var hostCalendar: Bool = false
    public var hostMail: Bool = false
    public var mailCalendarV2: Bool = false
    public var suggestionOptions: Bool = false
    public var harnessSwitch: Bool = false

    public init(projects: [RemoteProject] = [], tasks: [RemoteTask] = [], newestRequestIDs: [String: String] = [:],
                requestSummaries: [String: String] = [:], newTask: RemoteNewTask? = nil,
                followUp: RemoteFollowUpMode? = nil, scheduledTasks: Bool = false, taskFiles: Bool = false,
                taskControls: Bool = false, fullConversation: Bool = false,
                browserTabs: Bool = false, terminals: Bool = false) {
        self.projects = projects
        self.tasks = tasks
        self.newestRequestIDs = newestRequestIDs
        self.requestSummaries = requestSummaries
        self.newTask = newTask
        self.followUp = followUp
        self.scheduledTasks = scheduledTasks
        self.taskFiles = taskFiles
        self.taskControls = taskControls
        self.fullConversation = fullConversation
        self.browserTabs = browserTabs
        self.terminals = terminals
    }

    public static let empty = RemoteSnapshot()
}

public struct RemoteQuestionStep: Codable, Equatable, Sendable {
    public struct Option: Codable, Equatable, Sendable {
        public var label: String
        public var description: String?

        public init(label: String, description: String? = nil) {
            self.label = label
            self.description = description
        }
    }

    public var id: String
    public var header: String?
    public var text: String?
    public var options: [Option]
    public var multiple: Bool
    public var custom: Bool
    public var skippable: Bool
    public var secret: Bool?

    public init(id: String, header: String? = nil, text: String? = nil, options: [Option], multiple: Bool = false,
                custom: Bool = false, skippable: Bool = false, secret: Bool? = nil) {
        self.id = id
        self.header = header
        self.text = text
        self.options = options
        self.multiple = multiple
        self.custom = custom
        self.skippable = skippable
        self.secret = secret
    }
}

public struct RemoteQuestionAnswer: Codable, Equatable, Sendable {
    public var questionId: String
    public var options: [String]?
    public var text: String?
    public var skipped: Bool?

    public init(questionId: String, options: [String]? = nil, text: String? = nil, skipped: Bool? = nil) {
        self.questionId = questionId
        self.options = options
        self.text = text
        self.skipped = skipped
    }
}

public enum RemotePlanDecision: String, Codable, Sendable {
    case approve
    case keepPlanning
}

public struct RemotePlanStep: Codable, Equatable, Sendable {
    public var text: String
    public var status: String

    public init(text: String, status: String) {
        self.text = text
        self.status = status
    }
}

public struct RemoteItem: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case turn
        case user
        case assistant
        case activity
        case approval
        case plan
        case error
        case notice
    }

    public var id: String
    public var turnId: String
    public var kind: Kind
    public var inWork: Bool?

    public var status: String?
    public var startedAt: Int64?
    public var completedAt: Int64?
    public var durationMs: Int64?
    public var approximate: Bool?
    public var foldsWork: Bool?
    public var workCount: Int?
    public var progress: String?
    public var progressText: String?

    public var text: String?
    public var truncated: Bool?
    public var imageCount: Int?
    public var scheduled: Bool?
    public var shell: Bool?
    public var diffCommentCount: Int?
    public var queued: Bool?
    public var queueFailed: Bool?
    public var sender: RemoteSender?
    public var role: String?
    public var streaming: Bool?

    public var activity: String?
    public var title: String?
    public var detail: String?
    public var exitCode: Int64?
    public var additions: Int?
    public var deletions: Int?
    public var approved: Bool?
    public var hasDetail: Bool?
    public var words: [RemoteLineWords]?
    public var suggestionId: String?
    public var suggestionState: String?
    public var startedTaskId: String?
    public var suggestionFailure: String?

    public var requestId: String?
    public var requestKind: String?
    public var command: String?
    public var questions: [String]?
    public var questionSteps: [RemoteQuestionStep]?
    public var options: [String]?
    public var moreOnMac: Bool?
    public var optionTitles: [String: String]?
    public var macNote: String?
    public var answeredQuestions: [RemoteNextQuestion]?
    public var sentWhileWorking: Bool?
    public var unmarkedAnswer: Bool?
    public var readByQuestionCard: Bool?
    public var nextQuestions: [RemoteNextQuestion]?
    public var planToImplement: String?
    public var autoContinue: Bool?
    public var choices: [RemoteChoice]?
    public var formFields: [RemoteFormField]?
    public var tabId: String?
    public var codeField: RemoteHandoffCodeField?

    public var explanation: String?
    public var steps: [RemotePlanStep]?

    public var errorKind: String?
    public var message: String?
    public var recoverable: Bool?
    public var resetsAt: Int64?

    public var images: [RemoteImagePreview]?
    public var subagent: RemoteSubagent?
    public var compaction: RemoteCompaction?
    public var providerNotice: RemoteProviderNotice?
    public var schedule: RemoteScheduleCreation?
    public var limit: RemoteLimit?
    public var body: RemoteConversationBody?
    public var switchMark: RemoteHarnessSwitchMark?

    public init(id: String, turnId: String, kind: Kind) {
        self.id = id
        self.turnId = turnId
        self.kind = kind
    }
}

public enum RemoteText {
    public static func capped(_ text: String, _ limit: Int) -> (text: String, truncated: Bool) {
        guard let end = text.index(text.startIndex, offsetBy: max(limit, 0), limitedBy: text.endIndex),
              end != text.endIndex else { return (text, false) }
        return (String(text[..<end]), true)
    }

    public static func short(_ text: String?, _ limit: Int) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return capped(text, limit).text
    }

    public static let userLimit = 16_000
    public static let assistantLimit = 32_000
    public static let titleLimit = 300
    public static let detailLimit = 500
    public static let requestDetailLimit = 1_000
    public static let commandLimit = 2_000
    public static let planTextLimit = 8_000
    public static let questionLimit = 500
    public static let errorLimit = 2_000
    public static let stepLimit = 500
    public static let stepCount = 50
    public static let fullTextLimit = 200_000
    public static let fullSubagentLimit = 64_000
}

public enum RemoteConversationDetail: String, Codable, Sendable {
    case basic
    case full
}

public struct RemoteImagePreview: Codable, Equatable, Sendable {
    public var type: String
    public var data: Data
    public var name: String?

    public init(type: String = "image/jpeg", data: Data, name: String? = nil) {
        self.type = type
        self.data = data
        self.name = name
    }
}

public struct RemoteSender: Codable, Equatable, Sendable {
    public struct Quote: Codable, Equatable, Sendable {
        public var text: String
        public var sentAt: String?

        public init(text: String, sentAt: String? = nil) {
            self.text = text
            self.sentAt = sentAt
        }
    }

    public var kind: String
    public var name: String?
    public var relation: String?
    public var taskId: String?
    public var status: String?
    public var quotes: [Quote]?

    public init(kind: String, name: String? = nil, relation: String? = nil, taskId: String? = nil, status: String? = nil,
                quotes: [Quote]? = nil) {
        self.kind = kind
        self.name = name
        self.relation = relation
        self.taskId = taskId
        self.status = status
        self.quotes = quotes
    }
}

public struct RemoteSubagent: Codable, Equatable, Sendable {
    public var kind: String?
    public var detail: String?
    public var input: String?
    public var output: String?
    public var model: String?
    public var harnessLabel: String?
    public var background: Bool?
    public var canStop: Bool?
    public var activityId: String?
    public var taskIds: [String]?
    public var copyText: String?

    public init(kind: String? = nil, detail: String? = nil, input: String? = nil, output: String? = nil,
                model: String? = nil, harnessLabel: String? = nil, background: Bool? = nil, taskIds: [String]? = nil,
                copyText: String? = nil) {
        self.kind = kind
        self.detail = detail
        self.input = input
        self.output = output
        self.model = model
        self.harnessLabel = harnessLabel
        self.background = background
        self.taskIds = taskIds
        self.copyText = copyText
    }
}

public struct RemoteCompaction: Codable, Equatable, Sendable {
    public var phase: String
    public var tokensBefore: UInt64?
    public var tokensAfter: UInt64?
    public var message: String?
    public var whileIdle: Bool?

    public init(phase: String, tokensBefore: UInt64? = nil, tokensAfter: UInt64? = nil, message: String? = nil,
                whileIdle: Bool? = nil) {
        self.phase = phase
        self.tokensBefore = tokensBefore
        self.tokensAfter = tokensAfter
        self.message = message
        self.whileIdle = whileIdle
    }
}

public struct RemoteProviderNotice: Codable, Equatable, Sendable {
    public var kind: String
    public var message: String
    public var details: String?
    public var fromModel: String?
    public var reason: String?
    public var path: String?

    public init(kind: String, message: String, details: String? = nil, fromModel: String? = nil, reason: String? = nil,
                path: String? = nil) {
        self.kind = kind
        self.message = message
        self.details = details
        self.fromModel = fromModel
        self.reason = reason
        self.path = path
    }
}

public struct RemoteScheduleCreation: Codable, Equatable, Sendable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct RemoteLimit: Codable, Equatable, Sendable {
    public struct Window: Codable, Equatable, Sendable {
        public var window: String
        public var model: String?
        public var usedFraction: Double
        public var resetsAt: Int64?

        public init(window: String, model: String? = nil, usedFraction: Double, resetsAt: Int64? = nil) {
            self.window = window
            self.model = model
            self.usedFraction = usedFraction
            self.resetsAt = resetsAt
        }
    }

    public var status: String
    public var window: String?
    public var model: String?
    public var usedFraction: Double?
    public var overage: Bool?
    public var windows: [Window]?
    public var message: String?

    public init(status: String, window: String? = nil, model: String? = nil, usedFraction: Double? = nil,
                overage: Bool? = nil, windows: [Window]? = nil, message: String? = nil) {
        self.status = status
        self.window = window
        self.model = model
        self.usedFraction = usedFraction
        self.overage = overage
        self.windows = windows
        self.message = message
    }
}

public struct RemoteTurn: Equatable, Sendable {
    public var id: String
    public var items: [RemoteItem]

    public init(id: String, items: [RemoteItem]) {
        self.id = id
        self.items = items
    }
}

public struct RemoteConversation: Equatable, Sendable {
    public var turns: [RemoteTurn]
    public var hasEarlier: Bool
    public var leavesOutOlder: Bool

    public init(turns: [RemoteTurn], hasEarlier: Bool = false, leavesOutOlder: Bool = false) {
        self.turns = turns
        self.hasEarlier = hasEarlier
        self.leavesOutOlder = leavesOutOlder
    }
}

public struct RemoteChange: Codable, Equatable, Sendable {
    public enum Op: String, Codable, Sendable {
        case upsert
        case remove
    }

    public var op: Op
    public var id: String?
    public var after: String?
    public var item: RemoteItem?

    public static func remove(_ id: String) -> RemoteChange { RemoteChange(op: .remove, id: id) }
    public static func upsert(_ item: RemoteItem, after: String?) -> RemoteChange {
        RemoteChange(op: .upsert, after: after, item: item)
    }
}

public enum RemoteApprovalAnswer: String, Codable, Sendable {
    case allowOnce
    case deny
    case allowForSession
}

public enum RemoteFollowUpMode: String, Codable, Sendable {
    case steer
    case queue
}

public enum RemoteQueuedAction: String, Codable, Sendable, CaseIterable {
    case sendNow
    case stopAndSend
    case remove
}

public enum RemoteHandoffAnswer: String, Codable, Sendable {
    case done
    case decline
}

public struct RemoteHandoffCodeField: Codable, Equatable, Sendable {
    public var site: String

    public init(site: String) {
        self.site = site
    }
}

public enum RemoteOneTimeCode {
    public static let lengths = 4...10

    public static func normalized(_ text: String) -> String? {
        guard text.utf8.count <= 64 else { return nil }
        let code = text.filter { $0 != " " && $0 != "-" }
        guard lengths.contains(code.count),
              code.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.alphanumerics.contains($0) }) else { return nil }
        return code
    }
}

public struct RemoteImage: Equatable, Sendable {
    public var type: String
    public var data: Data

    public init(type: String, data: Data) {
        self.type = type
        self.data = data
    }

    public var format: String? {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "png" }
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpeg" }
        return nil
    }
}

public struct RemoteChoice: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var role: String
    public var standing: Bool?
    public var text: RemoteLocalizedText?

    public init(id: String, title: String, role: String, standing: Bool? = nil, text: RemoteLocalizedText? = nil) {
        self.id = id
        self.title = title
        self.role = role
        self.standing = standing
        self.text = text
    }
}

public struct RemoteLocalizedText: Codable, Equatable, Sendable {
    public var key: String?
    public var text: String?
    public var args: [RemoteLocalizedText]?

    public init(key: String? = nil, text: String? = nil, args: [RemoteLocalizedText]? = nil) {
        self.key = key
        self.text = text
        self.args = args
    }
}

public struct RemoteLineWords: Codable, Equatable, Sendable {
    public var leading: String?
    public var verb: String
    public var trailing: String?

    public init(leading: String? = nil, verb: String, trailing: String? = nil) {
        self.leading = leading
        self.verb = verb
        self.trailing = trailing
    }
}

public struct RemoteFormField: Codable, Equatable, Sendable {
    public struct Option: Codable, Equatable, Sendable {
        public var value: String
        public var title: String

        public init(value: String, title: String) {
            self.value = value
            self.title = title
        }
    }

    public var id: String
    public var label: String
    public var description: String?
    public var type: String
    public var required: Bool?
    public var format: String?
    public var minLength: Int?
    public var maxLength: Int?
    public var minimum: Double?
    public var maximum: Double?
    public var minItems: Int?
    public var maxItems: Int?
    public var options: [Option]?
    public var `default`: RemoteFormValue?

    public init(id: String, label: String, type: String) {
        self.id = id
        self.label = label
        self.type = type
    }
}

public enum RemoteFormValue: Codable, Equatable, Sendable {
    case text(String)
    case number(Double)
    case flag(Bool)
    case list([String])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let flag = try? container.decode(Bool.self) {
            self = .flag(flag)
        } else if let number = try? container.decode(Double.self) {
            self = .number(number)
        } else if let text = try? container.decode(String.self) {
            self = .text(text)
        } else {
            self = .list(try container.decode([String].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .text(text): try container.encode(text)
        case let .number(number): try container.encode(number)
        case let .flag(flag): try container.encode(flag)
        case let .list(list): try container.encode(list)
        }
    }
}

public struct RemoteUploadPart: Equatable, Sendable {
    public var uploadID: String
    public var name: String?
    public var mediaType: String?
    public var size: Int?
    public var offset: Int
    public var data: Data

    public init(uploadID: String, name: String? = nil, mediaType: String? = nil, size: Int? = nil, offset: Int, data: Data) {
        self.uploadID = uploadID
        self.name = name
        self.mediaType = mediaType
        self.size = size
        self.offset = offset
        self.data = data
    }
}

public struct RemoteFile: Equatable, Sendable {
    public var url: URL
    public var name: String
    public var mediaType: String?

    public init(url: URL, name: String, mediaType: String? = nil) {
        self.url = url
        self.name = name
        self.mediaType = mediaType
    }
}

public struct RemoteTaskStart: Equatable, Sendable {
    public var projectID: String
    public var text: String
    public var harness: String?
    public var settings: [String: String]
    public var worktree: Bool?
    public var images: [RemoteImage]
    public var files: [String]
    public var attachedFiles: [RemoteFile] = []
    public var accountID: String?
    public var confirmed: Bool
    public var clientMessageID: String?

    public init(projectID: String, text: String, harness: String? = nil, settings: [String: String] = [:],
                worktree: Bool? = nil, images: [RemoteImage] = [], files: [String] = [],
                accountID: String? = nil, confirmed: Bool = false, clientMessageID: String? = nil) {
        self.projectID = projectID
        self.text = text
        self.harness = harness
        self.settings = settings
        self.worktree = worktree
        self.images = images
        self.files = files
        self.accountID = accountID
        self.confirmed = confirmed
        self.clientMessageID = clientMessageID
    }
}

public enum RemoteSuggestionAction: String, Codable, Sendable, CaseIterable {
    case start
    case here
    case dismiss
}

public struct RemoteSuggestionStart: Equatable, Sendable {
    public var harness: String?
    public var settings: [String: String]
    public var projectID: String?
    public var worktree: Bool?
    public var accountID: String?
    public var confirmed: Bool

    public init(harness: String? = nil, settings: [String: String] = [:], projectID: String? = nil, worktree: Bool? = nil,
                accountID: String? = nil, confirmed: Bool = false) {
        self.harness = harness
        self.settings = settings
        self.projectID = projectID
        self.worktree = worktree
        self.accountID = accountID
        self.confirmed = confirmed
    }
}

public struct RemoteNextQuestion: Codable, Equatable, Sendable {
    public var title: String
    public var options: [String]
    public var itemID: String
    public var answerOptions: [String]?
    public var customAnswer: String?
    public init(title: String, options: [String], itemID: String) {
        self.title = title; self.options = options; self.itemID = itemID
    }
}

public enum RemoteNextStep: String, Codable, Sendable { case implementPlan, answer, answerWhileWorking, retry, resumeAfterReset }

public enum RemoteRequest: Equatable, Sendable {
    case snapshot
    case subscribeTask(taskID: String, detail: RemoteConversationDetail = .basic, have: [String: String]? = nil)
    case loadOlder(taskID: String, cursor: String)
    case unsubscribeTask(taskID: String)
    case ping
    case sendMessage(taskID: String, text: String, images: [RemoteImage] = [], followUp: RemoteFollowUpMode? = nil,
                     files: [String] = [], clientMessageID: String? = nil)
    case answerApproval(taskID: String, requestID: String, answer: RemoteApprovalAnswer, note: String? = nil)
    case stopTurn(taskID: String)
    case markRead(taskID: String)
    case answerQuestion(taskID: String, requestID: String, answers: [RemoteQuestionAnswer])
    case reviewPlan(taskID: String, requestID: String, decision: RemotePlanDecision, reason: String?)
    case createTask(RemoteTaskStart)
    case newTaskOptions(projectID: String?, harness: String?, settings: [String: String] = [:], accountID: String? = nil, composer: Bool = false, readCommands: Bool = false)
    case usageReset(taskID: String)
    case useUsageReset(taskID: String, token: String, confirmed: Bool)
    case limitAccounts(taskID: String)
    case continueWithAccount(taskID: String, accountID: String)
    case nextStep(taskID: String, turnID: String, action: RemoteNextStep, text: String? = nil)
    case setAutoContinue(taskID: String, enabled: Bool)
    case actOnQueued(taskID: String, itemID: String, action: RemoteQueuedAction)
    case answerHandoff(taskID: String, requestID: String, answer: RemoteHandoffAnswer)
    case fillCode(taskID: String, requestID: String, tabID: String, code: String)
    case chooseAnswer(taskID: String, requestID: String, choice: String, note: String? = nil,
                      values: [String: RemoteFormValue] = [:])
    case uploadFile(RemoteUploadPart)
    case registerPush(provider: String, token: String)
    case unregisterPush
    case forgetDevice
    case itemDetail(taskID: String, itemID: String)
    case actOnSuggestion(taskID: String, suggestionID: String, action: RemoteSuggestionAction, start: RemoteSuggestionStart? = nil)
    case suggestionOptions(taskID: String, suggestionID: String, harness: String? = nil, settings: [String: String] = [:],
                           projectID: String? = nil, accountID: String? = nil, composer: Bool = false)
    case setPinned(taskID: String, pinned: Bool)
    case projectAction(projectID: String, pinned: Bool?, archive: Bool)
    case openOriginalConversation(taskID: String)
    case taskAccounts(taskID: String, refresh: Bool = false)
    case archivedTasks(cursor: String?)
    case taskAction(taskID: String, action: RemoteTaskAction)
    case archiveTask(taskID: String)
    case answerLink(requestID: String, approve: Bool)
    case revealLink(nonce: Data)
    case scheduledTasks
    case scheduledTaskOptions(projectID: String?, harness: String?, settings: [String: String], scheduleID: String? = nil, accountID: String? = nil)
    case saveScheduledTask(scheduleID: String?, definition: Data, settings: [String: String], confirmed: Bool)
    case deleteScheduledTasks(scheduleIDs: [String], completedOnly: Bool = false, confirmed: Bool)
    case runScheduledTask(scheduleID: String)
    case setScheduledTaskEnabled(scheduleID: String, enabled: Bool)
    case taskOutputs(taskID: String)
    case readReview(taskID: String, query: RemoteReviewQuery)
    case writeReview(taskID: String, change: RemoteReviewChange, confirmed: Bool)
    case readFile(taskID: String, path: String, offset: Int)
    case workspaceFiles(taskID: String)
    case projectWorkspaceFiles(projectID: String)
    case writeFile(taskID: String, path: String, data: Data, sha256: String)
    case presence(active: Bool, state: RemotePresenceState? = nil, idleSeconds: Int? = nil, shownTaskID: String? = nil)
    case taskRail(taskID: String, watching: Bool = true)
    case railAction(taskID: String, action: String, targetID: String? = nil, confirmed: Bool = false)
    case taskSettings(taskID: String, prepare: Bool = false, modelsOnly: Bool = false)
    case setTaskSetting(taskID: String, setting: String, value: String, confirmed: Bool = false)
    case composerState(taskID: String)
    case composerAction(taskID: String, action: String, itemID: String?, value: String?)
    case harnessSwitch(taskID: String, RemoteHarnessSwitchAction)
    case composerCommands(taskID: String)
    case runComposerCommand(taskID: String, command: String, arguments: String? = nil)
    case editMessage(taskID: String, turnID: String, text: String)
    case forkTask(taskID: String, turnID: String?, clientMessageID: String? = nil)
    case watchTab(taskID: String, tabID: String?, maxWidth: Int?, maxHeight: Int?, viewport: RemoteTabViewport? = nil,
                  listOnly: Bool = false, framesInFlight: Int? = nil)
    case unwatchTab(taskID: String)
    case tabFrameAck(taskID: String, tabID: String, frame: Int)
    case tabInput(taskID: String, tabID: String, input: RemoteTabInput)
    case openTerminal(taskID: String, columns: Int = 80, rows: Int = 24, keepRunning: Bool = false,
                      terminalID: String? = nil, resume: Bool = false)
    case terminalInput(taskID: String, terminalID: String, data: Data)
    case terminalResize(taskID: String, terminalID: String, columns: Int, rows: Int)
    case terminalStatus(taskID: String, terminalID: String)
    case closeTerminal(taskID: String, terminalID: String)
    case terminalOutputAck(taskID: String, terminalID: String, sequence: Int)

    case subtask(taskID: String, activityID: String, stop: Bool)
    case cancelAccountMove(taskID: String)
    case fileRewind(taskID: String, action: RemoteFileRewindAction, pointID: String?, receipt: String?, confirmed: Bool)

    case openTab(taskID: String, tabID: String?, address: String)
    case closeTab(taskID: String, tabID: String)
    case answerTabPermission(taskID: String, tabID: String, prompt: Int, answer: RemoteTabPermissionAnswer)
    case takeTabControl(taskID: String, tabID: String)
    case cancelTabPrint(taskID: String, tabID: String)
    case hostSettings(watching: Bool = true)
    case setHostSetting(setting: String, value: String, confirmed: Bool = false)
    case saveHostInstructions(text: String)
    case hostCLIUpdate(action: String, harness: String? = nil)
    case hostAccounts(watching: Bool = true, refreshHarnesses: [String] = [])
    case setHostAccount(harness: String? = nil, accountID: String? = nil, automaticAssignment: Bool? = nil,
                        settingID: String? = nil, enabled: Bool? = nil)
    case setHostHarnessRuntime(harness: String, choiceID: String)
    case setHostConnector(id: String, enabled: Bool)
    case hostConnectorAction(id: String, action: RemoteConnectorAction, confirmed: Bool = false)
    case connectorSetup(RemoteConnectorSetupRequest)
    case mailCalendarState(watching: Bool = true)
    case calendar(action: String, data: Data?)
    case mail(action: String, data: Data?, files: [String] = [])
    case mailCalendarV2State(watching: Bool = true)
    case mailCalendarV2(RemoteMailCalendarV2Request)

    public var type: String {
        switch self {
        case .hostAccounts: "hostAccounts"
        case .setHostAccount: "setHostAccount"
        case .setHostHarnessRuntime: "setHostHarnessRuntime"
        case .setHostConnector: "setHostConnector"
        case .hostConnectorAction: "hostConnectorAction"
        case .connectorSetup: "connectorSetup"
        case .mailCalendarState: "mailCalendarState"
        case .calendar: "calendar"
        case .mail: "mail"
        case .mailCalendarV2State: "mailCalendarV2State"
        case .mailCalendarV2: "mailCalendarV2"
        case .subtask: "subtask"
        case .cancelAccountMove: "cancelAccountMove"
        case .fileRewind: "fileRewind"
        case .snapshot: "snapshot"
        case .subscribeTask: "subscribeTask"
        case .loadOlder: "loadOlder"
        case .unsubscribeTask: "unsubscribeTask"
        case .ping: "ping"
        case .sendMessage: "sendMessage"
        case .answerApproval: "answerApproval"
        case .stopTurn: "stopTurn"
        case .markRead: "markRead"
        case .answerQuestion: "answerQuestion"
        case .reviewPlan: "reviewPlan"
        case .createTask: "createTask"
        case .newTaskOptions: "newTaskOptions"
        case .usageReset: "usageReset"
        case .useUsageReset: "useUsageReset"
        case .limitAccounts: "limitAccounts"
        case .continueWithAccount: "continueWithAccount"
        case .nextStep: "nextStep"
        case .setAutoContinue: "setAutoContinue"
        case .actOnQueued: "actOnQueued"
        case .answerHandoff: "answerHandoff"
        case .fillCode: "fillCode"
        case .chooseAnswer: "chooseAnswer"
        case .uploadFile: "uploadFile"
        case .registerPush: "registerPush"
        case .unregisterPush: "unregisterPush"
        case .forgetDevice: "forgetDevice"
        case .itemDetail: "itemDetail"
        case .actOnSuggestion: "actOnSuggestion"
        case .suggestionOptions: "suggestionOptions"
        case .setPinned: "setPinned"
        case let .projectAction(_, pinned, _): pinned == nil ? "archiveProjectChats" : "setProjectPinned"
        case .openOriginalConversation: "openOriginalConversation"
        case .taskAccounts: "taskAccounts"
        case .archivedTasks: "archivedTasks"
        case let .taskAction(_, action): "taskAction." + action.kind.rawValue
        case .archiveTask: "archiveTask"
        case .answerLink: "answerLink"
        case .revealLink: "revealLink"
        case .scheduledTaskOptions: "scheduledTaskOptions"
        case .saveScheduledTask: "saveScheduledTask"
        case .deleteScheduledTasks: "deleteScheduledTasks"
        case .scheduledTasks: "scheduledTasks"
        case .runScheduledTask: "runScheduledTask"
        case .setScheduledTaskEnabled: "setScheduledTaskEnabled"
        case .taskOutputs: "taskOutputs"
        case .readReview: "readReview"
        case .writeReview: "writeReview"
        case .readFile: "readFile"
        case .workspaceFiles: "workspaceFiles"
        case .projectWorkspaceFiles: "projectWorkspaceFiles"
        case .writeFile: "writeFile"
        case .presence: "presence"
        case .taskRail: "taskRail"
        case .railAction: "railAction"
        case .taskSettings: "taskSettings"
        case .setTaskSetting: "setTaskSetting"
        case .composerState: "composerState"
        case .composerAction: "composerAction"
        case let .harnessSwitch(_, action): action.type
        case .composerCommands: "composerCommands"
        case .runComposerCommand: "runComposerCommand"
        case .editMessage: "editMessage"
        case .forkTask: "forkTask"
        case .watchTab: "watchTab"
        case .unwatchTab: "unwatchTab"
        case .tabFrameAck: "tabFrameAck"
        case .tabInput: "tabInput"
        case .openTerminal: "openTerminal"
        case .terminalInput: "terminalInput"
        case .terminalResize: "terminalResize"
        case .terminalStatus: "terminalStatus"
        case .closeTerminal: "closeTerminal"
        case .terminalOutputAck: "terminalOutputAck"
        case .openTab: "openTab"
        case .closeTab: "closeTab"
        case .answerTabPermission: "answerTabPermission"
        case .takeTabControl: "takeTabControl"
        case .cancelTabPrint: "cancelTabPrint"
        case .hostSettings: "hostSettings"
        case .setHostSetting: "setHostSetting"
        case .saveHostInstructions: "saveHostInstructions"
        case .hostCLIUpdate: "hostCLIUpdate"
        }
    }

    public var requiredPermission: RemoteDevicePermission? {
        switch self {
        case let .answerApproval(_, _, answer, _): answer == .allowForSession ? .terminal : nil
        case .hostAccounts: nil
        case .setHostAccount, .setHostHarnessRuntime, .setHostConnector, .hostConnectorAction, .connectorSetup: .settings
        case .taskRail, .railAction: nil
        case .nextStep: nil
        case .usageReset, .useUsageReset: nil
        case .openOriginalConversation, .taskAccounts, .projectAction, .archivedTasks, .taskAction: nil
        case .scheduledTaskOptions, .saveScheduledTask, .deleteScheduledTasks: nil
        case .readReview, .workspaceFiles, .projectWorkspaceFiles, .composerState, .composerAction, .harnessSwitch: nil
        case let .fileRewind(_, action, _, _, _): action == .restore ? .fileWrites : nil
        case .writeReview: .fileWrites
        case .writeFile: .fileWrites
        case .subtask, .cancelAccountMove: nil
        case .openTerminal, .terminalInput, .terminalResize, .terminalStatus, .terminalOutputAck, .closeTerminal: .terminal
        case .openTab, .closeTab, .answerTabPermission, .takeTabControl, .cancelTabPrint: nil
        case .hostSettings: nil
        case .setHostSetting, .saveHostInstructions, .hostCLIUpdate: .settings
        case .mailCalendarState, .mailCalendarV2State: nil
        case .calendar, .mail, .mailCalendarV2: .mailCalendar
        case .snapshot, .subscribeTask, .loadOlder, .unsubscribeTask, .ping, .sendMessage,
             .stopTurn, .markRead, .answerQuestion, .reviewPlan, .createTask, .newTaskOptions, .limitAccounts,
             .continueWithAccount, .setAutoContinue, .actOnQueued, .answerHandoff, .fillCode, .chooseAnswer, .uploadFile, .registerPush,
             .unregisterPush, .forgetDevice, .itemDetail, .actOnSuggestion, .suggestionOptions, .setPinned, .archiveTask,
             .answerLink, .revealLink, .scheduledTasks, .runScheduledTask, .setScheduledTaskEnabled, .taskOutputs, .readFile, .presence,
             .taskSettings, .setTaskSetting, .composerCommands, .runComposerCommand, .editMessage, .forkTask, .watchTab,
             .unwatchTab, .tabFrameAck, .tabInput: nil
        }
    }

    public var taskID: String? {
        switch self {
        case let .taskRail(id, _), let .railAction(id, _, _, _): id
        case let .nextStep(id, _, _, _): id
        case let .usageReset(id), let .useUsageReset(id, _, _): id
        case let .subtask(id, _, _), let .cancelAccountMove(id), let .fileRewind(id, _, _, _, _): id
        case .projectAction, .archivedTasks: nil
        case let .openOriginalConversation(id), let .taskAccounts(id, _): id
        case let .taskAction(id, _): id
        case .scheduledTaskOptions, .saveScheduledTask, .deleteScheduledTasks: nil
        case let .subscribeTask(id, _, _), let .loadOlder(id, _), let .unsubscribeTask(id), let .sendMessage(id, _, _, _, _, _),
             let .answerApproval(id, _, _, _), let .stopTurn(id), let .markRead(id), let .answerQuestion(id, _, _),
             let .reviewPlan(id, _, _, _), let .itemDetail(id, _), let .actOnSuggestion(id, _, _, _),
             let .suggestionOptions(id, _, _, _, _, _, _), let .setPinned(id, _),
             let .archiveTask(id), let .limitAccounts(id), let .continueWithAccount(id, _), let .setAutoContinue(id, _),
             let .actOnQueued(id, _, _), let .answerHandoff(id, _, _), let .fillCode(id, _, _, _), let .chooseAnswer(id, _, _, _, _),
             let .readReview(id, _), let .writeReview(id, _, _), let .workspaceFiles(id), let .taskOutputs(id), let .readFile(id, _, _),
             let .writeFile(id, _, _, _), let .taskSettings(id, _, _), let .setTaskSetting(id, _, _, _),
             let .composerState(id), let .composerAction(id, _, _, _), let .harnessSwitch(id, _), let .composerCommands(id), let .runComposerCommand(id, _, _), let .editMessage(id, _, _), let .forkTask(id, _, _),
             let .watchTab(id, _, _, _, _, _, _), let .unwatchTab(id),
             let .tabFrameAck(id, _, _), let .tabInput(id, _, _), let .openTab(id, _, _), let .closeTab(id, _),
             let .answerTabPermission(id, _, _, _), let .takeTabControl(id, _), let .cancelTabPrint(id, _), let .openTerminal(id, _, _, _, _, _), let .terminalInput(id, _, _), let .terminalResize(id, _, _, _),
             let .closeTerminal(id, _), let .terminalOutputAck(id, _, _), let .terminalStatus(id, _): id
        case .projectWorkspaceFiles, .snapshot, .ping, .createTask, .newTaskOptions, .registerPush, .unregisterPush, .forgetDevice,
             .answerLink, .uploadFile, .revealLink, .scheduledTasks, .runScheduledTask, .setScheduledTaskEnabled,
             .presence, .hostSettings, .setHostSetting, .saveHostInstructions, .hostCLIUpdate,
             .hostAccounts, .setHostAccount, .setHostHarnessRuntime, .setHostConnector, .hostConnectorAction, .connectorSetup,
             .mailCalendarState, .calendar, .mail, .mailCalendarV2State, .mailCalendarV2: nil
        }
    }

    public var settingID: String? {
        switch self {
        case let .setHostSetting(setting, _, _): setting
        case .saveHostInstructions: "yardlet_instructions"
        case let .hostCLIUpdate(action, harness): harness.map { "\(action):\($0)" } ?? action
        default: nil
        }
    }

    public var auditTarget: String? {
        switch self {
        case let .setHostAccount(harness, accountID, _, settingID, _): settingID ?? accountID ?? harness
        case let .setHostHarnessRuntime(harness, choiceID): "\(harness):\(choiceID)"
        case let .setHostConnector(id, _): id
        case let .hostConnectorAction(id, action, _): "\(action.rawValue):\(id)"
        case let .connectorSetup(setup): setup.operationID
        case let .calendar(action, _), let .mail(action, _, _): action
        case let .mailCalendarV2(v2): v2.action.rawValue
        default: nil
        }
    }

    public var projectID: String? {
        switch self {
        case let .projectAction(id, _, _): id
        case let .createTask(start): start.projectID
        case let .actOnSuggestion(_, _, _, start): start?.projectID
        default: nil
        }
    }

    public var scheduleID: String? {
        switch self {
        case let .scheduledTaskOptions(_, _, _, id, _): id
        case let .saveScheduledTask(id, _, _, _): id
        case let .deleteScheduledTasks(ids, _, _): ids.first
        case let .runScheduledTask(id), let .setScheduledTaskEnabled(id, _): id
        default: nil
        }
    }

    public var isCommand: Bool {
        switch self {
        case .setHostAccount, .setHostHarnessRuntime, .setHostConnector, .hostConnectorAction: true
        case let .connectorSetup(setup): setup.action != .poll
        case let .calendar(action, _): RemoteProtocol.calendarCommands.contains(action)
        case let .mail(action, _, _): RemoteProtocol.mailCommands.contains(action)
        case let .mailCalendarV2(v2): v2.action.isCommand
        case .nextStep: true
        case .useUsageReset: true
        case let .harnessSwitch(_, action): action.isCommand
        case let .subtask(_, _, stop): stop
        case let .fileRewind(_, action, _, _, _): action == .restore
        case .writeReview: true
        case .writeFile: true
        case .cancelAccountMove: true
        case .openOriginalConversation, .projectAction, .taskAction: true
        case .saveScheduledTask, .deleteScheduledTasks: true
        case .setHostSetting, .saveHostInstructions, .hostCLIUpdate: true
        case .sendMessage, .answerApproval, .stopTurn, .answerQuestion, .reviewPlan, .createTask,
             .actOnSuggestion, .setPinned, .archiveTask, .answerLink, .continueWithAccount, .setAutoContinue, .actOnQueued,
             .answerHandoff, .fillCode, .chooseAnswer, .runScheduledTask, .setScheduledTaskEnabled, .setTaskSetting, .runComposerCommand,
             .composerAction, .editMessage, .forkTask, .railAction: true
        default: false
        }
    }

    public var isTerminalTraffic: Bool {
        switch self {
        case .openTerminal, .terminalInput, .terminalResize, .closeTerminal, .terminalOutputAck, .terminalStatus: true
        default: false
        }
    }

    public var isTabTraffic: Bool {
        switch self {
        case .watchTab, .unwatchTab, .tabFrameAck, .tabInput, .openTab, .closeTab, .answerTabPermission, .takeTabControl,
             .cancelTabPrint: true
        default: false
        }
    }
}

public struct RemoteRequestEnvelope: Equatable, Sendable {
    public var id: String
    public var request: RemoteRequest

    public init(id: String, request: RemoteRequest) {
        self.id = id
        self.request = request
    }

    public struct DecodingFailure: Error, Equatable, Sendable {
        public var id: String?
        public var error: RemoteError
    }

    private struct Wire: Codable {
        var id: String?
        var type: String?
        var token: String?
        var taskId: String?
        var cursor: String?
        var text: String?
        var requestId: String?
        var answer: String?
        var answers: [RemoteQuestionAnswer]?
        var decision: String?
        var reason: String?
        var projectId: String?
        var provider: String?
        var pointId: String?
        var receipt: String?
        var itemId: String?
        var suggestionId: String?
        var watching: Bool?
        var targetId: String?
        var action: String?
        var pinned: Bool?
        var approve: Bool?
        var note: String?
        var images: [WireImage]?
        var followUp: String?
        var harness: String?
        var settings: [String: String]?
        var worktree: Bool?
        var accountId: String?
        var composer: Bool?
        var readCommands: Bool?
        var enabled: Bool?
        var active: Bool?
        var state: String?
        var idleSeconds: Int?
        var choice: String?
        var values: [String: RemoteFormValue]?
        var files: [String]?
        var clientMessageId: String?
        var uploadId: String?
        var name: String?
        var mediaType: String?
        var size: Int?
        var offset: Int?
        var data: String?
        var nonce: String?
        var scheduleId: String?
        var taskAction: RemoteTaskAction?
        var scheduleIds: [String]?
        var definition: Data?
        var completedOnly: Bool?
        var reviewQuery: RemoteReviewQuery?
        var reviewChange: RemoteReviewChange?
        var path: String?
        var refresh: Bool?
        var prepare: Bool?
        var modelsOnly: Bool?
        var setting: String?
        var value: String?
        var confirmed: Bool?
        var command: String?
        var arguments: String?
        var turnId: String?
        var detail: String?
        var have: [String: String]?
        var tabId: String?
        var code: String?
        var maxWidth: Int?
        var maxHeight: Int?
        var frame: Int?
        var input: RemoteTabInput?
        var viewport: RemoteTabViewport?
        var listOnly: Bool?
        var framesInFlight: Int?
        var terminalId: String?
        var columns: Int?
        var rows: Int?
        var keepRunning: Bool?
        var resume: Bool?
        var sequence: Int?
        var address: String?
        var prompt: Int?
        var harnesses: [String]?
        var automaticAssignment: Bool?
        var sha256: String?
        var connectorSetup: RemoteConnectorSetupRequest?
        var mailCalendarV2: RemoteMailCalendarV2Request?
        var mode: String?
        var switchId: String?
        var markId: String?
    }

    private struct WireImage: Codable {
        var type: String
        var data: String
    }

    private static func images(_ wire: [WireImage]?) -> [RemoteImage]? {
        var images: [RemoteImage] = []
        for image in wire ?? [] {
            guard let data = Data(base64Encoded: image.data, options: .ignoreUnknownCharacters) else { return nil }
            images.append(RemoteImage(type: image.type, data: data))
        }
        return images
    }

    public static func decode(_ data: Data) -> Result<RemoteRequestEnvelope, DecodingFailure> {
        guard let object = try? JSONSerialization.jsonObject(with: data), object is [String: Any] else {
            return .failure(DecodingFailure(id: nil, error: RemoteError(.badRequest, "Not a JSON object")))
        }
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else {
            let id = (object as? [String: Any])?["id"] as? String
            return .failure(DecodingFailure(id: id, error: RemoteError(.badRequest, "A field has the wrong type")))
        }
        guard let id = wire.id, !id.isEmpty, id.count <= 64 else {
            return .failure(DecodingFailure(id: nil, error: RemoteError(.badRequest, "Missing or invalid id")))
        }
        func fail(_ code: RemoteErrorCode, _ message: String) -> Result<RemoteRequestEnvelope, DecodingFailure> {
            .failure(DecodingFailure(id: id, error: RemoteError(code, message)))
        }
        func required(_ value: String?) -> String? {
            guard let value, !value.isEmpty else { return nil }
            return value
        }
        guard let type = wire.type else { return fail(.badRequest, "Missing type") }
        let identifiers: [(name: String, value: String?, limit: Int)] = [
            ("taskId", wire.taskId, RemoteProtocol.maxOwnIDBytes), ("projectId", wire.projectId, RemoteProtocol.maxOwnIDBytes),
            ("scheduleId", wire.scheduleId, RemoteProtocol.maxOwnIDBytes), ("accountId", wire.accountId, RemoteProtocol.maxOwnIDBytes),
            ("requestId", wire.requestId, RemoteProtocol.maxProviderIDBytes), ("itemId", wire.itemId, RemoteProtocol.maxProviderIDBytes),
            ("suggestionId", wire.suggestionId, RemoteProtocol.maxProviderIDBytes),
            ("choice", wire.choice, RemoteProtocol.maxProviderIDBytes), ("setting", wire.setting, RemoteProtocol.maxProviderIDBytes),
            ("value", wire.value, type == "composerAction" && wire.action == "edit" ? RemoteProtocol.maxMessageCharacters * 4 : RemoteProtocol.maxProviderIDBytes),
            ("command", wire.command, RemoteProtocol.maxProviderIDBytes),
            ("turnId", wire.turnId, RemoteProtocol.maxProviderIDBytes),
            ("tabId", wire.tabId, RemoteProtocol.maxOwnIDBytes), ("terminalId", wire.terminalId, RemoteProtocol.maxOwnIDBytes),
            ("harness", wire.harness, RemoteProtocol.maxOwnIDBytes), ("targetId", wire.targetId, RemoteProtocol.maxProviderIDBytes),
            ("clientMessageId", wire.clientMessageId, RemoteProtocol.maxOwnIDBytes),
            ("switchId", wire.switchId, RemoteProtocol.maxProviderIDBytes), ("markId", wire.markId, RemoteProtocol.maxProviderIDBytes)
        ]
        if let long = identifiers.first(where: { ($0.value?.utf8.count ?? 0) > $0.limit }) {
            return fail(.badRequest, "\(long.name) is too long")
        }
        let request: RemoteRequest
        switch type {
        case "snapshot":
            request = .snapshot
        case "ping":
            request = .ping
        case "subscribeTask", "unsubscribeTask", "stopTurn", "markRead", "loadOlder", "sendMessage", "answerApproval":
            guard let taskID = required(wire.taskId) else { return fail(.badRequest, "Missing taskId") }
            switch type {
            case "subscribeTask":
                request = .subscribeTask(taskID: taskID, detail: wire.detail == "full" ? .full : .basic, have: wire.have)
            case "unsubscribeTask": request = .unsubscribeTask(taskID: taskID)
            case "stopTurn": request = .stopTurn(taskID: taskID)
            case "markRead": request = .markRead(taskID: taskID)
            case "loadOlder":
                guard let cursor = required(wire.cursor) else { return fail(.badRequest, "Missing cursor") }
                request = .loadOlder(taskID: taskID, cursor: cursor)
            case "sendMessage":
                let attached = wire.images?.isEmpty == false || wire.files?.isEmpty == false
                guard let text = wire.text ?? (attached ? "" : nil) else {
                    return fail(.badRequest, "Missing text")
                }
                guard let images = images(wire.images) else { return fail(.badRequest, "An image is not base64") }
                var followUp: RemoteFollowUpMode?
                if let value = wire.followUp {
                    guard let mode = RemoteFollowUpMode(rawValue: value) else {
                        return fail(.badRequest, "followUp must be steer or queue")
                    }
                    followUp = mode
                }
                request = .sendMessage(taskID: taskID, text: text, images: images, followUp: followUp, files: wire.files ?? [],
                                       clientMessageID: required(wire.clientMessageId))
            default:
                guard let requestID = required(wire.requestId) else {
                    return fail(.badRequest, "Missing requestId")
                }
                guard let answer = wire.answer.flatMap(RemoteApprovalAnswer.init(rawValue:)) else {
                    return fail(.badRequest, "answer must be allowOnce, allowForSession or deny")
                }
                let note = wire.note?.trimmingCharacters(in: .whitespacesAndNewlines)
                if note?.isEmpty == false, answer != .deny { return fail(.badRequest, "A note goes with deny only") }
                request = .answerApproval(taskID: taskID, requestID: requestID, answer: answer,
                                          note: note?.isEmpty == false ? note : nil)
            }
        case "answerQuestion", "reviewPlan":
            guard let taskID = required(wire.taskId) else { return fail(.badRequest, "Missing taskId") }
            guard let requestID = required(wire.requestId) else { return fail(.badRequest, "Missing requestId") }
            if type == "answerQuestion" {
                guard let answers = wire.answers else { return fail(.badRequest, "Missing answers") }
                request = .answerQuestion(taskID: taskID, requestID: requestID, answers: answers)
            } else {
                guard let decision = wire.decision.flatMap(RemotePlanDecision.init(rawValue:)) else {
                    return fail(.badRequest, "decision must be approve or keepPlanning")
                }
                request = .reviewPlan(taskID: taskID, requestID: requestID, decision: decision, reason: wire.reason)
            }
        case "createTask":
            guard let projectID = required(wire.projectId) else { return fail(.badRequest, "Missing projectId") }
            guard let text = wire.text else { return fail(.badRequest, "Missing text") }
            guard let images = images(wire.images) else { return fail(.badRequest, "An image is not base64") }
            request = .createTask(RemoteTaskStart(projectID: projectID, text: text, harness: required(wire.harness),
                                                  settings: wire.settings ?? [:], worktree: wire.worktree, images: images,
                                                  files: wire.files ?? [], accountID: wire.accountId, confirmed: wire.confirmed == true,
                                                  clientMessageID: required(wire.clientMessageId)))
        case "newTaskOptions":
            request = .newTaskOptions(projectID: required(wire.projectId), harness: required(wire.harness),
                                      settings: wire.settings ?? [:], accountID: wire.accountId, composer: wire.composer == true, readCommands: wire.readCommands == true)
        case "usageReset":
            guard let taskID = required(wire.taskId) else { return fail(.badRequest, "Missing taskId") }
            request = .usageReset(taskID: taskID)
        case "useUsageReset":
            guard let taskID = required(wire.taskId), let token = required(wire.token) else { return fail(.badRequest, "Missing taskId or token") }
            request = .useUsageReset(taskID: taskID, token: token, confirmed: wire.confirmed == true)
        case "limitAccounts":
            guard let taskID = required(wire.taskId) else { return fail(.badRequest, "Missing taskId") }
            request = .limitAccounts(taskID: taskID)
        case "continueWithAccount":
            guard let taskID = required(wire.taskId), let accountID = required(wire.accountId) else {
                return fail(.badRequest, "Missing taskId or accountId")
            }
            request = .continueWithAccount(taskID: taskID, accountID: accountID)
        case "nextStep":
            guard let taskID = required(wire.taskId), let turnID = required(wire.turnId),
                  let action = wire.action.flatMap(RemoteNextStep.init(rawValue:)) else {
                return fail(.badRequest, "Missing next-step target or action")
            }
            guard (wire.text?.count ?? 0) <= 32_000 else { return fail(.tooLarge, "Answer is too large") }
            request = .nextStep(taskID: taskID, turnID: turnID, action: action, text: wire.text)
        case "setAutoContinue":
            guard let taskID = required(wire.taskId), let enabled = wire.enabled else {
                return fail(.badRequest, "Missing taskId or enabled")
            }
            request = .setAutoContinue(taskID: taskID, enabled: enabled)
        case "actOnQueued":
            guard let taskID = required(wire.taskId), let itemID = required(wire.itemId) else {
                return fail(.badRequest, "Missing taskId or itemId")
            }
            guard let action = wire.action.flatMap(RemoteQueuedAction.init(rawValue:)) else {
                return fail(.badRequest, "action must be sendNow, stopAndSend or remove")
            }
            request = .actOnQueued(taskID: taskID, itemID: itemID, action: action)
        case "answerHandoff":
            guard let taskID = required(wire.taskId), let requestID = required(wire.requestId) else {
                return fail(.badRequest, "Missing taskId or requestId")
            }
            guard let answer = wire.answer.flatMap(RemoteHandoffAnswer.init(rawValue:)) else {
                return fail(.badRequest, "answer must be done or decline")
            }
            request = .answerHandoff(taskID: taskID, requestID: requestID, answer: answer)
        case "fillCode":
            guard let taskID = required(wire.taskId), let requestID = required(wire.requestId),
                  let tabID = required(wire.tabId), let text = wire.code else {
                return fail(.badRequest, "Missing taskId, requestId, tabId or code")
            }
            guard let code = RemoteOneTimeCode.normalized(text) else {
                return fail(.badRequest, "code must be 4 to 10 letters or digits")
            }
            request = .fillCode(taskID: taskID, requestID: requestID, tabID: tabID, code: code)
        case "chooseAnswer":
            guard let taskID = required(wire.taskId), let requestID = required(wire.requestId),
                  let choice = required(wire.choice) else { return fail(.badRequest, "Missing taskId, requestId or choice") }
            let note = wire.note?.trimmingCharacters(in: .whitespacesAndNewlines)
            request = .chooseAnswer(taskID: taskID, requestID: requestID, choice: choice,
                                    note: note?.isEmpty == false ? note : nil, values: wire.values ?? [:])
        case "uploadFile":
            guard let uploadID = required(wire.uploadId), UUID(uuidString: uploadID) != nil else {
                return fail(.badRequest, "uploadId must be a UUID")
            }
            guard let offset = wire.offset, offset >= 0, let encoded = wire.data,
                  let data = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters) else {
                return fail(.badRequest, "Missing offset or base64 data")
            }
            request = .uploadFile(RemoteUploadPart(uploadID: uploadID.uppercased(), name: wire.name, mediaType: wire.mediaType,
                                                   size: wire.size, offset: offset, data: data))
        case "registerPush":
            guard let provider = required(wire.provider), let token = required(wire.token) else {
                return fail(.badRequest, "Missing provider or token")
            }
            guard RemoteProtocol.pushProviders.contains(provider) else { return fail(.badRequest, "Unknown push provider") }
            request = .registerPush(provider: provider, token: token)
        case "unregisterPush":
            request = .unregisterPush
        case "forgetDevice":
            request = .forgetDevice
        case "itemDetail":
            guard let taskID = required(wire.taskId), let itemID = required(wire.itemId) else {
                return fail(.badRequest, "Missing taskId or itemId")
            }
            request = .itemDetail(taskID: taskID, itemID: itemID)
        case "actOnSuggestion":
            guard let taskID = required(wire.taskId), let suggestionID = required(wire.suggestionId) else {
                return fail(.badRequest, "Missing taskId or suggestionId")
            }
            guard let action = wire.action.flatMap(RemoteSuggestionAction.init(rawValue:)) else {
                return fail(.badRequest, "action must be start, here or dismiss")
            }
            let chosen = wire.harness != nil || wire.settings != nil || wire.projectId != nil || wire.worktree != nil
                || wire.accountId != nil
            request = .actOnSuggestion(taskID: taskID, suggestionID: suggestionID, action: action, start: action == .start && chosen
                ? RemoteSuggestionStart(harness: required(wire.harness), settings: wire.settings ?? [:],
                                        projectID: required(wire.projectId), worktree: wire.worktree,
                                        accountID: required(wire.accountId), confirmed: wire.confirmed == true)
                : nil)
        case "suggestionOptions":
            guard let taskID = required(wire.taskId), let suggestionID = required(wire.suggestionId) else {
                return fail(.badRequest, "Missing taskId or suggestionId")
            }
            request = .suggestionOptions(taskID: taskID, suggestionID: suggestionID, harness: required(wire.harness),
                                         settings: wire.settings ?? [:], projectID: required(wire.projectId),
                                         accountID: required(wire.accountId), composer: wire.composer == true)
        case "setPinned":
            guard let taskID = required(wire.taskId), let pinned = wire.pinned else {
                return fail(.badRequest, "Missing taskId or pinned")
            }
            request = .setPinned(taskID: taskID, pinned: pinned)
        case "setProjectPinned", "archiveProjectChats":
            guard let id = required(wire.projectId), (wire.type == "setProjectPinned" && wire.pinned != nil && wire.confirmed != true) || (wire.type == "archiveProjectChats" && wire.pinned == nil && wire.confirmed == true) else {
                return fail(.badRequest, "Choose pin or confirmed archive")
            }
            request = .projectAction(projectID: id, pinned: wire.pinned, archive: wire.confirmed == true)
        case "openOriginalConversation":
            guard let id = required(wire.taskId) else { return fail(.badRequest, "Missing taskId") }
            request = .openOriginalConversation(taskID: id)
        case "taskAccounts":
            guard let id = required(wire.taskId) else { return fail(.badRequest, "Missing taskId") }
            request = .taskAccounts(taskID: id, refresh: wire.refresh == true)
        case "archivedTasks":
            request = .archivedTasks(cursor: wire.cursor)
        case let type where type.hasPrefix("taskAction."):
            guard let taskID = required(wire.taskId), let action = wire.taskAction,
                  type == "taskAction." + action.kind.rawValue,
                  (action.value?.utf8.count ?? 0) <= 4096 else { return fail(.badRequest, "Invalid task action") }
            request = .taskAction(taskID: taskID, action: action)
        case "archiveTask":
            guard let taskID = required(wire.taskId) else { return fail(.badRequest, "Missing taskId") }
            request = .archiveTask(taskID: taskID)
        case "answerLink":
            guard let requestID = required(wire.requestId), let approve = wire.approve else {
                return fail(.badRequest, "Missing requestId or approve")
            }
            request = .answerLink(requestID: requestID, approve: approve)
        case "revealLink":
            guard let nonce = wire.nonce.flatMap(RemoteEncoding.data(base64url:)), nonce.count == RemoteLinkCode.nonceLength else {
                return fail(.badRequest, "Missing or invalid nonce")
            }
            request = .revealLink(nonce: nonce)
        case "scheduledTaskOptions":
            request = .scheduledTaskOptions(projectID: required(wire.projectId), harness: required(wire.harness), settings: wire.settings ?? [:], scheduleID: required(wire.scheduleId), accountID: required(wire.accountId))
        case "saveScheduledTask":
            guard let definition = wire.definition, definition.count <= 256_000 else { return fail(.badRequest, "Missing or oversized definition") }
            request = .saveScheduledTask(scheduleID: required(wire.scheduleId), definition: definition,
                                         settings: wire.settings ?? [:], confirmed: wire.confirmed == true)
        case "deleteScheduledTasks":
            guard let ids = wire.scheduleIds, !ids.isEmpty, ids.count <= RemoteProtocol.maxSchedules,
                  ids.allSatisfy({ !$0.isEmpty && $0.utf8.count <= RemoteProtocol.maxOwnIDBytes }) else {
                return fail(.badRequest, "Missing or oversized scheduleIds")
            }
            request = .deleteScheduledTasks(scheduleIDs: ids, completedOnly: wire.completedOnly == true, confirmed: wire.confirmed == true)
        case "scheduledTasks":
            request = .scheduledTasks
        case "presence":
            guard let active = wire.active else { return fail(.badRequest, "Missing active") }
            request = .presence(active: active, state: wire.state.flatMap(RemotePresenceState.init(rawValue:)),
                                idleSeconds: wire.idleSeconds.map { max(0, $0) }, shownTaskID: wire.taskId)
        case "runScheduledTask":
            guard let scheduleID = required(wire.scheduleId) else { return fail(.badRequest, "Missing scheduleId") }
            request = .runScheduledTask(scheduleID: scheduleID)
        case "setScheduledTaskEnabled":
            guard let scheduleID = required(wire.scheduleId), let enabled = wire.enabled else {
                return fail(.badRequest, "Missing scheduleId or enabled")
            }
            request = .setScheduledTaskEnabled(scheduleID: scheduleID, enabled: enabled)
        case "projectWorkspaceFiles":
            guard let projectID = required(wire.projectId) else { return fail(.badRequest, "Missing projectId") }
            request = .projectWorkspaceFiles(projectID: projectID)
        case "workspaceFiles":
            guard let taskID = required(wire.taskId) else { return fail(.badRequest, "Missing taskId") }
            request = .workspaceFiles(taskID: taskID)
        case "taskOutputs":
            guard let taskID = required(wire.taskId) else { return fail(.badRequest, "Missing taskId") }
            request = .taskOutputs(taskID: taskID)
        case "subtask":
            guard let taskID = required(wire.taskId), let activityID = required(wire.itemId), ["read", "stop"].contains(wire.action) else { return fail(.badRequest, "Missing or invalid subtask") }
            request = .subtask(taskID: taskID, activityID: activityID, stop: wire.action == "stop")
        case "cancelAccountMove":
            guard let taskID = required(wire.taskId) else { return fail(.badRequest, "Missing or invalid task control") }
            request = .cancelAccountMove(taskID: taskID)
        case "fileRewind":
            guard let taskID = required(wire.taskId), let action = wire.action.flatMap(RemoteFileRewindAction.init(rawValue:)) else { return fail(.badRequest, "Missing or invalid task control") }
            request = .fileRewind(taskID: taskID, action: action, pointID: required(wire.pointId), receipt: required(wire.receipt), confirmed: wire.confirmed == true)
        case "readReview":
            guard let taskID = required(wire.taskId), let query = wire.reviewQuery, query.isValid else {
                return fail(.badRequest, "Missing or invalid review query")
            }
            request = .readReview(taskID: taskID, query: query)
        case "writeReview":
            guard let taskID = required(wire.taskId), let change = wire.reviewChange, change.isValid else {
                return fail(.badRequest, "Missing or invalid review change")
            }
            request = .writeReview(taskID: taskID, change: change, confirmed: wire.confirmed == true)
        case "readFile":
            guard let taskID = required(wire.taskId), let path = required(wire.path) else {
                return fail(.badRequest, "Missing taskId or path")
            }
            guard let offset = wire.offset, offset >= 0 else { return fail(.badRequest, "Missing or negative offset") }
            request = .readFile(taskID: taskID, path: path, offset: offset)
        case "writeFile":
            guard let taskID = required(wire.taskId), let path = required(wire.path),
                  path.utf8.count <= RemoteFileReader.maxPathBytes, !path.utf8.contains(0) else {
                return fail(.badRequest, "Missing or invalid taskId or path")
            }
            guard let digest = wire.sha256, digest.utf8.count == 64,
                  digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                return fail(.badRequest, "sha256 must be 64 lowercase hexadecimal digits")
            }
            guard let encoded = wire.data else { return fail(.badRequest, "Missing data") }
            guard encoded.utf8.count <= 4 * ((RemoteProtocol.maxWriteFileBytes + 2) / 3) else {
                return fail(.tooLarge, "A file written is at most 4 MiB")
            }
            guard let data = Data(base64Encoded: encoded) else { return fail(.badRequest, "Invalid base64 data") }
            guard data.count <= RemoteProtocol.maxWriteFileBytes else { return fail(.tooLarge, "A file written is at most 4 MiB") }
            request = .writeFile(taskID: taskID, path: path, data: data, sha256: digest)
        case "taskRail", "railAction":
            guard let taskID = required(wire.taskId) else { return fail(.badRequest, "Missing taskId") }
            if wire.type == "taskRail" { request = .taskRail(taskID: taskID, watching: wire.watching != false) }
            else {
                guard let action = wire.action, action.count <= 64,
                      wire.targetId.map({ $0.utf8.count <= RemoteProtocol.maxProviderIDBytes }) ?? true else {
                    return fail(.badRequest, "Invalid rail action")
                }
                request = .railAction(taskID: taskID, action: action, targetID: wire.targetId, confirmed: wire.confirmed == true)
            }
        case "composerState":
            guard let taskID = required(wire.taskId) else { return fail(.badRequest, "Missing taskId") }
            request = .composerState(taskID: taskID)
        case "composerAction":
            guard let taskID = required(wire.taskId), let action = required(wire.action),
                  ["moveUp", "moveDown", "retry", "edit", "pause", "resume", "connector"].contains(action) else {
                return fail(.badRequest, "Invalid composer action")
            }
            request = .composerAction(taskID: taskID, action: action, itemID: wire.itemId, value: wire.value)
        case let type where RemoteHarnessSwitchAction.types.contains(type):
            guard let taskID = required(wire.taskId) else { return fail(.badRequest, "Missing taskId") }
            switch RemoteHarnessSwitchAction.decode(type: type, harness: wire.harness, mode: wire.mode, switchID: wire.switchId,
                                                    markID: wire.markId, action: wire.action) {
            case let .success(action): request = .harnessSwitch(taskID: taskID, action)
            case let .failure(error): return fail(error.code, error.message)
            }
        case "taskSettings", "composerCommands", "forkTask":
            guard let taskID = required(wire.taskId) else { return fail(.badRequest, "Missing taskId") }
            switch type {
            case "taskSettings": request = .taskSettings(taskID: taskID, prepare: wire.prepare == true, modelsOnly: wire.modelsOnly == true)
            case "composerCommands": request = .composerCommands(taskID: taskID)
            default: request = .forkTask(taskID: taskID, turnID: required(wire.turnId), clientMessageID: required(wire.clientMessageId))
            }
        case "setTaskSetting":
            guard let taskID = required(wire.taskId), let setting = required(wire.setting), let value = wire.value else {
                return fail(.badRequest, "Missing taskId, setting or value")
            }
            request = .setTaskSetting(taskID: taskID, setting: setting, value: value, confirmed: wire.confirmed == true)
        case "runComposerCommand":
            guard let taskID = required(wire.taskId), let command = required(wire.command) else {
                return fail(.badRequest, "Missing taskId or command")
            }
            let arguments = wire.arguments?.trimmingCharacters(in: .whitespacesAndNewlines)
            request = .runComposerCommand(taskID: taskID, command: command, arguments: arguments?.isEmpty == false ? arguments : nil)
        case "editMessage":
            guard let taskID = required(wire.taskId), let turnID = required(wire.turnId), let text = wire.text else {
                return fail(.badRequest, "Missing taskId, turnId or text")
            }
            request = .editMessage(taskID: taskID, turnID: turnID, text: text)
        case "openTerminal", "terminalResize":
            guard let taskID = required(wire.taskId) else { return fail(.badRequest, "Missing taskId") }
            if wire.type == "terminalResize", wire.columns == nil || wire.rows == nil {
                return fail(.badRequest, "Missing columns or rows")
            }
            let columns = wire.columns ?? 80
            let rows = wire.rows ?? 24
            guard RemoteProtocol.terminalColumns.contains(columns), RemoteProtocol.terminalRows.contains(rows) else {
                return fail(.badRequest, "Invalid terminal size")
            }
            if wire.type == "openTerminal" {
                let terminalID = required(wire.terminalId)
                guard wire.terminalId == nil || terminalID != nil, terminalID == nil || wire.resume != true else {
                    return fail(.badRequest, "Invalid terminalId or resume")
                }
                request = .openTerminal(taskID: taskID, columns: columns, rows: rows, keepRunning: wire.keepRunning == true,
                                        terminalID: terminalID, resume: wire.resume == true)
            } else {
                guard let terminalID = required(wire.terminalId) else { return fail(.badRequest, "Missing terminalId") }
                request = .terminalResize(taskID: taskID, terminalID: terminalID, columns: columns, rows: rows)
            }
        case "terminalInput":
            guard let taskID = required(wire.taskId), let terminalID = required(wire.terminalId),
                  let encoded = wire.data, encoded.utf8.count <= 4 * ((RemoteProtocol.maxTerminalChunkBytes + 2) / 3),
                  let data = Data(base64Encoded: encoded), !data.isEmpty, data.count <= RemoteProtocol.maxTerminalChunkBytes else {
                return fail(.badRequest, "Invalid terminal input")
            }
            request = .terminalInput(taskID: taskID, terminalID: terminalID, data: data)
        case "closeTerminal", "terminalStatus":
            guard let taskID = required(wire.taskId), let terminalID = required(wire.terminalId) else {
                return fail(.badRequest, "Missing taskId or terminalId")
            }
            request = wire.type == "terminalStatus" ? .terminalStatus(taskID: taskID, terminalID: terminalID)
                : .closeTerminal(taskID: taskID, terminalID: terminalID)
        case "terminalOutputAck":
            guard let taskID = required(wire.taskId), let terminalID = required(wire.terminalId),
                  let sequence = wire.sequence, sequence > 0 else { return fail(.badRequest, "Invalid terminal acknowledgement") }
            request = .terminalOutputAck(taskID: taskID, terminalID: terminalID, sequence: sequence)
        case "watchTab":
            guard let taskID = required(wire.taskId) else { return fail(.badRequest, "Missing taskId") }
            let sides = [wire.maxWidth, wire.maxHeight].compactMap { $0 }
            guard sides.allSatisfy({ (1...RemoteProtocol.maxTabFrameSide).contains($0) }) else {
                return fail(.badRequest, "maxWidth and maxHeight are 1 to \(RemoteProtocol.maxTabFrameSide)")
            }
            if let viewport = wire.viewport, !viewport.isAllowed {
                return fail(.badRequest, "viewport is \(RemoteProtocol.tabViewportWidths) by \(RemoteProtocol.tabViewportHeights) CSS pixels")
            }
            let listOnly = wire.listOnly == true
            if listOnly, wire.tabId != nil || wire.viewport != nil {
                return fail(.badRequest, "A list-only watch names no tab and asks for no viewport")
            }
            if let frames = wire.framesInFlight, !(1...RemoteProtocol.maxTabFramesInFlight).contains(frames) {
                return fail(.badRequest, "framesInFlight is 1 to \(RemoteProtocol.maxTabFramesInFlight)")
            }
            request = .watchTab(taskID: taskID, tabID: required(wire.tabId), maxWidth: wire.maxWidth, maxHeight: wire.maxHeight,
                                viewport: wire.viewport, listOnly: listOnly, framesInFlight: wire.framesInFlight)
        case "unwatchTab":
            guard let taskID = required(wire.taskId) else { return fail(.badRequest, "Missing taskId") }
            request = .unwatchTab(taskID: taskID)
        case "tabFrameAck":
            guard let taskID = required(wire.taskId), let tabID = required(wire.tabId), let frame = wire.frame else {
                return fail(.badRequest, "Missing taskId, tabId or frame")
            }
            request = .tabFrameAck(taskID: taskID, tabID: tabID, frame: frame)
        case "openTab":
            guard let taskID = required(wire.taskId), let address = required(wire.address),
                  address.utf8.count <= 8192 else { return fail(.badRequest, "Missing or invalid address") }
            request = .openTab(taskID: taskID, tabID: wire.tabId, address: address)
        case "closeTab":
            guard let taskID = required(wire.taskId), let tabID = required(wire.tabId) else {
                return fail(.badRequest, "Missing taskId or tabId")
            }
            request = .closeTab(taskID: taskID, tabID: tabID)
        case "takeTabControl":
            guard let taskID = required(wire.taskId), let tabID = required(wire.tabId) else {
                return fail(.badRequest, "Missing taskId or tabId")
            }
            request = .takeTabControl(taskID: taskID, tabID: tabID)
        case "cancelTabPrint":
            guard let taskID = required(wire.taskId), let tabID = required(wire.tabId) else {
                return fail(.badRequest, "Missing taskId or tabId")
            }
            request = .cancelTabPrint(taskID: taskID, tabID: tabID)
        case "answerTabPermission":
            guard let taskID = required(wire.taskId), let tabID = required(wire.tabId), let prompt = wire.prompt else {
                return fail(.badRequest, "Missing taskId, tabId or prompt")
            }
            guard let answer = wire.answer.flatMap(RemoteTabPermissionAnswer.init(rawValue:)) else {
                return fail(.badRequest, "answer must be allow, block or dismiss")
            }
            request = .answerTabPermission(taskID: taskID, tabID: tabID, prompt: prompt, answer: answer)
        case "tabInput":
            guard let taskID = required(wire.taskId), let tabID = required(wire.tabId), let input = wire.input else {
                return fail(.badRequest, "Missing taskId, tabId or input")
            }
            request = .tabInput(taskID: taskID, tabID: tabID, input: input)
        case "hostSettings":
            request = .hostSettings(watching: wire.watching != false)
        case "setHostSetting":
            guard let setting = required(wire.setting), let value = wire.value else {
                return fail(.badRequest, "Missing setting or value")
            }
            request = .setHostSetting(setting: setting, value: value, confirmed: wire.confirmed == true)
        case "saveHostInstructions":
            guard let text = wire.text else { return fail(.badRequest, "Missing text") }
            guard text.count <= RemoteProtocol.maxMessageCharacters else {
                return fail(.tooLarge, "Instructions are too large")
            }
            request = .saveHostInstructions(text: text)
        case "hostCLIUpdate":
            guard let action = required(wire.action),
                  ["check", "checkAll", "useNewest", "dismissNotice"].contains(action) else {
                return fail(.badRequest, "Invalid CLI update action")
            }
            let harness = required(wire.harness)
            if ["check", "useNewest"].contains(action), harness == nil {
                return fail(.badRequest, "Missing harness")
            }
            request = .hostCLIUpdate(action: action, harness: harness)
        case "hostAccounts":
            let harnesses = (wire.harnesses ?? []).filter { !$0.isEmpty }
            guard harnesses.count <= 16, harnesses.allSatisfy({ $0.utf8.count <= RemoteProtocol.maxOwnIDBytes }) else {
                return fail(.badRequest, "Invalid harnesses")
            }
            request = .hostAccounts(watching: wire.watching != false, refreshHarnesses: harnesses)
        case "setHostAccount":
            let harness = required(wire.harness)
            let accountID = required(wire.accountId)
            let settingID = required(wire.setting)
            guard (settingID != nil && wire.enabled != nil && harness == nil && accountID == nil && wire.automaticAssignment == nil)
                    || (settingID == nil && wire.enabled == nil && harness != nil) else {
                return fail(.badRequest, "Invalid account change")
            }
            request = .setHostAccount(harness: harness, accountID: accountID,
                                      automaticAssignment: wire.automaticAssignment,
                                      settingID: settingID, enabled: wire.enabled)
        case "setHostHarnessRuntime":
            guard let harness = required(wire.harness), let choiceID = required(wire.choice) else {
                return fail(.badRequest, "Missing harness or choice")
            }
            request = .setHostHarnessRuntime(harness: harness, choiceID: choiceID)
        case "setHostConnector":
            guard let connectorID = required(wire.targetId), let enabled = wire.enabled else {
                return fail(.badRequest, "Missing targetId or enabled")
            }
            request = .setHostConnector(id: connectorID, enabled: enabled)
        case "hostConnectorAction":
            guard let connectorID = required(wire.targetId),
                  let action = required(wire.action).flatMap(RemoteConnectorAction.init(rawValue:)) else {
                return fail(.badRequest, "Missing targetId or action")
            }
            request = .hostConnectorAction(id: connectorID, action: action, confirmed: wire.confirmed == true)
        case "connectorSetup":
            guard let setup = wire.connectorSetup else { return fail(.badRequest, "Missing connector setup") }
            if let error = setup.validationError { return fail(error.code, error.message) }
            request = .connectorSetup(setup)
        case "mailCalendarState":
            request = .mailCalendarState(watching: wire.watching != false)
        case "mailCalendarV2State":
            request = .mailCalendarV2State(watching: wire.watching != false)
        case "mailCalendarV2":
            guard let v2 = wire.mailCalendarV2 else { return fail(.badRequest, "Missing mailCalendarV2 payload") }
            if let error = v2.validationError { return fail(error.code, error.message) }
            request = .mailCalendarV2(v2)
        case "calendar", "mail":
            let actions = type == "calendar" ? RemoteProtocol.calendarActions : RemoteProtocol.mailActions
            guard let action = required(wire.action), actions.contains(action) else {
                return fail(.badRequest, "Unknown \(type) action")
            }
            var data: Data?
            if let encoded = wire.data {
                guard encoded.utf8.count <= 4 * ((RemoteProtocol.maxMailCalendarCallBytes + 2) / 3) else {
                    return fail(.tooLarge, "A \(type) call is at most 1 MiB")
                }
                guard let decoded = Data(base64Encoded: encoded) else { return fail(.badRequest, "Invalid base64 data") }
                data = decoded
            }
            let files = wire.files ?? []
            if type == "calendar" || action != "saveDraft" {
                guard files.isEmpty else { return fail(.badRequest, "Only a draft names files") }
            }
            request = type == "calendar" ? .calendar(action: action, data: data) : .mail(action: action, data: data, files: files)
        default:
            return fail(.unknownType, "Unknown type \(type)")
        }
        return .success(RemoteRequestEnvelope(id: id, request: request))
    }

    public func encoded() -> Data {
        var wire = Wire(id: id, type: request.type)
        switch request {
        case let .openTab(taskID, tabID, address):
            wire.taskId = taskID; wire.tabId = tabID; wire.address = address
        case let .closeTab(taskID, tabID), let .takeTabControl(taskID, tabID), let .cancelTabPrint(taskID, tabID):
            wire.taskId = taskID; wire.tabId = tabID
        case let .answerTabPermission(taskID, tabID, prompt, answer):
            wire.taskId = taskID; wire.tabId = tabID; wire.prompt = prompt; wire.answer = answer.rawValue
        case .snapshot, .ping:
            break
        case let .subscribeTask(taskID, detail, have):
            wire.taskId = taskID
            wire.have = have
            wire.detail = detail == .full ? detail.rawValue : nil
        case let .unsubscribeTask(taskID), let .stopTurn(taskID), let .markRead(taskID):
            wire.taskId = taskID
        case let .loadOlder(taskID, cursor):
            wire.taskId = taskID
            wire.cursor = cursor
        case let .sendMessage(taskID, text, images, followUp, files, clientMessageID):
            wire.taskId = taskID
            wire.text = text
            wire.images = Self.wire(images)
            wire.followUp = followUp?.rawValue
            wire.files = files.isEmpty ? nil : files
            wire.clientMessageId = clientMessageID
        case let .answerApproval(taskID, requestID, answer, note):
            wire.taskId = taskID
            wire.requestId = requestID
            wire.answer = answer.rawValue
            wire.note = note
        case let .answerQuestion(taskID, requestID, answers):
            wire.taskId = taskID
            wire.requestId = requestID
            wire.answers = answers
        case let .reviewPlan(taskID, requestID, decision, reason):
            wire.taskId = taskID
            wire.requestId = requestID
            wire.decision = decision.rawValue
            wire.reason = reason
        case let .createTask(start):
            wire.projectId = start.projectID
            wire.text = start.text
            wire.harness = start.harness
            wire.settings = start.settings.isEmpty ? nil : start.settings
            wire.worktree = start.worktree
            wire.images = Self.wire(start.images)
            wire.files = start.files.isEmpty ? nil : start.files
            wire.accountId = start.accountID
            wire.confirmed = start.confirmed ? true : nil
            wire.clientMessageId = start.clientMessageID
        case let .newTaskOptions(projectID, harness, settings, accountID, composer, readCommands):
            wire.projectId = projectID
            wire.harness = harness
            wire.settings = settings.isEmpty ? nil : settings
            wire.accountId = accountID
            wire.composer = composer ? true : nil
            wire.readCommands = readCommands ? true : nil
        case let .usageReset(taskID):
            wire.taskId = taskID
        case let .useUsageReset(taskID, token, confirmed):
            wire.taskId = taskID
            wire.token = token
            wire.confirmed = confirmed
        case let .limitAccounts(taskID):
            wire.taskId = taskID
        case let .continueWithAccount(taskID, accountID):
            wire.taskId = taskID
            wire.accountId = accountID
        case let .nextStep(taskID, turnID, action, text):
            wire.taskId = taskID; wire.turnId = turnID; wire.action = action.rawValue; wire.text = text
        case let .setAutoContinue(taskID, enabled):
            wire.taskId = taskID
            wire.enabled = enabled
        case let .actOnQueued(taskID, itemID, action):
            wire.taskId = taskID
            wire.itemId = itemID
            wire.action = action.rawValue
        case let .answerHandoff(taskID, requestID, answer):
            wire.taskId = taskID
            wire.requestId = requestID
            wire.answer = answer.rawValue
        case let .fillCode(taskID, requestID, tabID, code):
            wire.taskId = taskID
            wire.requestId = requestID
            wire.tabId = tabID
            wire.code = code
        case let .chooseAnswer(taskID, requestID, choice, note, values):
            wire.taskId = taskID
            wire.requestId = requestID
            wire.choice = choice
            wire.note = note
            wire.values = values.isEmpty ? nil : values
        case let .uploadFile(part):
            wire.uploadId = part.uploadID
            wire.name = part.name
            wire.mediaType = part.mediaType
            wire.size = part.size
            wire.offset = part.offset
            wire.data = part.data.base64EncodedString()
        case let .registerPush(provider, token):
            wire.provider = provider
            wire.token = token
        case .unregisterPush, .forgetDevice:
            break
        case let .itemDetail(taskID, itemID):
            wire.taskId = taskID
            wire.itemId = itemID
        case let .actOnSuggestion(taskID, suggestionID, action, start):
            wire.taskId = taskID
            wire.suggestionId = suggestionID
            wire.action = action.rawValue
            if let start {
                wire.harness = start.harness
                wire.settings = start.settings.isEmpty ? nil : start.settings
                wire.projectId = start.projectID
                wire.worktree = start.worktree
                wire.accountId = start.accountID
                wire.confirmed = start.confirmed ? true : nil
            }
        case let .suggestionOptions(taskID, suggestionID, harness, settings, projectID, accountID, composer):
            wire.taskId = taskID
            wire.suggestionId = suggestionID
            wire.harness = harness
            wire.settings = settings.isEmpty ? nil : settings
            wire.projectId = projectID
            wire.accountId = accountID
            wire.composer = composer ? true : nil
        case let .setPinned(taskID, pinned):
            wire.taskId = taskID
            wire.pinned = pinned
        case let .projectAction(id, pinned, archive):
            wire.projectId = id; wire.pinned = pinned; wire.confirmed = archive
        case let .openOriginalConversation(id): wire.taskId = id
        case let .taskAccounts(id, refresh): wire.taskId = id; wire.refresh = refresh ? true : nil
        case let .archivedTasks(cursor):
            wire.cursor = cursor
        case let .taskAction(taskID, action):
            wire.taskId = taskID
            wire.taskAction = action
        case let .archiveTask(taskID):
            wire.taskId = taskID
        case let .answerLink(requestID, approve):
            wire.requestId = requestID
            wire.approve = approve
        case let .revealLink(nonce):
            wire.nonce = RemoteEncoding.base64url(nonce)
        case let .scheduledTaskOptions(projectID, harness, settings, scheduleID, accountID):
            wire.projectId = projectID
            wire.harness = harness
            wire.settings = settings
            wire.scheduleId = scheduleID
            wire.accountId = accountID
        case let .saveScheduledTask(scheduleID, definition, settings, confirmed):
            wire.scheduleId = scheduleID
            wire.definition = definition
            wire.settings = settings
            wire.confirmed = confirmed
        case let .deleteScheduledTasks(ids, completedOnly, confirmed):
            wire.scheduleIds = ids
            wire.completedOnly = completedOnly
            wire.confirmed = confirmed
        case .scheduledTasks:
            break
        case let .presence(active, state, idleSeconds, shownTaskID):
            wire.active = active
            wire.state = state?.rawValue
            wire.idleSeconds = idleSeconds
            wire.taskId = shownTaskID
        case let .runScheduledTask(scheduleID):
            wire.scheduleId = scheduleID
        case let .setScheduledTaskEnabled(scheduleID, enabled):
            wire.scheduleId = scheduleID
            wire.enabled = enabled
        case let .projectWorkspaceFiles(projectID):
            wire.projectId = projectID
        case let .workspaceFiles(taskID):
            wire.taskId = taskID
        case let .taskOutputs(taskID):
            wire.taskId = taskID
        case let .subtask(taskID, activityID, stop):
            wire.taskId = taskID; wire.itemId = activityID; wire.action = stop ? "stop" : "read"
        case let .cancelAccountMove(taskID): wire.taskId = taskID
        case let .fileRewind(taskID, action, pointID, receipt, confirmed):
            wire.taskId = taskID; wire.action = action.rawValue; wire.pointId = pointID; wire.receipt = receipt; wire.confirmed = confirmed ? true : nil
        case let .readReview(taskID, query):
            wire.taskId = taskID
            wire.reviewQuery = query
        case let .writeReview(taskID, change, confirmed):
            wire.taskId = taskID; wire.reviewChange = change; wire.confirmed = confirmed ? true : nil
        case let .readFile(taskID, path, offset):
            wire.taskId = taskID
            wire.path = path
            wire.offset = offset
        case let .writeFile(taskID, path, data, sha256):
            wire.taskId = taskID
            wire.path = path
            wire.data = data.base64EncodedString()
            wire.sha256 = sha256
        case let .taskRail(taskID, watching):
            wire.taskId = taskID; wire.watching = watching ? nil : false
        case let .railAction(taskID, action, targetID, confirmed):
            wire.taskId = taskID; wire.action = action; wire.targetId = targetID; wire.confirmed = confirmed
        case let .taskSettings(taskID, prepare, modelsOnly):
            wire.taskId = taskID
            wire.prepare = prepare ? true : nil
            wire.modelsOnly = modelsOnly ? true : nil
        case let .setTaskSetting(taskID, setting, value, confirmed):
            wire.taskId = taskID
            wire.setting = setting
            wire.value = value
            wire.confirmed = confirmed ? true : nil
        case let .composerState(taskID):
            wire.taskId = taskID
        case let .composerAction(taskID, action, itemID, value):
            wire.taskId = taskID
            wire.action = action
            wire.itemId = itemID
            wire.value = value
        case let .harnessSwitch(taskID, action):
            wire.taskId = taskID
            (wire.harness, wire.mode, wire.switchId, wire.markId, wire.action) = action.fields
        case let .composerCommands(taskID):
            wire.taskId = taskID
        case let .runComposerCommand(taskID, command, arguments):
            wire.taskId = taskID
            wire.command = command
            wire.arguments = arguments
        case let .editMessage(taskID, turnID, text):
            wire.taskId = taskID
            wire.turnId = turnID
            wire.text = text
        case let .forkTask(taskID, turnID, clientMessageID):
            wire.taskId = taskID
            wire.turnId = turnID
            wire.clientMessageId = clientMessageID
        case let .openTerminal(taskID, columns, rows, keepRunning, terminalID, resume):
            wire.taskId = taskID; wire.columns = columns; wire.rows = rows; wire.terminalId = terminalID
            wire.keepRunning = keepRunning ? true : nil; wire.resume = resume ? true : nil
        case let .terminalInput(taskID, terminalID, data):
            wire.taskId = taskID; wire.terminalId = terminalID; wire.data = data.base64EncodedString()
        case let .terminalResize(taskID, terminalID, columns, rows):
            wire.taskId = taskID; wire.terminalId = terminalID; wire.columns = columns; wire.rows = rows
        case let .closeTerminal(taskID, terminalID), let .terminalStatus(taskID, terminalID):
            wire.taskId = taskID; wire.terminalId = terminalID
        case let .terminalOutputAck(taskID, terminalID, sequence):
            wire.taskId = taskID; wire.terminalId = terminalID; wire.sequence = sequence
        case let .watchTab(taskID, tabID, maxWidth, maxHeight, viewport, listOnly, framesInFlight):
            wire.taskId = taskID
            wire.tabId = tabID
            wire.maxWidth = maxWidth
            wire.maxHeight = maxHeight
            wire.viewport = viewport
            wire.listOnly = listOnly ? true : nil
            wire.framesInFlight = framesInFlight
        case let .unwatchTab(taskID):
            wire.taskId = taskID
        case let .tabFrameAck(taskID, tabID, frame):
            wire.taskId = taskID
            wire.tabId = tabID
            wire.frame = frame
        case let .tabInput(taskID, tabID, input):
            wire.taskId = taskID
            wire.tabId = tabID
            wire.input = input
        case let .hostSettings(watching):
            wire.watching = watching ? nil : false
        case let .setHostSetting(setting, value, confirmed):
            wire.setting = setting
            wire.value = value
            wire.confirmed = confirmed ? true : nil
        case let .saveHostInstructions(text):
            wire.text = text
        case let .hostCLIUpdate(action, harness):
            wire.action = action
            wire.harness = harness
        case let .hostAccounts(watching, refreshHarnesses):
            wire.watching = watching ? nil : false
            wire.harnesses = refreshHarnesses.isEmpty ? nil : refreshHarnesses
        case let .setHostAccount(harness, accountID, automaticAssignment, settingID, enabled):
            wire.harness = harness
            wire.accountId = accountID
            wire.automaticAssignment = automaticAssignment
            wire.setting = settingID
            wire.enabled = enabled
        case let .setHostHarnessRuntime(harness, choiceID):
            wire.harness = harness
            wire.choice = choiceID
        case let .setHostConnector(connectorID, enabled):
            wire.targetId = connectorID
            wire.enabled = enabled
        case let .hostConnectorAction(connectorID, action, confirmed):
            wire.targetId = connectorID
            wire.action = action.rawValue
            wire.confirmed = confirmed ? true : nil
        case let .connectorSetup(setup):
            wire.connectorSetup = setup
        case let .mailCalendarState(watching):
            wire.watching = watching ? nil : false
        case let .mailCalendarV2State(watching):
            wire.watching = watching ? nil : false
        case let .mailCalendarV2(v2):
            wire.mailCalendarV2 = v2
        case let .calendar(action, data):
            wire.action = action
            wire.data = data?.base64EncodedString()
        case let .mail(action, data, files):
            wire.action = action
            wire.data = data?.base64EncodedString()
            wire.files = files.isEmpty ? nil : files
        }
        return (try? RemoteJSON.encoder.encode(wire)) ?? Data()
    }

    private static func wire(_ images: [RemoteImage]) -> [WireImage]? {
        images.isEmpty ? nil : images.map { WireImage(type: $0.type, data: $0.data.base64EncodedString()) }
    }
}

public struct RemoteServerInfo: Codable, Equatable, Sendable {
    public var name: String
    public var app: String
    public var appVersion: String
    public var protocolVersion: Int

    public init(name: String, app: String = "Yardlet", appVersion: String, protocolVersion: Int = RemoteProtocol.secureVersion) {
        self.name = name
        self.app = app
        self.appVersion = appVersion
        self.protocolVersion = protocolVersion
    }
}

public struct RemoteResponse: Codable, Equatable, Sendable {
    public var taskRail: Bool?
    public var rail: RemoteRailFacts?
    public var taskAccounts: [RemoteAccount]?
    public var archivedTasks: [RemoteArchivedTask]?
    public var re: String
    public var ok: Bool
    public var error: RemoteError?

    public var deviceId: String?
    public var server: RemoteServerInfo?
    public var projects: [RemoteProject]?
    public var tasks: [RemoteTask]?
    public var taskId: String?
    public var items: [RemoteItem]?
    public var order: [String]?
    public var cursor: String?
    public var hasOlder: Bool?
    public var pong: Bool?
    public var serverTime: Int64?
    public var newTask: RemoteNewTask?
    public var pushKey: String?
    public var pushKeyId: String?
    public var itemId: String?
    public var output: String?
    public var outputTruncated: Bool?
    public var diffs: [RemoteDiff]?
    public var followUp: RemoteFollowUpMode?
    public var harness: String?
    public var harnessName: String?
    public var harnesses: [RemoteHarnessOption]?
    public var accountLine: String?
    public var settings: [RemoteSetting]?
    public var worktree: Bool?
    public var projectId: String?
    public var placeName: String?
    public var suggestionOptions: Bool?
    public var accounts: [RemoteAccount]?
    public var uploadId: String?
    public var received: Int?
    public var scheduleTimeZone: String?
    public var accountId: String?
    public var scheduleAccountName: String?
    public var scheduleEditing: Bool?
    public var scheduleId: String?
    public var sessionSchedules: [RemoteSessionSchedule]?
    public var scheduledTasks: Bool?
    public var presence: Bool?
    public var presenceStates: Bool?
    public var clientMessageIds: Bool?
    public var clientTaskIds: Bool?
    public var quickReadMarks: Bool?
    public var schedules: [RemoteSchedule]?
    public var reviewReading: Bool?
    public var reviewWriting: Bool?
    public var review: RemoteReviewResult?
    public var taskFiles: Bool?
    public var workspaceFiles: Bool?
    public var workspaceFileWrites: Bool?
    public var workspaceRoot: String?
    public var filePaths: [String]?
    public var filesLimited: Bool?
    public var conversationBodies: Bool?
    public var nextSteps: Bool?
    public var bankedResets: Bool?
    public var usageReset: RemoteUsageReset?
    public var fullConversation: Bool?
    public var outputs: [RemoteOutput]?
    public var path: String?
    public var name: String?
    public var mediaType: String?
    public var size: Int?
    public var offset: Int?
    public var data: Data?
    public var modifiedAt: Int64?
    public var taskControls: Bool?
    public var commands: [RemoteComposerCommand]?
    public var composerExtensions: Bool?
    public var composerState: RemoteComposerState?
    public var harnessSwitch: Bool?
    public var switchPreview: RemoteHarnessSwitchPreview?
    public var returnedMessage: String?
    public var subtasks: Bool?
    public var subtask: RemoteSubtaskTranscript?
    public var taskNotices: Bool?
    public var fileRewind: Bool?
    public var rewind: RemoteFileRewind?
    public var taskActions: Bool?
    public var tabControls: Bool?
    public var tabPermissions: Bool?
    public var tabCopy: Bool?
    public var tabLists: Bool?
    public var tabFramesInFlight: Bool?
    public var browserTabs: Bool?
    public var tabs: [RemoteBrowserTab]?
    public var tabId: String?
    public var terminalId: String?
    public var terminals: Bool?
    public var terminalReattach: Bool?
    public var resumed: Bool?
    public var detachedTerminals: Int?
    public var isAtPrompt: Bool?
    public var isRunningProgram: Bool?
    public var hostSettings: Bool?
    public var settingsPage: RemoteHostSettings?
    public var hostAccounts: Bool?
    public var hostAccountsState: RemoteAccountsState?
    public var connectorSetup: RemoteConnectorSetupState?
    public var hostCalendar: Bool?
    public var hostMail: Bool?
    public var mailCalendarState: RemoteMailCalendarState?
    public var mailCalendarV2: Bool?
    public var mailCalendarV2State: RemoteMailCalendarV2State?
    public var mailCalendarV2Result: RemoteMailCalendarV2Response?

    public init(re: String, ok: Bool = true, error: RemoteError? = nil) {
        self.re = re
        self.ok = ok
        self.error = error
    }

    public static func failure(_ id: String, _ error: RemoteError) -> RemoteResponse {
        RemoteResponse(re: id, ok: false, error: error)
    }
}

public struct RemoteDiff: Codable, Equatable, Sendable {
    public var path: String
    public var patch: String
    public var additions: Int?
    public var deletions: Int?
    public var truncated: Bool?

    public init(path: String, patch: String, additions: Int? = nil, deletions: Int? = nil, truncated: Bool? = nil) {
        self.path = path
        self.patch = patch
        self.additions = additions
        self.deletions = deletions
        self.truncated = truncated
    }
}

public struct RemoteHarnessOption: Codable, Equatable, Sendable {
    public var harness: String
    public var harnessName: String
    public var acceptsImages: Bool?
    public var acceptsFiles: Bool?

    public init(harness: String, harnessName: String, acceptsImages: Bool? = nil, acceptsFiles: Bool? = nil) {
        self.harness = harness
        self.harnessName = harnessName
        self.acceptsImages = acceptsImages
        self.acceptsFiles = acceptsFiles
    }
}

public struct RemoteSetting: Codable, Equatable, Sendable {
    public struct Choice: Codable, Equatable, Sendable {
        public var value: String
        public var name: String
        public var description: String?
        public var confirm: Confirmation?

        public init(value: String, name: String, description: String? = nil, confirm: Confirmation? = nil) {
            self.value = value
            self.name = name
            self.description = description
            self.confirm = confirm
        }
    }

    public struct Confirmation: Codable, Equatable, Sendable {
        public var title: String
        public var message: String
        public var button: String

        public init(title: String, message: String, button: String) {
            self.title = title
            self.message = message
            self.button = button
        }
    }

    public var id: String
    public var name: String
    public var value: String
    public var choices: [Choice]
    public var role: String?
    public var prepare: Bool?
    public var elevated: Bool?
    public var title: String?
    public var note: String?

    public init(id: String, name: String, value: String, choices: [Choice], role: String? = nil) {
        self.id = id
        self.name = name
        self.value = value
        self.choices = choices
        self.role = role
    }
}

public struct RemoteComposerCommand: Codable, Equatable, Sendable {
    public var name: String
    public var title: String?
    public var description: String?
    public var argumentHint: String?
    public var group: String?
    public var runs: Bool?

    public init(name: String, title: String? = nil, description: String? = nil, argumentHint: String? = nil,
                group: String? = nil, runs: Bool? = nil) {
        self.name = name
        self.title = title
        self.description = description
        self.argumentHint = argumentHint
        self.group = group
        self.runs = runs
    }
}

public struct RemoteNewTaskOptions: Equatable, Sendable {
    public var scheduleAccounts: [RemoteAccount]?
    public var scheduleAccountID: String?
    public var scheduleAccountName: String?
    public var harness: RemoteHarnessOption
    public var harnesses: [RemoteHarnessOption]
    public var settings: [RemoteSetting]
    public var worktree: Bool?
    public var accounts: [RemoteAccount]?
    public var accountLine: String?
    public var commands: [RemoteComposerCommand]?
    public var projectID: String?
    public var placeName: String?

    public init(harness: RemoteHarnessOption, harnesses: [RemoteHarnessOption], settings: [RemoteSetting] = [],
                worktree: Bool? = nil) {
        self.harness = harness
        self.harnesses = harnesses
        self.settings = settings
        self.worktree = worktree
    }
}

public struct RemoteAccount: Codable, Equatable, Sendable {
    public struct Usage: Codable, Equatable, Sendable {
        public var label: String
        public var usedPercent: Int?
        public var resetsAt: Int64?
        public var detail: String?
        public var evidence: String?

        public init(label: String, usedPercent: Int? = nil, resetsAt: Int64? = nil, detail: String? = nil,
                    evidence: String? = nil) {
            self.label = label
            self.usedPercent = usedPercent
            self.resetsAt = resetsAt
            self.detail = detail
            self.evidence = evidence
        }
    }

    public var state: State?
    public var checkedAt: Int64?
    public var harness: String?
    public var connectionName: String?
    public var providerId: String?
    public var organization: String?
    public var lastAccount: String?
    public var lastAccountOrganization: String?
    public var plan: String?
    public var credentialOwner: String?
    public var readingStatus: String?
    public var checking: Bool?
    public var automaticAssignment: Bool?
    public var defaultSelected: Bool?
    public var duplicateOf: String?
    public var id: String
    public var name: String
    public var detail: String?
    public var usage: [Usage]
    public var current: Bool?
    public var available: Bool?

    public init(id: String, name: String, detail: String? = nil, usage: [Usage] = [], current: Bool? = nil,
                available: Bool? = nil) {
        self.id = id
        self.name = name
        self.detail = detail
        self.usage = usage
        self.current = current
        self.available = available
    }
}

public struct RemoteSessionSchedule: Codable, Equatable, Sendable {
    public var taskId: String
    public var job: Data
    public init(taskId: String, job: Data) { self.taskId = taskId; self.job = job }
}

public struct RemoteSchedule: Codable, Equatable, Sendable {
    public var definition: Data?
    public var accountName: String?
    public struct Run: Codable, Equatable, Sendable {
        public enum Outcome: String, Codable, Sendable {
            case deferred, expired
            case started
            case skipped
            case failed

            public init(from decoder: any Decoder) throws {
                self = Outcome(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .failed
            }
        }

        public var at: Int64
        public var outcome: Outcome
        public var taskId: String?
        public var line: String

        public init(at: Int64, outcome: Outcome, taskId: String? = nil, line: String) {
            self.at = at
            self.outcome = outcome
            self.taskId = taskId
            self.line = line
        }
    }

    public var id: String
    public var name: String
    public var when: String
    public var enabled: Bool
    public var running: Bool
    public var nextRunAt: Int64?
    public var status: String?
    public var projectName: String?
    public var harnessName: String
    public var lastRun: Run?
    public var canResume: Bool?

    public init(id: String, name: String, when: String, enabled: Bool, running: Bool = false, nextRunAt: Int64? = nil,
                status: String? = nil, projectName: String? = nil, harnessName: String, lastRun: Run? = nil,
                canResume: Bool? = nil) {
        self.id = id
        self.name = name
        self.when = when
        self.enabled = enabled
        self.running = running
        self.nextRunAt = nextRunAt
        self.status = status
        self.projectName = projectName
        self.harnessName = harnessName
        self.lastRun = lastRun
        self.canResume = canResume
    }
}

public struct RemoteOutput: Codable, Equatable, Sendable {
    public var path: String
    public var name: String
    public var size: Int?
    public var writtenAt: Int64?

    public init(path: String, name: String, size: Int? = nil, writtenAt: Int64? = nil) {
        self.path = path
        self.name = name
        self.size = size
        self.writtenAt = writtenAt
    }
}

public struct RemoteItemDetail: Equatable, Sendable {
    public var output: String?
    public var outputTruncated = false
    public var diffs: [RemoteDiff] = []

    public init(output: String? = nil, outputTruncated: Bool = false, diffs: [RemoteDiff] = []) {
        self.output = output
        self.outputTruncated = outputTruncated
        self.diffs = diffs
    }

    public static let outputLimit = 64_000
    public static let diffLimit = 100_000
    public static let diffCount = 50
}

public struct RemoteEvent: Codable, Equatable, Sendable {
    public enum Name: String, Codable, Sendable {
        case tasksChanged
        case attention
        case conversation
        case conversationReset
        case conversationEnded
        case revoked
        case closing
        case linked
        case linkRefused
        case linkRequest
        case linkResolved
        case schedulesChanged
        case taskRailChanged
        case taskSettingsChanged
        case tabFrame
        case browserTabsChanged
        case tabCopied
        case terminalOutput
        case terminalClosed
        case hostSettingsChanged
        case hostAccountsChanged
        case mailCalendarChanged
    }

    public var event: Name
    public var seq: Int?
    public var composerChanged: Bool?

    public var tasks: [RemoteTask]?
    public var removedTaskIds: [String]?
    public var projects: [RemoteProject]?
    public var newTask: RemoteNewTask?
    public var followUp: RemoteFollowUpMode?

    public var taskId: String?
    public var title: String?
    public var projectName: String?
    public var harnessName: String?
    public var state: RemoteAttention?
    public var previousState: RemoteAttention?
    public var indicator: RemoteIndicator?
    public var pendingRequest: RemotePendingRequest?
    public var requestId: String?
    public var summary: String?
    public var pendingKind: String?
    public var codeField: RemoteHandoffCodeField?
    public var announces: Bool?
    public var alert: Bool?

    public var changes: [RemoteChange]?
    public var items: [RemoteItem]?
    public var cursor: String?
    public var hasOlder: Bool?
    public var reason: String?

    public var deviceId: String?
    public var name: String?
    public var platform: String?
    public var code: String?
    public var expiresAt: Int64?
    public var approved: Bool?
    public var macName: String?
    public var sentAt: Int64?

    public var terminalId: String?
    public var data: Data?
    public var sequence: Int?
    public var exitCode: Int32?
    public var columns: Int?
    public var rows: Int?

    public var tabId: String?
    public var tabs: [RemoteBrowserTab]?
    public var frame: Int?
    public var image: Data?
    public var mediaType: String?
    public var width: Int?
    public var height: Int?
    public var viewportWidth: Double?
    public var viewportHeight: Double?
    public var text: String?

    public init(_ event: Name) {
        self.event = event
    }
}

public enum RemoteJSON {
    public static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    public static func string<Value: Encodable>(_ value: Value) -> String {
        guard let data = try? encoder.encode(value) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    public static func milliseconds(_ date: Date) -> Int64 {
        let value = (date.timeIntervalSince1970 * 1000).rounded()
        return Int64(exactly: value) ?? (value > 0 ? .max : .min)
    }
}

public struct RemoteHandshakeHello: Codable, Equatable, Sendable {
    public var v: Int
    public var name: String?
    public var platform: String?
    public var appVersion: String?
    public var pair: String?
    public var link: Bool?
    public var linkCommit: String?
    public var accountGrant: String?

    public init(v: Int = RemoteProtocol.secureVersion, name: String? = nil, platform: String? = nil,
                appVersion: String? = nil, pair: String? = nil, link: Bool? = nil, linkCommit: String? = nil) {
        self.v = v
        self.name = name
        self.platform = platform
        self.appVersion = appVersion
        self.pair = pair
        self.link = link
        self.linkCommit = linkCommit
    }
}

public struct RemoteHandshakeReply: Codable, Equatable, Sendable {
    public struct Relay: Codable, Equatable, Sendable {
        public var url: String
        public var room: String
        public var alternate: String?

        public init(url: String, room: String, alternate: String? = nil) {
            self.url = url
            self.room = room
            self.alternate = alternate
        }
    }

    public var ok: Bool
    public var error: RemoteError?
    public var deviceId: String?
    public var serverTime: Int64?
    public var paired: Bool?
    public var pending: Bool?
    public var linkNonce: String?
    public var server: RemoteServerInfo?
    public var direct: [String]?
    public var relay: Relay?

    public init(ok: Bool, error: RemoteError? = nil) {
        self.ok = ok
        self.error = error
    }
}

public struct RemoteComposerConnector: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var state: String
    public var toolCount: Int?
    public var source: String
    public var connectorID: String?
    public var presetID: String?
    public init(id: String, name: String, state: String, toolCount: Int? = nil, source: String,
                connectorID: String? = nil, presetID: String? = nil) {
        self.id = id; self.name = name; self.state = state; self.toolCount = toolCount
        self.source = source; self.connectorID = connectorID; self.presetID = presetID
    }
}
public struct RemoteComposerState: Codable, Equatable, Sendable {
    public var nextMessageSuggestion: String?
    public var queuePaused: Bool
    public var connectors: [RemoteComposerConnector]?
    public var toolListFollowsNextTurn: Bool
    public var notice: String?
    public var harnessSwitch: RemoteHarnessSwitchState?
    public init(nextMessageSuggestion: String? = nil, queuePaused: Bool = false,
                connectors: [RemoteComposerConnector]? = nil, toolListFollowsNextTurn: Bool = false, notice: String? = nil,
                harnessSwitch: RemoteHarnessSwitchState? = nil) {
        self.nextMessageSuggestion = nextMessageSuggestion; self.queuePaused = queuePaused
        self.connectors = connectors; self.toolListFollowsNextTurn = toolListFollowsNextTurn
        self.notice = notice
        self.harnessSwitch = harnessSwitch
    }
}
