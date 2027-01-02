import Foundation
import Observation
import YardletRemote

public struct MobileQueuedMessage: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable {
        case waiting
        case unsure
        case failed
    }

    public var id: String
    public var taskID: String
    public var text: String
    public var followUp: RemoteFollowUpMode?
    public var writtenAt: Date
    public var tried: Bool
    public var state: State
    public var failure: RemoteError?

    public init(id: String, taskID: String, text: String, followUp: RemoteFollowUpMode? = nil, writtenAt: Date,
                tried: Bool = false, state: State = .waiting, failure: RemoteError? = nil) {
        self.id = id
        self.taskID = taskID
        self.text = text
        self.followUp = followUp
        self.writtenAt = writtenAt
        self.tried = tried
        self.state = state
        self.failure = failure
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        taskID = try container.decode(String.self, forKey: .taskID)
        text = try container.decode(String.self, forKey: .text)
        followUp = try? container.decodeIfPresent(RemoteFollowUpMode.self, forKey: .followUp)
        writtenAt = try container.decode(Date.self, forKey: .writtenAt)
        tried = (try? container.decodeIfPresent(Bool.self, forKey: .tried)) ?? false
        state = (try? container.decodeIfPresent(State.self, forKey: .state)) ?? .unsure
        failure = try? container.decodeIfPresent(RemoteError.self, forKey: .failure)
        if state == .failed, failure == nil { failure = RemoteError(.internal) }
    }

    public var request: RemoteRequest {
        .sendMessage(taskID: taskID, text: text, followUp: followUp, clientMessageID: id)
    }
}

public enum MobileOutboxPhase: Equatable, Sendable {
    case waiting
    case sending
    case stale
    case unsure
    case failed
}

public struct MobileOutboxRow: Equatable, Identifiable, Sendable {
    public var message: MobileQueuedMessage
    public var phase: MobileOutboxPhase
    public var editable: Bool
    public var id: String { message.id }
}

public enum MobileOutboxSendOutcome: Equatable, Sendable {
    case sent
    case notSent
    case unknown
    case refused(RemoteError)
}

public enum MobileOutboxFirstOutcome: Equatable, Sendable {
    case sent
    case queued
    case refused(RemoteError)
}

public struct MobileOutboxSubmission: Equatable, Sendable {
    public var id: String?
    public var outcome: MobileOutboxFirstOutcome

    public init(id: String?, outcome: MobileOutboxFirstOutcome) {
        self.id = id
        self.outcome = outcome
    }
}

public struct MobileOutboxConnection: Equatable, Sendable {
    public var id: AnyHashableSendable
    public var resendsSafely: Bool?

    public init(id: AnyHashableSendable, resendsSafely: Bool?) {
        self.id = id
        self.resendsSafely = resendsSafely
    }
}

public struct AnyHashableSendable: Hashable, @unchecked Sendable {
    private let value: AnyHashable

    public init(_ value: some Hashable & Sendable) {
        self.value = AnyHashable(value)
    }
}

@MainActor
public protocol MobileOutboxLink: AnyObject {
    func connection(to macID: String) -> MobileOutboxConnection?
    func send(_ message: MobileQueuedMessage, on connection: MobileOutboxConnection, to macID: String) async
        -> MobileOutboxSendOutcome
    func mayRepeat(_ message: MobileQueuedMessage, to macID: String) async -> Bool
}

public extension MobileOutboxLink {
    func mayRepeat(_ message: MobileQueuedMessage, to macID: String) async -> Bool { true }
}

@MainActor
public protocol MobileOutboxStoring: AnyObject {
    func load(macID: String) -> [MobileQueuedMessage]
    func save(_ messages: [MobileQueuedMessage], macID: String)
    func clear(macID: String)
    func keepOnly(_ macIDs: Set<String>)
}

public enum MobileOutboxRules {
    public static let staleAfter: TimeInterval = 12 * 60 * 60
    public static let retryAfter: Duration = .seconds(15)
    public static let rateLimitWait: Duration = .seconds(3)

    public static func isStale(_ message: MobileQueuedMessage, now: Date) -> Bool {
        now.timeIntervalSince(message.writtenAt) >= staleAfter
    }

    public static func phase(of message: MobileQueuedMessage, sendingID: String?, now: Date) -> MobileOutboxPhase {
        switch message.state {
        case .failed: return .failed
        case .unsure: return .unsure
        case .waiting:
            if message.id == sendingID { return .sending }
            if isStale(message, now: now) { return .stale }
            return message.tried ? .sending : .waiting
        }
    }

    public static func isEditable(_ message: MobileQueuedMessage, sendingID: String?) -> Bool {
        message.id != sendingID && !(message.tried && message.state == .waiting)
    }

    public static func markingUnsure(_ messages: [MobileQueuedMessage]) -> [MobileQueuedMessage] {
        messages.map { $0.state == .waiting && $0.tried ? with($0) { $0.state = .unsure } : $0 }
    }

    public static func markingUnsure(_ messages: [MobileQueuedMessage], id: String) -> [MobileQueuedMessage] {
        messages.map { $0.id == id && $0.state == .waiting ? with($0) { $0.state = .unsure } : $0 }
    }

    public static func next(in messages: [MobileQueuedMessage], safe: Bool, now: Date,
                            isHeld: (String) -> Bool) -> MobileQueuedMessage? {
        var blocked = Set<String>()
        for message in messages where !blocked.contains(message.taskID) {
            let ready = message.state == .waiting && !isStale(message, now: now) && !isHeld(message.id)
                && (!message.tried || safe)
            if ready { return message }
            blocked.insert(message.taskID)
        }
        return nil
    }

    public static func waitsBehindStuck(_ id: String, in messages: [MobileQueuedMessage], now: Date) -> Bool {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return false }
        let taskID = messages[index].taskID
        return messages[..<index].contains { $0.taskID == taskID && ($0.state != .waiting || isStale($0, now: now)) }
    }

    public static func settled(_ messages: [MobileQueuedMessage], id: String, outcome: MobileOutboxSendOutcome,
                               safe: Bool) -> [MobileQueuedMessage] {
        switch outcome {
        case .sent:
            return messages.filter { $0.id != id }
        case .notSent:
            return messages
        case .unknown:
            return messages.map { message in
                guard message.id == id else { return message }
                return with(message) {
                    $0.tried = true
                    $0.state = safe ? .waiting : .unsure
                }
            }
        case let .refused(error):
            if error.code == .rateLimited { return messages }
            return messages.map { message in
                guard message.id == id else { return message }
                return with(message) {
                    $0.state = .failed
                    $0.failure = error
                }
            }
        }
    }

    public static func outcome(of response: RemoteResponse, connectionEnded: Bool, wentOut: Bool)
        -> MobileOutboxSendOutcome {
        if response.ok { return .sent }
        if connectionEnded { return wentOut ? .unknown : .notSent }
        return .refused(response.error ?? RemoteError(.internal))
    }

    private static func with(_ message: MobileQueuedMessage,
                             _ change: (inout MobileQueuedMessage) -> Void) -> MobileQueuedMessage {
        var copy = message
        change(&copy)
        return copy
    }
}

@MainActor
@Observable
public final class MobileOutbox {
    public private(set) var macID: String?
    public private(set) var messages: [MobileQueuedMessage] = []
    public private(set) var clock: Date
    private var sending: (macID: String, id: String)?

    public var sendingID: String? {
        guard let sending, sending.macID == macID else { return nil }
        return sending.id
    }

    @ObservationIgnored private let store: MobileOutboxStoring?
    @ObservationIgnored private weak var link: MobileOutboxLink?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let newID: () -> String
    @ObservationIgnored private var held: [String: AnyHashableSendable] = [:]
    @ObservationIgnored private var firstOutcomes: [String: CheckedContinuation<MobileOutboxFirstOutcome, Never>] = [:]
    @ObservationIgnored private var tries: [String: CheckedContinuation<MobileOutboxFirstOutcome, Never>] = [:]
    @ObservationIgnored private var draining = false
    @ObservationIgnored private var drainAgain = false
    @ObservationIgnored private var staleTimer: Task<Void, Never>?

    public init(store: MobileOutboxStoring?, link: MobileOutboxLink?, now: @escaping () -> Date = Date.init,
                newID: @escaping () -> String = { UUID().uuidString }) {
        self.store = store
        self.link = link
        self.now = now
        self.newID = newID
        clock = now()
    }

    public func setLink(_ link: MobileOutboxLink?) {
        self.link = link
    }

    public func rows(for taskID: String) -> [MobileOutboxRow] {
        _ = clock
        let at = now()
        return messages.filter { $0.taskID == taskID }.map {
            MobileOutboxRow(message: $0, phase: MobileOutboxRules.phase(of: $0, sendingID: sendingID, now: at),
                            editable: MobileOutboxRules.isEditable($0, sendingID: sendingID))
        }
    }

    public func switchMac(_ id: String?) {
        guard id != macID else { return kick() }
        macID = id
        forgetInFlight()
        messages = id.flatMap { store?.load(macID: $0) } ?? []
        scheduleStaleCheck()
        kick()
    }

    public func forgetMac(_ id: String) {
        if macID == id {
            macID = nil
            messages = []
            forgetInFlight()
            staleTimer?.cancel()
            staleTimer = nil
        }
        store?.clear(macID: id)
    }

    public func keepOnly(_ macIDs: Set<String>) {
        if let macID, !macIDs.contains(macID) {
            self.macID = nil
            messages = []
            forgetInFlight()
            staleTimer?.cancel()
            staleTimer = nil
        }
        store?.keepOnly(macIDs)
    }

    @discardableResult
    public func enqueue(macID: String, taskID: String, text: String,
                        followUp: RemoteFollowUpMode? = nil) -> String? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return nil }
        let message = MobileQueuedMessage(id: newID(), taskID: taskID, text: words, followUp: followUp, writtenAt: now())
        change(macID, creating: true) { $0 + [message] }
        kick()
        return message.id
    }

    public func submit(macID: String, taskID: String, text: String,
                       followUp: RemoteFollowUpMode? = nil, untilTried: Bool = false) async -> MobileOutboxSubmission {
        guard let id = enqueue(macID: macID, taskID: taskID, text: text, followUp: followUp) else {
            return MobileOutboxSubmission(id: nil, outcome: .refused(RemoteError(.emptyMessage)))
        }
        guard macID == self.macID, messages.contains(where: { $0.id == id }) else {
            return MobileOutboxSubmission(id: id, outcome: .queued)
        }
        if untilTried { return MobileOutboxSubmission(id: id, outcome: await firstTry(of: id)) }
        let outcome = await withCheckedContinuation { continuation in
            if let earlier = firstOutcomes.updateValue(continuation, forKey: id) { earlier.resume(returning: .queued) }
            kick()
        }
        return MobileOutboxSubmission(id: id, outcome: outcome)
    }

    public func cancel(_ id: String) {
        held[id] = nil
        change(macID) { $0.filter { $0.id != id } }
        resolve(id, .queued)
        settleTry(id, .queued)
        kick()
    }

    @discardableResult
    public func edit(_ id: String, text: String) -> Bool {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty,
              let message = messages.first(where: { $0.id == id }),
              MobileOutboxRules.isEditable(message, sendingID: sendingID) else { return false }
        let replacement = MobileQueuedMessage(id: newID(), taskID: message.taskID, text: words,
                                              followUp: message.followUp, writtenAt: now())
        held[id] = nil
        change(macID) { list in list.map { $0.id == id ? replacement : $0 } }
        resolve(id, .queued)
        settleTry(id, .queued)
        kick()
        return true
    }

    public func sendNow(_ id: String) {
        guard id != sendingID else { return }
        held[id] = nil
        let at = now()
        change(macID) { list in
            list.map { message in
                guard message.id == id else { return message }
                var copy = message
                copy.tried = message.tried && message.state == .waiting
                copy.state = .waiting
                copy.failure = nil
                copy.writtenAt = at
                return copy
            }
        }
        kick()
    }

    public func kick() {
        clock = now()
        scheduleStaleCheck()
        if draining {
            drainAgain = true
            return
        }
        draining = true
        Task { await drain() }
    }

    private struct Pick {
        let macID: String
        let connection: MobileOutboxConnection
        let message: MobileQueuedMessage
        let safe: Bool
    }

    private func drain() async {
        defer { draining = false }
        repeat {
            drainAgain = false
            while let pick = pick() {
                sending = (pick.macID, pick.message.id)
                if pick.message.tried, await link?.mayRepeat(pick.message, to: pick.macID) != true {
                    sending = nil
                    if !leaveUnsure(pick) { break }
                    continue
                }
                let outcome = await link?.send(pick.message, on: pick.connection, to: pick.macID) ?? .notSent
                sending = nil
                if !settle(pick, outcome) { break }
            }
        } while drainAgain
        for message in messages { resolve(message.id, .queued) }
        let at = now()
        for id in Array(tries.keys) where MobileOutboxRules.waitsBehindStuck(id, in: messages, now: at) {
            settleTry(id, .queued)
        }
    }

    private func pick() -> Pick? {
        guard let macID, let connection = link?.connection(to: macID), let safe = connection.resendsSafely else {
            return nil
        }
        if !safe {
            let marked = MobileOutboxRules.markingUnsure(messages)
            if marked != messages {
                let unsure = messages.filter { $0.state == .waiting && $0.tried }.map(\.id)
                change(macID) { _ in marked }
                for id in unsure { resolve(id, .queued) }
            }
        }
        let at = now()
        guard let message = MobileOutboxRules.next(in: messages, safe: safe, now: at,
                                                   isHeld: { held[$0] == connection.id }) else { return nil }
        return Pick(macID: macID, connection: connection, message: message, safe: safe)
    }

    private func leaveUnsure(_ pick: Pick) -> Bool {
        let id = pick.message.id
        change(pick.macID) { MobileOutboxRules.markingUnsure($0, id: id) }
        resolve(id, .queued)
        settleTry(id, .queued)
        return macID == pick.macID
    }

    private func settle(_ pick: Pick, _ outcome: MobileOutboxSendOutcome) -> Bool {
        let id = pick.message.id
        change(pick.macID) { MobileOutboxRules.settled($0, id: id, outcome: outcome, safe: pick.safe) }
        let current = macID == pick.macID
        switch outcome {
        case .sent:
            resolve(id, .sent)
            settleTry(id, .sent)
        case .notSent:
            resolve(id, .queued)
            guard current, link?.connection(to: pick.macID)?.id == pick.connection.id else { return false }
            hold(id, on: pick.connection.id, for: MobileOutboxRules.retryAfter)
        case .unknown:
            resolve(id, .queued)
            settleTry(id, .queued)
            if pick.safe, current { hold(id, on: pick.connection.id, for: MobileOutboxRules.retryAfter) }
        case let .refused(error):
            if error.code == .rateLimited {
                resolve(id, .queued)
                if current { hold(id, on: pick.connection.id, for: MobileOutboxRules.rateLimitWait) }
            } else {
                resolve(id, .refused(error))
                settleTry(id, .refused(error))
            }
        }
        return current
    }

    private func hold(_ id: String, on connection: AnyHashableSendable, for wait: Duration) {
        held[id] = connection
        Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard let self, held[id] == connection else { return }
            held[id] = nil
            kick()
        }
    }

    private func resolve(_ id: String, _ outcome: MobileOutboxFirstOutcome) {
        firstOutcomes.removeValue(forKey: id)?.resume(returning: outcome)
    }

    private func firstTry(of id: String) async -> MobileOutboxFirstOutcome {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(returning: .queued) }
                if let earlier = tries.updateValue(continuation, forKey: id) { earlier.resume(returning: .queued) }
                kick()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.settleTry(id, .queued) }
        }
    }

    private func settleTry(_ id: String, _ outcome: MobileOutboxFirstOutcome) {
        tries.removeValue(forKey: id)?.resume(returning: outcome)
    }

    private func forgetInFlight() {
        held = [:]
        let waiting = Array(firstOutcomes.values) + Array(tries.values)
        firstOutcomes = [:]
        tries = [:]
        for continuation in waiting { continuation.resume(returning: .queued) }
    }

    private func change(_ mac: String?, creating: Bool = false,
                        _ transform: ([MobileQueuedMessage]) -> [MobileQueuedMessage]) {
        guard let mac else { return }
        if mac == macID {
            let next = transform(messages)
            guard next != messages else { return }
            messages = next
            store?.save(next, macID: mac)
        } else if let store {
            let stored = store.load(macID: mac)
            guard creating || !stored.isEmpty else { return }
            let next = transform(stored)
            if next != stored { store.save(next, macID: mac) }
        }
        scheduleStaleCheck()
    }

    private func scheduleStaleCheck() {
        staleTimer?.cancel()
        let at = now()
        let soonest = messages.filter { $0.state == .waiting && !MobileOutboxRules.isStale($0, now: at) }
            .map { $0.writtenAt.addingTimeInterval(MobileOutboxRules.staleAfter) }.min()
        guard let soonest else { return }
        let wait = max(1, soonest.timeIntervalSince(at))
        staleTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            clock = self.now()
            scheduleStaleCheck()
        }
    }
}
