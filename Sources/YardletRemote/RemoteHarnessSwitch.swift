import Foundation

public enum RemoteHarnessSwitchStage {
    public static let none = "none"
    public static let planned = "planned"
    public static let prepared = "prepared"
    public static let sending = "sending"
    public static let uncertain = "uncertain"
    public static let deliveredWithoutReply = "deliveredWithoutReply"
}

public enum RemoteHarnessSwitchMode: String, Codable, Sendable, CaseIterable {
    case full
    case short
    case none
}

public enum RemoteHarnessSwitchBlocker {
    public static let notInstalled = "notInstalled"
    public static let signIn = "signIn"
    public static let limit = "limit"
    public static let terminal = "terminal"
}

public struct RemoteHarnessSwitchCarry: Codable, Equatable, Sendable {
    public var mode: String
    public var userMessages: Int
    public var omittedUserMessages: Int?
    public var agentReplies: Int?
    public var omittedAgentReplies: Int?
    public var changedFiles: Int?
    public var attachedImages: Int?
    public var imagesAsPaths: Bool?
    public var omitsTerminalTurns: Bool?

    public init(mode: String, userMessages: Int = 0, omittedUserMessages: Int? = nil, agentReplies: Int? = nil,
                omittedAgentReplies: Int? = nil, changedFiles: Int? = nil, attachedImages: Int? = nil,
                imagesAsPaths: Bool? = nil, omitsTerminalTurns: Bool? = nil) {
        self.mode = mode
        self.userMessages = userMessages
        self.omittedUserMessages = omittedUserMessages
        self.agentReplies = agentReplies
        self.omittedAgentReplies = omittedAgentReplies
        self.changedFiles = changedFiles
        self.attachedImages = attachedImages
        self.imagesAsPaths = imagesAsPaths
        self.omitsTerminalTurns = omitsTerminalTurns
    }
}

public struct RemoteHarnessSwitchChoice: Codable, Equatable, Sendable {
    public struct Limit: Codable, Equatable, Sendable {
        public var name: String
        public var remainingPercent: Double

        public init(name: String, remainingPercent: Double) {
            self.name = name
            self.remainingPercent = remainingPercent
        }
    }

    public var harness: String
    public var harnessName: String
    public var current: Bool?
    public var working: Bool?
    public var limits: [Limit]?
    public var blocker: String?
    public var needsTerminal: Bool?

    public init(harness: String, harnessName: String, current: Bool? = nil, working: Bool? = nil,
                limits: [Limit]? = nil, blocker: String? = nil, needsTerminal: Bool? = nil) {
        self.harness = harness
        self.harnessName = harnessName
        self.current = current
        self.working = working
        self.limits = limits
        self.blocker = blocker
        self.needsTerminal = needsTerminal
    }
}

public struct RemoteHarnessSwitchState: Codable, Equatable, Sendable {
    public var stage: String
    public var id: String?
    public var originHarness: String
    public var originName: String
    public var targetHarness: String
    public var targetName: String
    public var isReturn: Bool?
    public var failed: Bool?
    public var carry: RemoteHarnessSwitchCarry?
    public var choices: [RemoteHarnessSwitchChoice]

    public init(stage: String, id: String? = nil, originHarness: String, originName: String, targetHarness: String,
                targetName: String, isReturn: Bool? = nil, failed: Bool? = nil, carry: RemoteHarnessSwitchCarry? = nil,
                choices: [RemoteHarnessSwitchChoice] = []) {
        self.stage = stage
        self.id = id
        self.originHarness = originHarness
        self.originName = originName
        self.targetHarness = targetHarness
        self.targetName = targetName
        self.isReturn = isReturn
        self.failed = failed
        self.carry = carry
        self.choices = choices
    }
}

extension RemoteHarnessSwitchState {
    mutating func blockWhatNeedsTerminal() {
        for index in choices.indices where choices[index].needsTerminal == true && choices[index].blocker == nil {
            choices[index].blocker = RemoteHarnessSwitchBlocker.terminal
        }
    }
}

public struct RemoteHarnessSwitchMark: Codable, Equatable, Sendable {
    public var id: String
    public var harness: String
    public var harnessName: String
    public var isReturn: Bool?
    public var hasHandoff: Bool?

    public init(id: String, harness: String, harnessName: String, isReturn: Bool? = nil, hasHandoff: Bool? = nil) {
        self.id = id
        self.harness = harness
        self.harnessName = harnessName
        self.isReturn = isReturn
        self.hasHandoff = hasHandoff
    }
}

public struct RemoteHarnessSwitchPreview: Codable, Equatable, Sendable {
    public static let maxBytes = 1_048_576

    public var id: String
    public var mode: String?
    public var text: String
    public var truncated: Bool?

    public init(id: String, mode: String? = nil, text: String) {
        let kept = Self.capped(text, to: Self.maxBytes)
        self.id = id
        self.mode = mode
        self.text = kept
        truncated = kept.utf8.count < text.utf8.count ? true : nil
    }

    static func capped(_ text: String, to limit: Int) -> String {
        guard text.utf8.count > limit else { return text }
        var end = text.utf8.index(text.startIndex, offsetBy: limit)
        while end.samePosition(in: text) == nil { end = text.utf8.index(before: end) }
        return String(text[..<end])
    }
}

public enum RemoteHarnessSwitchAction: Equatable, Sendable {
    public enum Decision: String, Sendable, CaseIterable {
        case keep
        case undo
    }

    case choose(harness: String)
    case cancel(switchID: String)
    case setMode(RemoteHarnessSwitchMode, switchID: String)
    case readPreview(switchID: String)
    case readMark(markID: String)
    case resolve(Decision, switchID: String)

    static let types = ["chooseHarnessSwitch", "cancelHarnessSwitch", "setHarnessSwitchMode", "readHarnessSwitchPreview",
                        "resolveHarnessSwitchDelivery"]

    public var type: String {
        switch self {
        case .choose: "chooseHarnessSwitch"
        case .cancel: "cancelHarnessSwitch"
        case .setMode: "setHarnessSwitchMode"
        case .readPreview, .readMark: "readHarnessSwitchPreview"
        case .resolve: "resolveHarnessSwitchDelivery"
        }
    }

    public var isCommand: Bool {
        switch self {
        case .readPreview, .readMark: false
        case .choose, .cancel, .setMode, .resolve: true
        }
    }

    static func decode(type: String, harness: String?, mode: String?, switchID: String?, markID: String?,
                       action: String?) -> Result<Self, RemoteError> {
        func refuse(_ message: String) -> Result<Self, RemoteError> { .failure(RemoteError(.badRequest, message)) }
        let switchID = switchID.flatMap { $0.isEmpty ? nil : $0 }, markID = markID.flatMap { $0.isEmpty ? nil : $0 }
        switch type {
        case "chooseHarnessSwitch":
            guard let harness, !harness.isEmpty else { return refuse("Missing harness") }
            return .success(.choose(harness: harness))
        case "readHarnessSwitchPreview":
            switch (switchID, markID) {
            case let (id?, nil): return .success(.readPreview(switchID: id))
            case let (nil, id?): return .success(.readMark(markID: id))
            default: return refuse("Name either switchId or markId")
            }
        default:
            break
        }
        guard let switchID else { return refuse("Missing switchId") }
        switch type {
        case "cancelHarnessSwitch":
            return .success(.cancel(switchID: switchID))
        case "setHarnessSwitchMode":
            guard let mode = mode.flatMap(RemoteHarnessSwitchMode.init(rawValue:)) else {
                return refuse("mode must be full, short or none")
            }
            return .success(.setMode(mode, switchID: switchID))
        default:
            guard let decision = action.flatMap(Decision.init(rawValue:)) else { return refuse("action must be keep or undo") }
            return .success(.resolve(decision, switchID: switchID))
        }
    }

    var fields: (harness: String?, mode: String?, switchID: String?, markID: String?, action: String?) {
        switch self {
        case let .choose(harness): (harness, nil, nil, nil, nil)
        case let .cancel(id), let .readPreview(id): (nil, nil, id, nil, nil)
        case let .setMode(mode, id): (nil, mode.rawValue, id, nil, nil)
        case let .readMark(id): (nil, nil, nil, id, nil)
        case let .resolve(decision, id): (nil, nil, id, nil, decision.rawValue)
        }
    }
}

public struct RemoteHarnessSwitchAnswer: Equatable, Sendable {
    public var state: RemoteComposerState?
    public var preview: RemoteHarnessSwitchPreview?
    public var returnedMessage: String?

    public init(state: RemoteComposerState? = nil, preview: RemoteHarnessSwitchPreview? = nil, returnedMessage: String? = nil) {
        self.state = state
        self.preview = preview
        self.returnedMessage = returnedMessage
    }
}
