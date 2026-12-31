import Foundation
@testable import NativeHarnessClient

final class FakeBotRunner: BotRunner, @unchecked Sendable {
    struct Sent: Equatable {
        var session: BotRunnerSession
        var text: String
    }

    private let lock = NSLock()
    private let profiles: [String: BotAgentProfile]
    private var counter = 0
    private var open: Set<BotRunnerSession> = []
    private var wiped: Set<String> = []
    private var queuedResults: [String: [BotTurnResult]] = [:]
    private var queuedIdle: [BotRunnerSession: [BotRunnerEvent]] = [:]
    private var gates: [CheckedContinuation<Void, Never>] = []
    private var gated = false
    private var pausePoint: String?
    private var pauseGate: CheckedContinuation<Void, Never>?
    private(set) var launches: [BotRunnerLaunch] = []
    private(set) var resumes: [BotRunnerSession] = []
    private(set) var stopped: [BotRunnerSession] = []
    private(set) var sent: [Sent] = []
    private(set) var launchBySession: [String: BotRunnerLaunch] = [:]
    var failStarts: Set<String> = []
    var duringTurn: (@Sendable (String) async -> Void)?
    var answer: (@Sendable (BotRunnerLaunch?, String) -> BotTurnResult?)?

    init(_ profiles: [String: BotAgentProfile]) {
        self.profiles = profiles
    }

    static func profile(vendor: String = "vendor", separate: Bool = true, compaction: Bool = true, memory: Bool = true,
                        connectors: Bool = true, block: Bool = true,
                        unattended: Bool = false) -> BotAgentProfile {
        BotAgentProfile(vendor: vendor, capabilities: HarnessBotCapabilities(
            separateInstructions: separate, detectsCompaction: compaction, turnsOffMemoryPerSession: memory,
            turnsOffConnectors: connectors, blocksShellAndWebExfiltration: block,
            unattendedRunsConfirmed: unattended))
    }

    func profile(for harnessID: String) -> BotAgentProfile? { profiles[harnessID] }

    func start(_ launch: BotRunnerLaunch) async throws -> BotRunnerSession {
        await pauseIfAsked("start")
        return try lock.withLock {
            launches.append(launch)
            if failStarts.contains(launch.harnessID) { throw BotRunnerError.startFailed("refused") }
            counter += 1
            let session = BotRunnerSession(harnessID: launch.harnessID, accountID: launch.accountID,
                                           sessionID: "\(launch.harnessID)-\(counter)")
            open.insert(session)
            launchBySession[session.sessionID] = launch
            return session
        }
    }

    func resume(_ session: BotRunnerSession, launch: BotRunnerLaunch) async throws {
        await pauseIfAsked("resume")
        try lock.withLock {
            launches.append(launch)
            resumes.append(session)
            if wiped.contains(session.sessionID) { throw BotRunnerError.sessionUnavailable("history is gone") }
            open.insert(session)
            launchBySession[session.sessionID] = launch
        }
    }

    func send(_ text: String, in session: BotRunnerSession) async -> BotTurnResult {
        let waits = lock.withLock { () -> Bool in
            sent.append(Sent(session: session, text: text))
            return gated
        }
        if waits { await withCheckedContinuation { continuation in lock.withLock { gates.append(continuation) } } }
        if let duringTurn = lock.withLock({ self.duringTurn }) { await duringTurn(text) }
        return lock.withLock {
            guard open.contains(session) else {
                return BotTurnResult(outcome: .failed("closed"), reply: "", events: [.sessionUnavailable])
            }
            if let answer, let result = answer(launchBySession[session.sessionID], text) { return result }
            if var results = queuedResults[session.harnessID], !results.isEmpty {
                let next = results.removeFirst()
                queuedResults[session.harnessID] = results
                return next
            }
            return BotTurnResult(outcome: .completed, reply: "ok")
        }
    }

    func stop(_ session: BotRunnerSession) async {
        await pauseIfAsked("stop")
        lock.withLock {
            stopped.append(session)
            open.remove(session)
        }
    }

    func pendingEvents(in session: BotRunnerSession) async -> [BotRunnerEvent] {
        await pauseIfAsked("pending")
        return lock.withLock {
            guard open.contains(session) else { return [.disconnected] }
            return queuedIdle.removeValue(forKey: session) ?? []
        }
    }

    func pause(at point: String) { lock.withLock { pausePoint = point } }

    func isPaused() -> Bool { lock.withLock { pauseGate != nil } }

    func resumePaused() {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { pauseGate = nil }
            return pauseGate
        }
        waiting?.resume()
    }

    private func pauseIfAsked(_ point: String) async {
        let pauses = lock.withLock { () -> Bool in
            guard pausePoint == point else { return false }
            pausePoint = nil
            return true
        }
        guard pauses else { return }
        await withCheckedContinuation { continuation in lock.withLock { pauseGate = continuation } }
    }

    func queue(_ result: BotTurnResult, on harnessID: String) {
        lock.withLock { queuedResults[harnessID, default: []].append(result) }
    }

    func queueIdle(_ event: BotRunnerEvent, in session: BotRunnerSession) {
        lock.withLock { queuedIdle[session, default: []].append(event) }
    }

    func wipe(_ sessionID: String) {
        lock.withLock {
            wiped.insert(sessionID)
            open = open.filter { $0.sessionID != sessionID }
        }
    }

    func holdSends() { lock.withLock { gated = true } }

    func isWaitingAtGate() -> Bool { lock.withLock { !gates.isEmpty } }

    func releaseSends() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            gated = false
            defer { gates = [] }
            return gates
        }
        waiting.forEach { $0.resume() }
    }
}
