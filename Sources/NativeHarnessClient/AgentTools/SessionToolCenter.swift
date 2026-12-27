import Foundation
import Observation
import YardletAgentTools
import YardletRemote

enum SessionToolPolicy {
    static let maximumDepth = 3

    static let concurrentChildrenFloor = 6

    static func strainedTotal(_ load: MacLoad) -> Int? {
        if load.memoryPressure >= .critical || load.thermalState == .critical { return 0 }
        if load.memoryPressure >= .warning || load.loadAverage >= Double(load.cores) * 2 { return concurrentChildrenFloor }
        return nil
    }

    static let strainedCallerFloor = 1

    static func concurrentChildrenCeiling(_ load: MacLoad) -> Int {
        max(concurrentChildrenFloor, Int(load.physicalMemory / (3 << 30)))
    }

    static func macHasRoom(_ load: MacLoad) -> Bool {
        load.thermalState != .serious && load.thermalState != .critical
            && load.memoryPressure == .normal
            && load.loadAverage < Double(load.cores)
    }

    static let startSpacing: Duration = .seconds(10)
    static let admissionInterval: Duration = .seconds(2)

    static func admitted(_ waiting: [(id: UUID, callerID: UUID)], running: [UUID: Int], runningInAll: Int,
                         load: MacLoad, mayStartAboveFloor: Bool) -> (ids: [UUID], aboveFloor: Bool) {
        var counts = running
        var total = runningInAll
        let strained = strainedTotal(load)
        var roomAboveFloor = mayStartAboveFloor && macHasRoom(load)
        var blocked = Set<UUID>()
        var ids: [UUID] = []
        var aboveFloor = false
        for entry in waiting where !blocked.contains(entry.callerID) {
            let count = counts[entry.callerID, default: 0]
            let floorRoom = strained.map { count < strainedCallerFloor || (count < concurrentChildrenFloor && total < $0) }
                ?? (count < concurrentChildrenFloor)
            if floorRoom {
                ids.append(entry.id)
            } else if roomAboveFloor, count < concurrentChildrenCeiling(load) {
                ids.append(entry.id)
                roomAboveFloor = false
                aboveFloor = true
            } else {
                blocked.insert(entry.callerID)
                continue
            }
            counts[entry.callerID] = count + 1
            total += 1
        }
        return (ids, aboveFloor)
    }

    static let splitNeighborsShareProject = true
    static let approvalTimeout: Duration = .seconds(600)
    static let notificationWatchLimit: Duration = .seconds(6 * 60 * 60)
    static let wholeQuotedMessageLength = 1_000

    static func waitCeiling(for harness: HarnessKind) -> Duration {
        switch harness {
        case .claudeCode, .codex: .seconds(25 * 60)
        default: .seconds(50)
        }
    }

    static let waitDefault: Duration = .seconds(120)

    static let idleAgentRunLife: Duration = .seconds(15 * 60)
    static let idleAgentRunLimit = 4
    static let steeredTurnWait: Duration = .seconds(30)

    static let selfArchiveResultWait: Duration = .seconds(10)
    static let selfArchiveUnseenCallWait: Duration = .seconds(3)
    static let selfArchiveStopWait: Duration = .seconds(15)

    static let readCharacterLimit = 16_000
    static let readDefaultTurns = 4
    static let readMaximumTurns = 10
    static let listDefaultLimit = 30
    static let listMaximumLimit = 100
}

struct SessionToolApproval: Identifiable, Equatable, Sendable {
    static let idPrefix = "yardlet-session-tool-"

    let id: String
    let taskID: UUID
    let request: PermissionRequest

    var conversationRequest: ConversationRequest {
        TranscriptConversationProjection.conversationRequest(
            request, state: .pending, entry: TranscriptEntry(content: .permission(request, state: .pending))
        )
    }
}

@MainActor
@Observable
final class AgentRun: Identifiable {
    enum State: Equatable, Sendable {
        case queued
        case starting
        case running
        case waitingForApproval
        case completed
        case failed(String)
        case stopped
        case interrupted

        var isFinished: Bool {
            switch self {
            case .completed, .failed, .stopped, .interrupted: true
            case .queued, .starting, .running, .waitingForApproval: false
            }
        }

        var word: String {
            switch self {
            case .queued: "queued"
            case .starting: "starting"
            case .running: "running"
            case .waitingForApproval: "waiting for the person's approval"
            case .completed: "completed"
            case let .failed(reason): "failed: \(reason)"
            case .stopped: "stopped"
            case .interrupted: "interrupted when Yardlet quit; it cannot continue"
            }
        }
    }

    let id: UUID
    let callerID: UUID
    let hostTaskID: UUID
    let harness: HarnessKind
    let model: String?
    let prompt: String
    let workspaceURL: URL
    let depth: Int
    let permission: TaskPermissionLevel
    @ObservationIgnored var options: [String: String] = [:]
    var startedAt: Date
    var notifiesCaller = false
    @ObservationIgnored var waitingCalls = 0
    var keepsNoProviderHistory = false
    var isEvaluationJudge = false
    var accountStart: AppModel.AccountStart?
    var connection: ProviderConnection? { accountStart?.connection }

    var state: State = .starting {
        didSet { if state != oldValue { stateDidChange?(self) } }
    }
    @ObservationIgnored var stateDidChange: (@MainActor (AgentRun) -> Void)?
    private(set) var entries: [TranscriptEntry] = []
    private var pendingPermissionEntries: [TranscriptEntry] = []
    var codexState: CodexTaskState? {
        get {
            access(keyPath: \.codexState)
            return storedCodexState
        }
        set {
            withMutation(keyPath: \.codexState) { storedCodexState = newValue }
        }
    }
    @ObservationIgnored private var storedCodexState: CodexTaskState?
    var answer: String?
    var currentAnswer: String? {
        if state.isFinished { return answer }
        return state == .waitingForApproval ? latestAnswer ?? answer : nil
    }

    var progressLine: String? {
        let latest: (item: ConversationItem, turnID: String)?
        if let codexThread, let turnID = codexThread.thread?.turns.last?.id {
            latest = CodexConversationProjection.lastItem(in: codexThread, workspaceURL: workspaceURL)
                .map { ($0, turnID) }
        } else {
            latest = presentation().turns.last.flatMap { turn in (turn.work + turn.answers).last.map { ($0, turn.id) } }
        }
        guard let latest,
              let remote = RemoteConversationProjection.item(latest.item, turnID: latest.turnID, harness: harness,
                                                             workspaceURL: workspaceURL, inWork: false)
        else { return nil }
        let text = remote.title ?? remote.text ?? ""
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.isEmpty ? nil : line
    }

    var answerLine: String? {
        answer?.split(whereSeparator: \.isNewline).first.map(String.init)
    }

    @ObservationIgnored var adapter: (any HarnessAdapter)?
    @ObservationIgnored var handle: HarnessSessionHandle?
    @ObservationIgnored var builder = TranscriptBuilder() {
        didSet {
            entries = builder.entries
            let pending = builder.pendingPermissionEntries
            if pendingPermissionEntries != pending { pendingPermissionEntries = pending }
        }
    }
    @ObservationIgnored var hasStartedTurn = false
    @ObservationIgnored var sawWork = false
    @ObservationIgnored var lastError: String?
    @ObservationIgnored var usageLimit: HarnessRateLimit?
    @ObservationIgnored var consumers: [Task<Void, Never>] = []
    @ObservationIgnored var heldMessages: [String] = []
    @ObservationIgnored var unreadSteers: [String: String] = [:]
    @ObservationIgnored var steerTakenAtTurnEnd = false
    @ObservationIgnored var steeredTurnWait: Task<Void, Never>?
    @ObservationIgnored var isStartingTurn = false
    @ObservationIgnored var codexTurnBaseline: Int?
    @ObservationIgnored var awaitsNextTranscriptTurn = false
    @ObservationIgnored var idleSince: ContinuousClock.Instant?
    @ObservationIgnored var idleExpiry: Task<Void, Never>?
    @ObservationIgnored var recordedForEvaluation = false
    @ObservationIgnored fileprivate var keptWrite: UUID?
    @ObservationIgnored fileprivate var isKept = false
    @ObservationIgnored private(set) var finishes = 0
    private(set) var hasLetGoOfTranscript = false
    @ObservationIgnored var leavesOnceKept = false

    var isIdle: Bool { idleSince != nil }

    var awaitsSteeredTurn: Bool { steeredTurnWait != nil }

    func stopAwaitingSteeredTurn() {
        steeredTurnWait?.cancel()
        steeredTurnWait = nil
    }

    init(id: UUID = UUID(), callerID: UUID, hostTaskID: UUID, harness: HarnessKind, model: String? = nil,
         prompt: String, workspaceURL: URL, depth: Int, permission: TaskPermissionLevel = .standard,
         startedAt: Date = Date()) {
        self.id = id
        self.callerID = callerID
        self.hostTaskID = hostTaskID
        self.harness = harness
        self.model = model
        self.prompt = prompt
        self.workspaceURL = workspaceURL
        self.depth = depth
        self.permission = permission
        self.startedAt = startedAt
    }

    var label: String {
        AgentRun.label(harness: harness, model: model)
    }

    nonisolated static func harnessLabel(harness: HarnessKind?, model: String?) -> String {
        let name = harness?.displayName ?? L10n.string("Subagent")
        guard let model, !model.isEmpty else { return name }
        return "\(name) · \(model)"
    }

    nonisolated static func label(harness: HarnessKind?, model: String?) -> String {
        let name = harness?.displayName ?? L10n.string("Subagent")
        guard let model, !model.isEmpty else { return L10n.format("%@ agent", name) }
        return L10n.format("%@ agent · %@", name, model)
    }

    func presentation() -> ConversationPresentation {
        if let codexThread {
            return CodexConversationProjection.presentation(codexThread, workspaceURL: workspaceURL,
                                                            historySelection: nil)
        }
        return TranscriptConversationProjection.presentation(
            from: entries, harness: harness, status: state.isFinished ? .ready : .running,
            latestTurnIsComplete: state == .completed)
    }

    private var codexThread: CodexTaskState? {
        codexState?.thread?.turns.isEmpty == false ? codexState : nil
    }

    private var awaitsNewTurn: Bool {
        if harness != .codex { return awaitsNextTranscriptTurn }
        guard let codexTurnBaseline else { return false }
        return (codexState?.thread?.turns.count ?? 0) <= codexTurnBaseline
    }

    var latestAnswer: String? {
        guard !awaitsNewTurn else { return nil }
        if let codexThread { return CodexConversationProjection.latestAnswer(in: codexThread, workspaceURL: workspaceURL) }
        return AppModel.latestAnswer(in: presentation())
    }

    var lastWords: String? {
        guard !awaitsNewTurn, let turn = presentation().turns.last else { return nil }
        for item in (turn.work + turn.answers).reversed() {
            switch item.kind {
            case let .answer(text, _), let .commentary(text, _):
                if !text.isEmpty { return text }
            default:
                continue
            }
        }
        return nil
    }

    var name: String { ConversationSubagent.name(asked: prompt) ?? label }

    var pendingRequests: [ConversationRequest] {
        guard !state.isFinished else { return [] }
        let requests = if let codexThread {
            CodexConversationProjection.pendingRequests(in: codexThread)
        } else {
            pendingPermissionEntries.compactMap { entry -> ConversationRequest? in
                guard let request = entry.pendingPermission else { return nil }
                return TranscriptConversationProjection.conversationRequest(request, state: .pending, entry: entry)
            }
        }
        return requests.map { request in
            var request = request
            request.id = Self.requestID(request.id, of: id)
            request.title = L10n.format("%@: %@", name, request.title)
            return request
        }
    }

    nonisolated static let requestIDPrefix = "yardlet-agent-request-"

    nonisolated static func requestID(_ providerID: String, of runID: UUID) -> String {
        "\(requestIDPrefix)\(runID.uuidString):\(providerID)"
    }

    func providerRequestID(_ requestID: String) -> String? {
        let prefix = Self.requestID("", of: id)
        guard requestID.hasPrefix(prefix), pendingRequests.contains(where: { $0.id == requestID }) else { return nil }
        return String(requestID.dropFirst(prefix.count))
    }

    func finishTranscript(_ entries: [TranscriptEntry]) {
        var expired = entries
        for index in expired.indices {
            guard case let .permission(request, .pending) = expired[index].content else { continue }
            expired[index].content = .permission(request, state: .expired)
        }
        self.entries = expired
        pendingPermissionEntries = []
        finishes += 1
    }

    func letGoOfTranscript() {
        builder = TranscriptBuilder()
        entries = []
        pendingPermissionEntries = []
        if storedCodexState != nil { codexState = nil }
        hasLetGoOfTranscript = true
    }
}

@MainActor
@Observable
final class SessionToolCenter {
    private(set) var approvals: [UUID: [SessionToolApproval]] = [:]
    private(set) var runs: [UUID: AgentRun] = [:]

    @ObservationIgnored private var approvalWaiters: [String: CheckedContinuation<CardEnd, Never>] = [:]
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let madeTasksKey = "Yardlet.sessionTools.depth"
    @ObservationIgnored var runDirectory: URL?
    @ObservationIgnored var letsGoOfFinishedRuns = false
    let keptRunWriter = StateFileWriter()
    @ObservationIgnored private var pendingRunWrites: [URL: UUID] = [:]
    @ObservationIgnored var waitCeilingOverride: Duration?
    @ObservationIgnored var selfArchiveWaitOverride: Duration?
    @ObservationIgnored var idleAgentRunLifeOverride: Duration?
    @ObservationIgnored var steeredTurnWaitOverride: Duration?
    struct PendingTurnReport: Codable, Equatable, Sendable {
        var id: UUID = UUID()
        var callerTaskID: UUID
        var armedAt: Date
        var priorTurnID: String?
        var requiresTurnAdvance: Bool = false
        var awaitsNewTurn: Bool = false
        var messagedCaller: Bool = false
        var failedBeforeNewTurn: Bool = false
        var isOld: Bool?
    }

    struct HeldReply: Codable, Equatable, Sendable {
        var id: UUID = UUID()
        var callerTaskID: UUID
        var senderID: UUID
        var senderName: String?
        var body: String
        var waitsForPerson: Bool?
        var heldAt: Date?
    }

    @ObservationIgnored private(set) var archivingSelf: Set<UUID> = []
    @ObservationIgnored var reportedToParent: Set<UUID> = []
    @ObservationIgnored var activePersonTurnSessionIDs: Set<UUID> = []
    @ObservationIgnored private(set) var pendingTurnReports: [UUID: PendingTurnReport] = [:]
    @ObservationIgnored private(set) var deliveredTurnIDs: [UUID: String] = [:]
    @ObservationIgnored private var turnEndWatchers: [UUID: (token: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var deliveringTurnReports: Set<UUID> = []
    @ObservationIgnored private var pendingAgentRunDeliveries: [UUID: Set<UUID>] = [:]
    @ObservationIgnored private var taskWaiters: [UUID: [UUID: Int]] = [:]
    @ObservationIgnored private let pendingTurnReportsKey = "Yardlet.sessionTools.pendingTurnReports"
    @ObservationIgnored private let deliveredTurnIDsKey = "Yardlet.sessionTools.deliveredTurnIDs"
    @ObservationIgnored private(set) var heldReplies: [HeldReply] = []
    @ObservationIgnored private var replySenders: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var callersThatTookNoReply = Set<UUID>()
    @ObservationIgnored private let heldRepliesKey = "Yardlet.sessionTools.heldReplies"

    init(defaults: UserDefaults = .yardlet) {
        self.defaults = defaults
        loadTurnEndReportState()
        if let data = defaults.data(forKey: heldRepliesKey) {
            heldReplies = (try? JSONDecoder().decode([HeldReply].self, from: data)) ?? []
        }
    }

    func hold(_ reply: HeldReply, now: Date = Date()) {
        var reply = reply
        reply.heldAt = now
        heldReplies.append(reply)
        persistHeldReplies()
    }

    func holdUndelivered(_ reply: HeldReply, untilChange: Bool, now: Date = Date()) {
        var reply = reply
        reply.heldAt = reply.heldAt ?? now
        heldReplies.insert(reply, at: 0)
        if untilChange { callersThatTookNoReply.insert(reply.callerTaskID) }
        persistHeldReplies()
    }

    func tookNoReply(_ callerTaskID: UUID) -> Bool { callersThatTookNoReply.contains(callerTaskID) }

    func mayTakeReplies(_ callerTaskID: UUID) -> Bool { callersThatTookNoReply.remove(callerTaskID) != nil }

    func markOldTurnReport(for taskID: UUID) {
        guard pendingTurnReports[taskID] != nil else { return }
        pendingTurnReports[taskID]?.isOld = true
        persistPendingTurnReports()
    }

    func keepOldRepliesForPerson(now: Date = Date()) {
        let old = heldReplies.indices.filter { index in
            heldReplies[index].waitsForPerson != true
                && heldReplies[index].heldAt.map { now >= $0.addingTimeInterval(RestartResumePolicy.maxAge) } == true
        }
        guard !old.isEmpty else { return }
        for index in old { heldReplies[index].waitsForPerson = true }
        persistHeldReplies()
    }

    func nextReply(to callerTaskID: UUID) -> HeldReply? {
        guard !callersThatTookNoReply.contains(callerTaskID) else { return nil }
        return heldReplies.first { $0.callerTaskID == callerTaskID && $0.waitsForPerson != true }
    }

    func releaseReplies(to callerTaskID: UUID) -> Bool {
        var released = false
        for index in heldReplies.indices
            where heldReplies[index].callerTaskID == callerTaskID && heldReplies[index].waitsForPerson == true {
            heldReplies[index].waitsForPerson = nil
            released = true
        }
        if released { persistHeldReplies() }
        return released
    }

    func takeReply(_ id: UUID) -> HeldReply? {
        guard let index = heldReplies.firstIndex(where: { $0.id == id }) else { return nil }
        let reply = heldReplies.remove(at: index)
        persistHeldReplies()
        return reply
    }

    func forgetReplies(to callerTaskID: UUID, from senderID: UUID? = nil) {
        let kept = heldReplies.filter { $0.callerTaskID != callerTaskID || (senderID != nil && $0.senderID != senderID) }
        guard kept.count != heldReplies.count else { return }
        heldReplies = kept
        if !kept.contains(where: { $0.callerTaskID == callerTaskID }) { callersThatTookNoReply.remove(callerTaskID) }
        persistHeldReplies()
    }

    private func persistHeldReplies() {
        if heldReplies.isEmpty {
            defaults.removeObject(forKey: heldRepliesKey)
        } else if let data = try? JSONEncoder().encode(heldReplies) {
            defaults.set(data, forKey: heldRepliesKey)
        }
    }

    func isSendingReplies(to callerTaskID: UUID) -> Bool {
        replySenders[callerTaskID] != nil
    }

    func setReplySender(_ task: Task<Void, Never>?, to callerTaskID: UUID) {
        replySenders[callerTaskID] = task
    }

    func pendingTurnReport(for taskID: UUID) -> PendingTurnReport? {
        pendingTurnReports[taskID]
    }

    func armTurnEndReport(for taskID: UUID, callerTaskID: UUID, priorTurnID: String?,
                          requiresTurnAdvance: Bool, awaitsNewTurn: Bool, armedAt: Date = Date()) {
        pendingTurnReports[taskID] = PendingTurnReport(
            callerTaskID: callerTaskID,
            armedAt: armedAt,
            priorTurnID: priorTurnID,
            requiresTurnAdvance: requiresTurnAdvance,
            awaitsNewTurn: awaitsNewTurn,
            messagedCaller: false,
            failedBeforeNewTurn: false
        )
        persistPendingTurnReports()
    }

    func clearReported(from taskID: UUID) {
        reportedToParent.remove(taskID)
        if pendingTurnReports[taskID]?.messagedCaller == true {
            pendingTurnReports[taskID]?.messagedCaller = false
            persistPendingTurnReports()
        }
    }

    func noteReported(from taskID: UUID, to targetID: UUID, isParent: Bool, reachedImmediately: Bool) {
        if reachedImmediately && isParent {
            reportedToParent.insert(taskID)
        }
        if pendingTurnReports[taskID]?.callerTaskID == targetID {
            pendingTurnReports[taskID]?.messagedCaller = true
            persistPendingTurnReports()
        }
    }

    func noteNewTurnStarted(in taskID: UUID, priorTurnID: String? = nil) {
        guard var report = pendingTurnReports[taskID] else { return }
        var changed = false
        if report.awaitsNewTurn {
            report.awaitsNewTurn = false
            if let priorTurnID { report.priorTurnID = priorTurnID }
            changed = true
        }
        if report.messagedCaller {
            report.messagedCaller = false
            changed = true
        }
        if report.failedBeforeNewTurn {
            report.failedBeforeNewTurn = false
            changed = true
        }
        guard changed else { return }
        pendingTurnReports[taskID] = report
        persistPendingTurnReports()
    }

    func noteQueuedFollowUpFailed(in taskID: UUID, currentTurnID: String?) {
        guard var report = pendingTurnReports[taskID] else { return }
        report.awaitsNewTurn = false
        report.failedBeforeNewTurn = true
        if report.requiresTurnAdvance, let currentTurnID {
            report.priorTurnID = currentTurnID
        }
        pendingTurnReports[taskID] = report
        persistPendingTurnReports()
        taskMayHaveSettled?(taskID)
    }

    func beginAgentRunDelivery(_ runID: UUID, forHost hostTaskID: UUID) {
        pendingAgentRunDeliveries[hostTaskID, default: []].insert(runID)
    }

    func endAgentRunDelivery(_ runID: UUID, forHost hostTaskID: UUID) {
        guard var runs = pendingAgentRunDeliveries[hostTaskID] else { return }
        runs.remove(runID)
        pendingAgentRunDeliveries[hostTaskID] = runs.isEmpty ? nil : runs
    }

    func hasPendingAgentRunDelivery(forHost hostTaskID: UUID) -> Bool {
        pendingAgentRunDeliveries[hostTaskID]?.isEmpty == false
    }

    func beginDeliveringTurnReport(for taskID: UUID) -> Bool {
        deliveringTurnReports.insert(taskID).inserted
    }

    func endDeliveringTurnReport(for taskID: UUID) {
        deliveringTurnReports.remove(taskID)
    }

    func recordDeliveredTurn(_ turnID: String?, for taskID: UUID) {
        guard let turnID, !turnID.isEmpty, deliveredTurnIDs[taskID] != turnID else { return }
        deliveredTurnIDs[taskID] = turnID
        persistDeliveredTurnIDs()
    }

    func hasDeliveredTurn(_ turnID: String?, for taskID: UUID) -> Bool {
        guard let turnID, !turnID.isEmpty else { return false }
        return deliveredTurnIDs[taskID] == turnID
    }

    func clearDeliveredTurn(for taskID: UUID) {
        guard deliveredTurnIDs.removeValue(forKey: taskID) != nil else { return }
        persistDeliveredTurnIDs()
    }

    func pruneDeliveredTurnIDs(keeping activeIDs: Set<UUID>) {
        let filtered = deliveredTurnIDs.filter { activeIDs.contains($0.key) }
        guard filtered.count != deliveredTurnIDs.count else { return }
        deliveredTurnIDs = filtered
        persistDeliveredTurnIDs()
    }

    func clearPendingTurnReport(for taskID: UUID, matching reportID: UUID? = nil, cancelWatcher: Bool = true) {
        if let reportID, pendingTurnReports[taskID]?.id != reportID { return }
        let removed = pendingTurnReports.removeValue(forKey: taskID)
        if removed != nil { persistPendingTurnReports() }
        if cancelWatcher {
            turnEndWatchers.removeValue(forKey: taskID)?.task.cancel()
        }
        if let callerTaskID = removed?.callerTaskID {
            taskMayHaveSettled?(callerTaskID)
        }
    }

    func cancelPendingTurnReports(forCaller callerTaskID: UUID) {
        let targets = pendingTurnReports.compactMap { $0.value.callerTaskID == callerTaskID ? $0.key : nil }
        for taskID in targets {
            clearPendingTurnReport(for: taskID)
        }
    }

    func setTurnEndWatcher(_ task: Task<Void, Never>, token: UUID, for taskID: UUID) {
        turnEndWatchers.removeValue(forKey: taskID)?.task.cancel()
        turnEndWatchers[taskID] = (token, task)
    }

    func clearTurnEndWatcher(for taskID: UUID, token: UUID) {
        guard turnEndWatchers[taskID]?.token == token else { return }
        turnEndWatchers.removeValue(forKey: taskID)
    }

    func hasTurnEndWatcher(for taskID: UUID) -> Bool {
        turnEndWatchers[taskID] != nil
    }

    func cancelTurnEndWatchers() {
        for entry in turnEndWatchers.values { entry.task.cancel() }
        turnEndWatchers.removeAll()
        for sender in replySenders.values { sender.cancel() }
        replySenders.removeAll()
    }

    func beginWaiting(callerTaskID: UUID, for targetTaskID: UUID) {
        taskWaiters[targetTaskID, default: [:]][callerTaskID, default: 0] += 1
    }

    func endWaiting(callerTaskID: UUID, for targetTaskID: UUID) {
        guard var counts = taskWaiters[targetTaskID], let current = counts[callerTaskID] else { return }
        if current <= 1 {
            counts.removeValue(forKey: callerTaskID)
        } else {
            counts[callerTaskID] = current - 1
        }
        taskWaiters[targetTaskID] = counts.isEmpty ? nil : counts
    }

    func isCallerWaiting(_ callerTaskID: UUID, for targetTaskID: UUID) -> Bool {
        (taskWaiters[targetTaskID]?[callerTaskID] ?? 0) > 0
    }

    private func loadTurnEndReportState() {
        if let data = defaults.data(forKey: pendingTurnReportsKey),
           let decoded = try? JSONDecoder().decode([String: PendingTurnReport].self, from: data) {
            pendingTurnReports = Dictionary(uniqueKeysWithValues: decoded.compactMap { key, value in
                UUID(uuidString: key).map { ($0, value) }
            })
        }
        if let data = defaults.data(forKey: deliveredTurnIDsKey),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            deliveredTurnIDs = Dictionary(uniqueKeysWithValues: decoded.compactMap { key, value in
                UUID(uuidString: key).map { ($0, value) }
            })
        }
    }

    private func persistPendingTurnReports() {
        if pendingTurnReports.isEmpty {
            defaults.removeObject(forKey: pendingTurnReportsKey)
            return
        }
        let encoded = Dictionary(uniqueKeysWithValues: pendingTurnReports.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(encoded) {
            defaults.set(data, forKey: pendingTurnReportsKey)
        }
    }

    private func persistDeliveredTurnIDs() {
        if deliveredTurnIDs.isEmpty {
            defaults.removeObject(forKey: deliveredTurnIDsKey)
            return
        }
        let encoded = Dictionary(uniqueKeysWithValues: deliveredTurnIDs.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(encoded) {
            defaults.set(data, forKey: deliveredTurnIDsKey)
        }
    }

    func beginArchivingSelf(_ taskID: UUID) -> Bool {
        archivingSelf.insert(taskID).inserted
    }

    func endArchivingSelf(_ taskID: UUID) {
        archivingSelf.remove(taskID)
    }

    func isArchivingSelf(_ taskID: UUID) -> Bool {
        archivingSelf.contains(taskID)
    }

    @ObservationIgnored private var answering: Set<String> = []

    func beginAnswering(_ requestID: String, in taskID: UUID) -> Bool {
        answering.insert("\(taskID.uuidString) \(requestID)").inserted
    }

    func endAnswering(_ requestID: String, in taskID: UUID) {
        answering.remove("\(taskID.uuidString) \(requestID)")
    }

    func hasSettled(_ requestID: String, in taskID: UUID) -> Bool {
        requestID.hasPrefix(SessionToolApproval.idPrefix) ? approval(requestID) == nil
            : requestID.hasPrefix(AgentRun.requestIDPrefix) && agentRequest(requestID, in: taskID) == nil
    }

    func agentRequest(_ requestID: String, in taskID: UUID) -> (run: AgentRun, providerID: String)? {
        for run in runs(hostedBy: taskID) {
            if let providerID = run.providerRequestID(requestID) { return (run, providerID) }
        }
        return nil
    }

    func approvals(for taskID: UUID) -> [SessionToolApproval] {
        approvals[taskID] ?? []
    }

    func approval(_ id: String) -> SessionToolApproval? {
        approvals.values.lazy.flatMap { $0 }.first { $0.id == id }
    }

    func ask(_ request: PermissionRequest, in taskID: UUID, callerID: UUID? = nil,
             timeout: Duration = SessionToolPolicy.approvalTimeout,
             onChange: @escaping @MainActor () -> Void) async -> Bool {
        await choose(request, in: taskID, callerID: callerID, timeout: timeout, onChange: onChange) != nil
    }

    func choose(_ request: PermissionRequest, in taskID: UUID, callerID: UUID? = nil,
                timeout: Duration = SessionToolPolicy.approvalTimeout,
                onChange: @escaping @MainActor () -> Void) async -> String? {
        if case let .allowed(action) = await decide(request, in: taskID, callerID: callerID, wait: timeout,
                                                    onChange: onChange) {
            return action
        }
        return nil
    }

    enum CardAnswer: Equatable, Sendable {
        case allowed(String)
        case denied(String)
        case declined
        case cancelled
        case unanswered(cardStays: Duration?)
    }

    func decide(_ request: PermissionRequest, in taskID: UUID, callerID: UUID?, wait: Duration, boundToCall: Bool = false,
                onChange: @escaping @MainActor () -> Void) async -> CardAnswer {
        guard !Task.isCancelled else { return .declined }
        let key = boundToCall ? request.id : Self.cardKey(request, taskID: taskID, callerID: callerID)
        let now = ContinuousClock.now
        leftAnswers = leftAnswers.filter { $0.value.until > now }
        if let left = leftAnswers.removeValue(forKey: key) { return left.answer }
        let id: String
        if let leftID = leftCards.removeValue(forKey: key), cards[leftID] != nil {
            id = leftID
        } else {
            id = request.id
            let expires = now + cardLife
            approvals[taskID, default: []].append(SessionToolApproval(id: id, taskID: taskID, request: request))
            cards[id] = Card(key: key, boundToCall: boundToCall, taskID: taskID, callerID: callerID, expires: expires, onChange: onChange,
                             life: Task { @MainActor [weak self] in
                                 try? await Task.sleep(until: expires)
                                 guard !Task.isCancelled else { return }
                                 self?.expire(id)
                             })
            onChange()
        }
        guard let expires = cards[id]?.expires else { return .declined }
        let callEnds = now + max(.zero, wait)
        let staysUp = !boundToCall && ApprovalWait.record != nil
        let leaving = callEnds < expires ? Task { @MainActor [weak self] in
            try? await Task.sleep(until: callEnds)
            guard !Task.isCancelled else { return }
            if staysUp { self?.leave(id) } else { self?.cancelWaiter(id) }
        } : nil
        let end = await ApprovalWait.whilePersonReads {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    approvalWaiters[id] = continuation
                }
            } onCancel: {
                Task { @MainActor [weak self] in self?.cancelWaiter(id) }
            }
        }
        leaving?.cancel()
        onChange()
        switch end {
        case let .answered(answer):
            return answer
        case .left:
            let stays = max(.zero, expires - .now)
            ApprovalWait.record?.note(.init(cardStays: stays))
            return .unanswered(cardStays: stays)
        case .expired:
            ApprovalWait.record?.note(.init(cardStays: nil))
            return .unanswered(cardStays: nil)
        }
    }

    @discardableResult
    func answer(_ id: String, allow: Bool, actionID: String? = nil) -> Bool {
        guard let request = approval(id)?.request, let card = takeCard(id) else { return false }
        let answer: CardAnswer
        let decision: PermissionDecision = allow ? .allow : .deny
        if let actionID, request.actions.contains(where: { $0.id == actionID && $0.decision == decision }) {
            answer = allow ? .allowed(actionID) : .denied(actionID)
        } else if allow && !card.boundToCall {
            answer = .allowed(PermissionActionPreference.preferred(from: request.actions, decision: .allow)?.id ?? "")
        } else {
            answer = .declined
        }
        if let waiter = approvalWaiters.removeValue(forKey: id) {
            waiter.resume(returning: .answered(answer))
        } else {
            leftAnswers[card.key] = (answer, card.taskID, card.callerID, ContinuousClock.now + cardLife)
            card.onChange()
        }
        return true
    }

    func isBoundForm(_ id: String) -> Bool { cards[id]?.boundToCall == true }

    func dismissBoundForm(_ id: String) -> Bool {
        guard isBoundForm(id) else { return false }
        return answer(id, allow: false)
    }

    func refuseApprovals(in taskID: UUID, stopping: Bool = false) {
        for approval in approvals(for: taskID) {
            if stopping, cards[approval.id]?.boundToCall == true {
                cancelWaiter(approval.id, answer: .cancelled)
            } else if approvalWaiters[approval.id] != nil {
                answer(approval.id, allow: false)
            } else {
                withdraw(approval.id)
            }
        }
        leftAnswers = leftAnswers.filter { $0.value.taskID != taskID }
    }

    func refuseApprovals(of callerID: UUID) {
        for (id, card) in cards where card.callerID == callerID {
            if approvalWaiters[id] != nil { answer(id, allow: false) } else { withdraw(id) }
        }
        leftAnswers = leftAnswers.filter { $0.value.callerID != callerID }
    }

    @ObservationIgnored var cardLife: Duration = SessionToolPolicy.approvalTimeout

    private enum CardEnd {
        case answered(CardAnswer)
        case left
        case expired
    }

    private struct Card {
        let key: String
        let boundToCall: Bool
        let taskID: UUID
        let callerID: UUID?
        let expires: ContinuousClock.Instant
        let onChange: @MainActor () -> Void
        let life: Task<Void, Never>
    }

    @ObservationIgnored private var cards: [String: Card] = [:]
    @ObservationIgnored private var leftCards: [String: String] = [:]
    @ObservationIgnored private var leftAnswers: [String: (answer: CardAnswer, taskID: UUID, callerID: UUID?,
                                                           until: ContinuousClock.Instant)] = [:]

    private static func cardKey(_ request: PermissionRequest, taskID: UUID, callerID: UUID?) -> String {
        [taskID.uuidString, callerID?.uuidString ?? "", request.title, request.detail ?? "", request.command ?? "",
         request.actions.map(\.id).joined(separator: ",")].joined(separator: "\u{1}")
    }

    private func takeCard(_ id: String) -> Card? {
        guard let card = cards.removeValue(forKey: id) else { return nil }
        card.life.cancel()
        if leftCards[card.key] == id { leftCards[card.key] = nil }
        let kept = (approvals[card.taskID] ?? []).filter { $0.id != id }
        approvals[card.taskID] = kept.isEmpty ? nil : kept
        return card
    }

    private func leave(_ id: String) {
        guard let card = cards[id], let waiter = approvalWaiters.removeValue(forKey: id) else { return }
        if let earlier = leftCards[card.key], earlier != id { withdraw(earlier) }
        leftCards[card.key] = id
        waiter.resume(returning: .left)
    }

    private func expire(_ id: String) {
        guard let card = takeCard(id) else { return }
        if let waiter = approvalWaiters.removeValue(forKey: id) {
            waiter.resume(returning: .expired)
        } else {
            card.onChange()
        }
    }

    private func cancelWaiter(_ id: String, answer: CardAnswer = .declined) {
        guard let waiter = approvalWaiters.removeValue(forKey: id) else { return }
        _ = takeCard(id)
        waiter.resume(returning: .answered(answer))
    }

    private func withdraw(_ id: String) {
        guard approvalWaiters[id] == nil, let card = takeCard(id) else { return }
        card.onChange()
    }

    func add(_ run: AgentRun) {
        runs[run.id] = run
        run.stateDidChange = { [weak self] run in
            self?.taskMayHaveSettled?(run.id)
            self?.taskMayHaveSettled?(run.hostTaskID)
        }
    }

    func run(_ id: UUID) -> AgentRun? {
        runs[id]
    }

    var idleRuns: [AgentRun] {
        runs.values.compactMap { run in run.idleSince.map { (run, $0) } }.sorted { $0.1 < $1.1 }.map(\.0)
    }

    var hostsOfUnfinishedRuns: Set<UUID> {
        Set(runs.values.lazy.filter { !$0.state.isFinished }.map(\.hostTaskID))
    }

    func runs(hostedBy taskID: UUID) -> [AgentRun] {
        runs.values.filter { $0.hostTaskID == taskID }.sorted { $0.startedAt < $1.startedAt }
    }

    func run(agentID: String?, prompt: String, hostTaskID: UUID?) -> AgentRun? {
        if let agentID, let id = UUID(uuidString: agentID), let run = runs[id] { return run }
        guard let hostTaskID else { return nil }
        return runs(hostedBy: hostTaskID).last { $0.prompt == prompt }
    }

    @ObservationIgnored private var starters: [UUID: UUID] = [:]

    func noteStarted(_ id: UUID, by callerID: UUID) {
        starters[id] = callerID
    }

    func started(by callerID: UUID) -> [UUID] {
        starters.filter { $0.value == callerID }.map(\.key)
    }

    var allStarted: [UUID] { Array(starters.keys) }

    @ObservationIgnored private var stops: [UUID: Int] = [:]

    func noteStop(of taskID: UUID) { stops[taskID, default: 0] += 1 }

    func stops(of taskID: UUID) -> Int { stops[taskID] ?? 0 }

    @ObservationIgnored private var knownRequests: [UUID: [String]] = [:]

    func newRequests(among ids: [String], in taskID: UUID) -> [String] {
        let known = knownRequests[taskID] ?? []
        let new = ids.filter { !known.contains($0) }
        knownRequests[taskID] = ids.isEmpty ? nil : known.filter(ids.contains) + new
        return new
    }

    func newestRequest(among ids: [String], in taskID: UUID) -> String? {
        let known = knownRequests[taskID] ?? []
        return ids.last { !known.contains($0) } ?? known.last(where: ids.contains)
    }

    struct QueuedStart {
        let id: UUID
        let callerID: UUID
        var hostTaskID: UUID?
        let firstMessage: String?
        var laterMessages: [String] = []
        let start: @MainActor (QueuedStart) async -> Void
    }

    private(set) var queue: [QueuedStart] = []
    @ObservationIgnored var starting: Set<UUID> = [] {
        didSet { for id in oldValue.subtracting(starting) { taskMayHaveSettled?(id) } }
    }
    @ObservationIgnored var taskMayHaveSettled: (@MainActor (UUID) -> Void)?
    @ObservationIgnored var lastStartAboveFloor: ContinuousClock.Instant?
    @ObservationIgnored var loadReader: any MacLoadReading = LiveMacLoadReader()
    @ObservationIgnored var admissionLoop: Task<Void, Never>?
    @ObservationIgnored private let queueKey = "Yardlet.sessionTools.queued"

    func isQueued(_ id: UUID) -> Bool {
        queue.contains { $0.id == id }
    }

    func enqueue(_ start: QueuedStart) {
        queue.append(start)
        persistQueue()
    }

    @discardableResult
    func dequeue(_ id: UUID) -> QueuedStart? {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = queue.remove(at: index)
        persistQueue()
        taskMayHaveSettled?(id)
        return removed
    }

    func appendMessage(_ text: String, toQueued id: UUID) -> Bool {
        guard let index = queue.firstIndex(where: { $0.id == id }), queue[index].firstMessage != nil else { return false }
        queue[index].laterMessages.append(text)
        persistQueue()
        return true
    }

    struct KeptQueuedChild: Equatable {
        let id: UUID
        let callerID: UUID
        let hostTaskID: UUID?
        let firstMessage: String
        let laterMessages: [String]
    }

    func keptQueuedChildren() -> [KeptQueuedChild] {
        (defaults.array(forKey: queueKey) as? [[String: Any]] ?? []).compactMap { item in
            guard let id = (item["id"] as? String).flatMap(UUID.init(uuidString:)),
                  let caller = (item["caller"] as? String).flatMap(UUID.init(uuidString:)),
                  let first = item["first"] as? String else { return nil }
            return KeptQueuedChild(id: id, callerID: caller, hostTaskID: (item["host"] as? String).flatMap(UUID.init(uuidString:)),
                                   firstMessage: first, laterMessages: item["later"] as? [String] ?? [])
        }
    }

    private func persistQueue() {
        let kept: [[String: Any]] = queue.compactMap { start in
            guard let first = start.firstMessage else { return nil }
            var item: [String: Any] = ["id": start.id.uuidString, "caller": start.callerID.uuidString, "first": first,
                                       "later": start.laterMessages]
            if let host = start.hostTaskID { item["host"] = host.uuidString }
            return item
        }
        if kept.isEmpty { defaults.removeObject(forKey: queueKey) } else { defaults.set(kept, forKey: queueKey) }
    }

    func noteMadeTask(_ taskID: UUID) {
        var stored = defaults.dictionary(forKey: madeTasksKey) ?? [:]
        stored[taskID.uuidString] = true
        defaults.set(stored, forKey: madeTasksKey)
    }

    func madeTask(_ taskID: UUID) -> Bool {
        defaults.dictionary(forKey: madeTasksKey)?[taskID.uuidString] != nil
    }

    private func keptRunFile(_ id: UUID, hostTaskID: UUID) -> URL? {
        runDirectory?.appending(path: hostTaskID.uuidString.lowercased(), directoryHint: .isDirectory)
            .appending(path: "\(id.uuidString.lowercased()).json")
    }

    func keptRun(_ id: UUID, hostTaskID: UUID) -> KeptAgentRun? {
        guard let url = keptRunFile(id, hostTaskID: hostTaskID) else { return nil }
        if pendingRunWrites[url] != nil { keptRunWriter.flush() }
        return Self.keptRun(in: url)
    }

    func readKeptRun(_ id: UUID, hostTaskID: UUID) async -> KeptAgentRun? {
        guard let url = keptRunFile(id, hostTaskID: hostTaskID) else { return nil }
        if pendingRunWrites[url] != nil { await keptRunWriter.flushed() }
        return await Task.detached(priority: .userInitiated) { Self.keptRun(in: url) }.value
    }

    private nonisolated static func keptRun(in url: URL) -> KeptAgentRun? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(KeptAgentRun.self, from: data)
    }

    func forget(_ taskID: UUID) {
        var stored = defaults.dictionary(forKey: madeTasksKey) ?? [:]
        if stored.removeValue(forKey: taskID.uuidString) != nil { defaults.set(stored, forKey: madeTasksKey) }
        clearPendingTurnReport(for: taskID)
        cancelPendingTurnReports(forCaller: taskID)
        forgetReplies(to: taskID)
        clearDeliveredTurn(for: taskID)
        stops[taskID] = nil
        pendingAgentRunDeliveries.removeValue(forKey: taskID)
        dequeue(taskID)
        keepRunning { $0.hostTaskID != taskID }
        for run in runs(hostedBy: taskID) {
            dequeue(run.id)
            runs[run.id] = nil
        }
        if let folder = runDirectory?.appending(path: taskID.uuidString.lowercased(), directoryHint: .isDirectory) {
            keptRunWriter.flush()
            keptRunWriter.giveUp(in: folder)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    func keep(_ run: AgentRun, codexTurns: [KeptCodexTurn]? = nil) {
        guard !run.hasLetGoOfTranscript, let file = keptRunFile(run.id, hostTaskID: run.hostTaskID) else { return }
        let record = KeptAgentRun(id: run.id, callerID: run.callerID, harness: run.harness.rawValue,
                                  model: run.model, prompt: run.prompt, workspacePath: run.workspaceURL.path(percentEncoded: false),
                                  startedAt: run.startedAt, state: run.state.word, answer: run.answer,
                                  entries: run.entries, codexTurns: codexTurns)
        let writeID = UUID()
        pendingRunWrites[file] = writeID
        run.keptWrite = writeID
        run.isKept = false
        keptRunWriter.write(file, done: { [weak self, weak run] saved in
            if self?.pendingRunWrites[file] == writeID { self?.pendingRunWrites[file] = nil }
            guard saved, let run, run.keptWrite == writeID else { return }
            run.isKept = true
            self?.letGo(of: run)
            if run.leavesOnceKept { self?.runs[run.id] = nil }
        }) { [codexState = run.codexState, keepsWork = letsGoOfFinishedRuns] in
            var snapshot = record
            if let codexState {
                snapshot.entries = CodexTranscriptSnapshotProjection.entries(from: codexState)
                if keepsWork { snapshot.codexTurns = codexState.thread?.turns.map(KeptCodexTurn.init) }
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try StateFile.write(encoder.encode(snapshot), to: file, isPrivate: true)
        }
    }

    func letGoOfRuns(hostedBy taskID: UUID) {
        for run in runs(hostedBy: taskID) where run.state.isFinished {
            if run.isKept { runs[run.id] = nil } else { run.leavesOnceKept = true }
        }
    }

    func letGo(of run: AgentRun) {
        guard letsGoOfFinishedRuns, run.isKept, run.state.isFinished, !run.isIdle, !run.hasLetGoOfTranscript else { return }
        run.letGoOfTranscript()
    }

    private nonisolated static let antigravityConversationsName = "antigravity-conversations.json"

    func noteAntigravityConversation(_ conversationID: String, of run: AgentRun) {
        guard let runDirectory else { return }
        let file = runDirectory.appending(path: run.hostTaskID.uuidString.lowercased(), directoryHint: .isDirectory)
            .appending(path: Self.antigravityConversationsName)
        var folders = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
            ?? [:]
        folders[conversationID.lowercased()] = run.workspaceURL.path(percentEncoded: false)
        try? StateFile.write(JSONEncoder().encode(folders), to: file, isPrivate: true)
    }

    nonisolated static func antigravityConversationFolders(in runDirectory: URL) -> [String: URL] {
        let hosts = (try? FileManager.default.contentsOfDirectory(at: runDirectory, includingPropertiesForKeys: nil)) ?? []
        var folders: [String: URL] = [:]
        for host in hosts {
            guard let data = try? Data(contentsOf: host.appending(path: antigravityConversationsName)),
                  let noted = try? JSONDecoder().decode([String: String].self, from: data) else { continue }
            for (id, path) in noted where PathRules.current.isAbsolute(path) {
                folders[id] = URL(filePath: path, directoryHint: .isDirectory)
            }
        }
        return folders
    }
}

extension SessionToolCenter {
    struct InterruptedRun: Codable, Equatable {
        var id: UUID
        var hostTaskID: UUID
        var interruptedAt: Date
        var tellsCaller: Bool
    }

    private static let interruptedKey = "Yardlet.sessionTools.interrupted"
    private static let runningKey = "Yardlet.sessionTools.running"

    func noteRunning(_ run: AgentRun, now: Date = Date()) {
        guard !run.isEvaluationJudge, !run.state.isFinished else { return }
        let noted = InterruptedRun(id: run.id, hostTaskID: run.hostTaskID, interruptedAt: now, tellsCaller: run.notifiesCaller)
        saveNotes(notes(Self.runningKey).filter { $0.id != run.id } + [noted], under: Self.runningKey)
        keep(run)
    }

    func noteEnded(_ id: UUID) {
        keepRunning { $0.id != id }
    }

    private func keepRunning(where stays: (InterruptedRun) -> Bool) {
        let running = notes(Self.runningKey)
        let left = running.filter(stays)
        if left.count != running.count { saveNotes(left, under: Self.runningKey) }
    }

    private func notes(_ key: String) -> [InterruptedRun] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([InterruptedRun].self, from: data)) ?? []
    }

    private func saveNotes(_ runs: [InterruptedRun], under key: String) {
        guard !runs.isEmpty, let data = try? JSONEncoder().encode(runs) else { return defaults.removeObject(forKey: key) }
        defaults.set(data, forKey: key)
    }

    func noteInterrupted(_ runs: [InterruptedRun]) {
        guard !runs.isEmpty else { return }
        let known = Set(runs.map(\.id))
        saveNotes(notes(Self.interruptedKey).filter { !known.contains($0.id) } + runs, under: Self.interruptedKey)
    }

    func forgetInterrupted(_ id: UUID) {
        saveNotes(notes(Self.interruptedKey).filter { $0.id != id }, under: Self.interruptedKey)
    }

    func takeInterrupted() -> [InterruptedRun] {
        defer {
            defaults.removeObject(forKey: Self.interruptedKey)
            defaults.removeObject(forKey: Self.runningKey)
        }
        let quit = notes(Self.interruptedKey)
        let known = Set(quit.map(\.id))
        return quit + notes(Self.runningKey).filter { !known.contains($0.id) }
    }
}

struct KeptAgentRun: Codable, Equatable {
    static let cutOffStates = Set([AgentRun.State.queued, .starting, .running, .waitingForApproval, .interrupted].map(\.word))

    var wasCutOff: Bool { Self.cutOffStates.contains(state) }

    var id: UUID
    var callerID: UUID
    var harness: String
    var model: String?
    var prompt: String
    var workspacePath: String
    var startedAt: Date
    var state: String
    var answer: String?
    var entries: [TranscriptEntry]
    var codexTurns: [KeptCodexTurn]?
}

extension [TranscriptEntry] {
    func permissionState(of requestID: String) -> TranscriptPermissionState? {
        for entry in reversed() {
            if case let .permission(request, state) = entry.content, request.id == requestID { return state }
        }
        return nil
    }
}

extension ConversationPresentation {
    mutating func appendHeldRequests(_ requests: [ConversationRequest]) {
        guard !requests.isEmpty, let last = turns.indices.last else { return }
        let known = Set(turns[last].requests.map(\.id))
        let added = requests.filter { !known.contains($0.id) }
        let calls = Set(added.compactMap(\.toolCallID))
        let ids = Set(added.map(\.id))
        turns[last].work.removeAll { item in
            if case let .request(request) = item.kind { return ids.contains(request.id) }
            guard !calls.isEmpty, case let .transcript(entry) = item.source,
                  case let .activity(activity, _) = entry.content else { return false }
            return calls.contains(activity.id)
        }
        turns[last].requests += added
        pendingRequestIDs.formUnion(added.map(\.id))
    }
}
