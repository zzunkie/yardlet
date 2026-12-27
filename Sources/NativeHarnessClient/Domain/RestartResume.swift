import Foundation

enum RestartResumePreference {
    static let key = "YardletContinueWorkAfterRestart"

    static func isOn(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}

enum RestartTrigger: String, Codable, Equatable, Sendable {
    case quit
    case update
}

struct RestartResumeRecord: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        let sessionID: UUID
        let harness: HarnessKind
        let providerSessionID: String
        let connection: ProviderConnection?
        let wasWaitingForApproval: Bool
        var sendsQueuedMessages: Bool? = nil
        var unseenContinuations: Int? = nil
        var interruptedAt: Date? = nil
        var lastActiveAt: Date? = nil
        var question: PermissionRequest? = nil
        var codexQuestion: CodexPendingServerRequest? = nil

        var cutOffQuestion: RestartQuestion? {
            question.map(RestartQuestion.request) ?? codexQuestion.map(RestartQuestion.codex)
        }
    }

    let trigger: RestartTrigger
    let recordedAt: Date
    let entries: [Entry]

    static let preferenceKey = "Yardlet.restartResumeRecord"

    static func load(from defaults: UserDefaults) -> Self? {
        StateFileWriter.shared.flush()
        guard let data = defaults.data(forKey: preferenceKey) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func save(to defaults: UserDefaults) {
        Self.change(defaults) { defaults in
            guard !entries.isEmpty, RestartResumePreference.isOn(in: defaults),
                  let data = try? JSONEncoder().encode(self) else {
                defaults.removeObject(forKey: Self.preferenceKey)
                return
            }
            defaults.set(data, forKey: Self.preferenceKey)
        }
    }

    static func remove(from defaults: UserDefaults) {
        change(defaults) { $0.removeObject(forKey: preferenceKey) }
    }

    private static func change(_ defaults: UserDefaults, _ apply: @escaping @Sendable (UserDefaults) -> Void) {
        nonisolated(unsafe) let defaults = defaults
        StateFileWriter.shared.write(preferenceKey, in: defaults) { apply(defaults) }
    }
}

struct CutOffMessages: Equatable, Sendable {
    var arrived = Set<UUID>()
    var unsure = Set<UUID>()

    func applied(to record: RestartResumeRecord?, unsent: Set<UUID>, sessions: [SessionRecord],
                 now: Date) -> RestartResumeRecord? {
        let leftOut = unsure.union(unsent)
        var entries = (record?.entries ?? []).filter { !leftOut.contains($0.sessionID) }
        let known = leftOut.union(entries.map(\.sessionID))
        entries += sessions.compactMap { session in
            guard arrived.contains(session.id), !known.contains(session.id),
                  let providerSessionID = session.providerSessionID else { return nil }
            return RestartResumeRecord.Entry(sessionID: session.id, harness: session.harness,
                providerSessionID: providerSessionID, connection: session.connection, wasWaitingForApproval: false,
                interruptedAt: now, lastActiveAt: session.updatedAt)
        }
        guard record != nil || !entries.isEmpty else { return nil }
        return RestartResumeRecord(trigger: record?.trigger ?? .quit, recordedAt: record?.recordedAt ?? now, entries: entries)
    }
}

enum RestartResumePolicy {
    static let maxAge: TimeInterval = 24 * 60 * 60
    static let launchLimit = 4
    static let startWindow: Duration = .seconds(30)
    static let unseenContinuationLimit = 3
    static let harnesses: Set<HarnessKind> = Set(
        [.claudeCode, .codex] + HarnessCatalog.builtIns.filter { $0.transport == .acp }.map(\.id))

    struct Candidate: Equatable, Sendable {
        let session: SessionRecord
        var hasQueuedMessages = false
        var stoppedByPerson = false
        var unseenContinuations = 0
        var isSubagentThread = false
        var waitingQuestion: RestartQuestion? = nil
    }

    static func entries(for candidates: [Candidate], stillToContinue: [RestartResumeRecord.Entry] = [],
                        now: Date = Date(), isOn: Bool) -> [RestartResumeRecord.Entry] {
        guard isOn else { return [] }
        let cutOff: [RestartResumeRecord.Entry] = candidates.compactMap { candidate in
            let session = candidate.session
            guard harnesses.contains(session.harness),
                  session.status == .running || session.status == .waitingForApproval,
                  let providerSessionID = session.providerSessionID, !providerSessionID.isEmpty,
                  !candidate.stoppedByPerson, candidate.unseenContinuations < unseenContinuationLimit,
                  !candidate.isSubagentThread else { return nil }
            var entry = RestartResumeRecord.Entry(sessionID: session.id, harness: session.harness,
                providerSessionID: providerSessionID, connection: session.connection,
                wasWaitingForApproval: session.status == .waitingForApproval,
                sendsQueuedMessages: candidate.hasQueuedMessages ? true : nil,
                unseenContinuations: candidate.unseenContinuations > 0 ? candidate.unseenContinuations : nil,
                lastActiveAt: session.updatedAt)
            switch candidate.waitingQuestion {
            case let .request(request)?: entry.question = request
            case let .codex(request)?: entry.codexQuestion = request
            case nil: break
            }
            return entry
        }
        let idle = Set(candidates.map(\.session).filter {
            $0.status != .running && $0.status != .waitingForApproval
        }.map(\.id))
        let carried = stillToContinue.filter { entry in
            guard idle.contains(entry.sessionID), let interruptedAt = entry.interruptedAt else { return false }
            return now < interruptedAt.addingTimeInterval(maxAge)
        }
        return cutOff + carried
    }

    struct Plan: Equatable, Sendable {
        var atLaunch: [UUID] = []
        var whenOpened: [UUID: Date] = [:]
        var questions: [UUID: RestartQuestion] = [:]
        var entries: [UUID: RestartResumeRecord.Entry] = [:]
    }

    static func plan(for record: RestartResumeRecord?, sessions: [SessionRecord], sendingQueue: Set<UUID> = [],
                     now: Date = Date(), isOn: Bool) -> Plan {
        guard isOn else { return Plan() }
        var plan = Plan()
        var atLaunch: [(id: UUID, lastActiveAt: Date)] = []
        for var entry in record?.entries ?? [] {
            guard let interruptedAt = entry.interruptedAt ?? record?.recordedAt else { continue }
            let deadline = interruptedAt.addingTimeInterval(maxAge)
            guard now < deadline, harnesses.contains(entry.harness),
                  let session = sessions.first(where: { $0.id == entry.sessionID }),
                  session.harness == entry.harness, session.providerSessionID == entry.providerSessionID,
                  session.connection == entry.connection, session.completionState == .interrupted,
                  session.status != .running, session.status != .waitingForApproval else { continue }
            entry.interruptedAt = interruptedAt
            plan.entries[session.id] = entry
            if let question = entry.cutOffQuestion {
                plan.questions[session.id] = question
            } else if entry.wasWaitingForApproval, !sendingQueue.contains(session.id) {
                plan.whenOpened[session.id] = deadline
            } else {
                atLaunch.append((session.id, entry.lastActiveAt ?? session.updatedAt))
            }
        }
        for session in sessions where sendingQueue.contains(session.id) && plan.entries[session.id] == nil
            && session.status != .running && session.status != .waitingForApproval {
            atLaunch.append((session.id, session.updatedAt))
        }
        plan.atLaunch = atLaunch.sorted { $0.lastActiveAt > $1.lastActiveAt }.map(\.id)
        return plan
    }
}

struct RestartResumeLine: Equatable, Sendable {
    var limit = RestartResumePolicy.launchLimit
    private(set) var waiting: [UUID] = []
    private(set) var starting: Set<UUID> = []

    mutating func append(_ ids: [UUID]) {
        for id in ids where !waiting.contains(id) && !starting.contains(id) { waiting.append(id) }
    }

    mutating func next() -> UUID? {
        guard starting.count < limit, !waiting.isEmpty else { return nil }
        let id = waiting.removeFirst()
        starting.insert(id)
        return id
    }

    @discardableResult
    mutating func finishStarting(_ id: UUID) -> Bool {
        starting.remove(id) != nil
    }

    @discardableResult
    mutating func removeWaiting(_ id: UUID) -> Bool {
        guard let index = waiting.firstIndex(of: id) else { return false }
        waiting.remove(at: index)
        return true
    }
}

enum TurnCut: String, Codable, Equatable, Sendable {
    case quit
    case connection
    case sleep
}

protocol HarnessInterruptedTurnContinuing: Actor {
    func continueInterruptedTurn(in session: HarnessSessionHandle, after cut: TurnCut) async throws -> Bool
}

enum RestartContinuation {
    static let claudeText = YardletSystemNotice.quitText
    static let claudeRetry = "Try again"
    static let claudeAfterConnection = claudeRetry
    static let claudeAfterSleep = YardletSystemNotice.sleepText
    static let claudeOrigin = "auto-continuation"
    static let codexTurnTrigger = "app_update_resume"
    static let codexResumeTrigger = "resume_interrupted_task"

    static func claudeText(after cut: TurnCut) -> String {
        switch cut {
        case .quit: claudeText
        case .connection: claudeAfterConnection
        case .sleep: claudeAfterSleep
        }
    }
}

enum ConnectionResumePolicy {
    static let delays: [TimeInterval] = [60, 300, 900]
    static var limit: Int { delays.count }
}

struct ConnectionResume: Equatable, Sendable {
    var cut: TurnCut
    var cutAt: Date
    var continuations: Int
    var isWaiting: Bool
    var isDue = false

    var dueAt: Date {
        cutAt.addingTimeInterval(ConnectionResumePolicy.delays[min(continuations, ConnectionResumePolicy.limit - 1)])
    }
}

enum RestartQuestion: Equatable, Sendable {
    case request(PermissionRequest)
    case codex(CodexPendingServerRequest)
}

enum RestartQuestionAnswer {
    static func message(questions: [PermissionQuestion], answers: [PermissionQuestionAnswer]) -> String {
        message(questions.map { question in
            (question.question, answers.first { $0.question == question.question }?.values ?? [])
        })
    }

    static func message(_ answered: [(question: String?, values: [String])]) -> String {
        answered.compactMap { question, values -> String? in
            let values = values.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard !values.isEmpty else { return nil }
            let answer = values.joined(separator: ", ")
            guard let question = question?.trimmingCharacters(in: .whitespacesAndNewlines), !question.isEmpty
            else { return answer }
            return question + "\n" + answer
        }.joined(separator: "\n\n")
    }
}
