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
}

enum BotRunnerEvent: Equatable, Sendable {
    case compacted
    case disconnected
    case sessionUnavailable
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
}

enum BotAgentNote: String, Equatable, Sendable {
    case instructionsInFirstMessage
    case contextOnEveryTurn
    case builtInMemoryStaysOn
    case cannotReadMailOrCalendar
}

enum BotAgentFit {
    static let mailAndCalendarKinds: Set<String> = ["mail", "calendar"]

    static func readsMailOrCalendar(_ definition: BotDefinition) -> Bool {
        definition.access.contains { key, grant in
            !grant.isNothing && mailAndCalendarKinds.contains(String(key.split(separator: ".").first ?? ""))
        }
    }

    static func canRun(_ definition: BotDefinition, on profile: BotAgentProfile) -> Bool {
        !readsMailOrCalendar(definition) || profile.capabilities.canReadMailAndCalendar
    }

    static func notes(for profile: BotAgentProfile) -> [BotAgentNote] {
        var notes: [BotAgentNote] = []
        if !profile.capabilities.separateInstructions { notes.append(.instructionsInFirstMessage) }
        if !profile.capabilities.detectsCompaction { notes.append(.contextOnEveryTurn) }
        if !profile.capabilities.turnsOffMemoryPerSession { notes.append(.builtInMemoryStaysOn) }
        if !profile.capabilities.canReadMailAndCalendar { notes.append(.cannotReadMailOrCalendar) }
        return notes
    }

    static func policy(for definition: BotDefinition, on profile: BotAgentProfile) -> HarnessBotSessionPolicy {
        let guarded = readsMailOrCalendar(definition)
        return HarnessBotSessionPolicy(turnsOffMemory: profile.capabilities.turnsOffMemoryPerSession,
                                       turnsOffConnectors: profile.capabilities.turnsOffConnectors,
                                       blocksShellAndWeb: guarded && profile.capabilities.blocksShellAndWebExfiltration)
    }
}
