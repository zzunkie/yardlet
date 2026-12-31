import Foundation

struct BotAgentProfile: Equatable, Sendable {
    var vendor: String
    var capabilities: HarnessBotCapabilities
}

struct BotRunnerSession: Equatable, Hashable, Sendable {
    var harnessID: String
    var accountID: String?
    var sessionID: String
}

struct BotRunnerLaunch: Equatable, Sendable {
    var botID: String
    var workingFolder: URL
    var harnessID: String
    var accountID: String?
    var instructions: String?
    var policy: HarnessBotSessionPolicy
    var attachesTools = true

    var withoutTools: Bool { policy.withoutTools }
}

enum BotRunnerEvent: Equatable, Sendable {
    case compacted
    case disconnected
    case sessionUnavailable
}

struct BotTurnUsage: Equatable, Sendable {
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var costUSD: Double?

    var tokens: Int { inputTokens + outputTokens }
}

struct BotTurnResult: Equatable, Sendable {
    enum Outcome: Equatable, Sendable {
        case completed
        case failed(String)
        case cancelled
    }

    var outcome: Outcome
    var reply: String
    var events: [BotRunnerEvent] = []
    var usage: BotTurnUsage? = nil

    var succeeded: Bool { outcome == .completed }
}

enum BotRunnerError: Error, Equatable, Sendable {
    case sessionUnavailable(String)
    case unknownAgent(String)
    case startFailed(String)
}

protocol BotRunner: AnyObject, Sendable {
    func profile(for harnessID: String) -> BotAgentProfile?
    func start(_ launch: BotRunnerLaunch) async throws -> BotRunnerSession
    func resume(_ session: BotRunnerSession, launch: BotRunnerLaunch) async throws
    func send(_ text: String, in session: BotRunnerSession) async -> BotTurnResult
    func stop(_ session: BotRunnerSession) async
    func pendingEvents(in session: BotRunnerSession) async -> [BotRunnerEvent]
    func instructionFiles(in session: BotRunnerSession) async -> [String]?
}

extension BotRunner {
    func instructionFiles(in session: BotRunnerSession) async -> [String]? { nil }
}

enum BotAgentNote: String, Equatable, Sendable {
    case instructionsInFirstMessage
    case contextOnEveryTurn
    case builtInMemoryStaysOn
    case cannotReadMailOrCalendar
}

enum BotAgentFitReason: String, CaseIterable, Equatable, Sendable {
    case connectorsStayOn
    case shellAndWebStayOpen
}

enum BotAgentFit {
    static func canRun(_ definition: BotDefinition, on profile: BotAgentProfile) -> Bool {
        reasons(definition, on: profile).isEmpty
    }

    static func reasons(_ definition: BotDefinition, on profile: BotAgentProfile) -> [BotAgentFitReason] {
        BotAccess(definition).readsOutsideContent ? reasons(forOutsideContentOn: profile) : []
    }

    static func reasons(forOutsideContentOn profile: BotAgentProfile) -> [BotAgentFitReason] {
        var reasons: [BotAgentFitReason] = []
        if !profile.capabilities.turnsOffConnectors { reasons.append(.connectorsStayOn) }
        if !profile.capabilities.blocksShellAndWebExfiltration { reasons.append(.shellAndWebStayOpen) }
        return reasons
    }

    static func notes(for profile: BotAgentProfile) -> [BotAgentNote] {
        var notes: [BotAgentNote] = []
        if !profile.capabilities.separateInstructions { notes.append(.instructionsInFirstMessage) }
        if !profile.capabilities.detectsCompaction { notes.append(.contextOnEveryTurn) }
        if !profile.capabilities.turnsOffMemoryPerSession { notes.append(.builtInMemoryStaysOn) }
        if !reasons(forOutsideContentOn: profile).isEmpty { notes.append(.cannotReadMailOrCalendar) }
        return notes
    }

    static func policy(for definition: BotDefinition, on profile: BotAgentProfile) -> HarnessBotSessionPolicy {
        HarnessBotSessionPolicy(turnsOffMemory: profile.capabilities.turnsOffMemoryPerSession,
                                turnsOffConnectors: profile.capabilities.turnsOffConnectors,
                                blocksShellAndWeb: profile.capabilities.blocksShellAndWebExfiltration)
    }
}
