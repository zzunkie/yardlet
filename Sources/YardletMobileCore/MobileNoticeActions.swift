import Foundation
import YardletRemote

public enum MobileNoticeActionKind: String, CaseIterable, Sendable {
    case allowOnce
    case deny
    case reply
}

public struct MobileNoticeAction: Equatable, Sendable {
    public var kind: MobileNoticeActionKind
    public var opensApp: Bool
    public var requiresUnlock: Bool

    public init(kind: MobileNoticeActionKind, opensApp: Bool, requiresUnlock: Bool = true) {
        self.kind = kind
        self.opensApp = opensApp
        self.requiresUnlock = requiresUnlock
    }
}

public enum MobileNoticeActions {
    public static func actions(approvalRequest: Bool, turnEnded: Bool, answers: Bool,
                               appLock: Bool) -> [MobileNoticeAction] {
        var actions: [MobileNoticeAction] = []
        if approvalRequest { actions.append(MobileNoticeAction(kind: .allowOnce, opensApp: true)) }
        guard answers else { return actions }
        if approvalRequest { actions.append(MobileNoticeAction(kind: .deny, opensApp: appLock)) }
        if approvalRequest || turnEnded { actions.append(MobileNoticeAction(kind: .reply, opensApp: appLock)) }
        return actions
    }
}

public enum MobileNoticeActionResult: Equatable, Sendable {
    case done
    case queued
    case refused(RemoteError)
    case unlock(String)
    case openCard
    case ignored
}

public enum MobileNoticeDenyOutcome: Equatable, Sendable {
    case ok
    case notConnected
    case failed(RemoteError)
}

@MainActor
public protocol MobileNoticeActionPort: AnyObject {
    var appLockOn: Bool { get }
    var selectedMacID: String? { get }
    func isPaired(_ macID: String) -> Bool
    func hold(_ macID: String) -> () -> Void
    func submitReply(macID: String, taskID: String, text: String, untilTried: Bool) async -> MobileOutboxSubmission
    func awaitConnection(_ macID: String) async
    func deny(macID: String, taskID: String, requestID: String) async -> MobileNoticeDenyOutcome
}

@MainActor
public final class MobileNoticeActionHandler {
    public static let budget: Duration = .seconds(15)
    static let retryPause: Duration = .milliseconds(250)

    private weak var port: MobileNoticeActionPort?
    private let budget: Duration

    public init(port: MobileNoticeActionPort, budget: Duration = MobileNoticeActionHandler.budget) {
        self.port = port
        self.budget = budget
    }

    public func reply(macID: String, taskID: String, text: String) async -> MobileNoticeActionResult {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return .ignored }
        guard let port, port.isPaired(macID) else { return .done }
        if port.appLockOn { return .unlock(words) }
        guard port.selectedMacID == macID else {
            return Self.result(of: await port.submitReply(macID: macID, taskID: taskID, text: words, untilTried: false))
        }
        let release = port.hold(macID)
        defer { release() }
        let submission = await MobileDeadline.first(within: budget) {
            await port.submitReply(macID: macID, taskID: taskID, text: words, untilTried: true)
        }
        guard port.isPaired(macID) else { return .done }
        return submission.map(Self.result) ?? .queued
    }

    public func deny(macID: String, taskID: String, requestID: String) async -> MobileNoticeActionResult {
        guard let port, port.isPaired(macID) else { return .done }
        guard !port.appLockOn, port.selectedMacID == macID else { return .openCard }
        let release = port.hold(macID)
        defer { release() }
        let outcome = await MobileDeadline.first(within: budget) { () -> MobileNoticeDenyOutcome in
            while !Task.isCancelled {
                await port.awaitConnection(macID)
                guard !Task.isCancelled else { break }
                let answer = await port.deny(macID: macID, taskID: taskID, requestID: requestID)
                if answer != .notConnected { return answer }
                try? await Task.sleep(for: Self.retryPause)
            }
            return .notConnected
        }
        guard port.isPaired(macID) else { return .done }
        switch outcome {
        case .ok?: return .done
        case let .failed(error)? where error.code == .requestNotFound: return .done
        default: return .openCard
        }
    }

    private static func result(of submission: MobileOutboxSubmission) -> MobileNoticeActionResult {
        switch submission.outcome {
        case .sent: .done
        case .queued: .queued
        case let .refused(error): .refused(error)
        }
    }
}

@MainActor
public enum MobileDeadline {
    public static func first<Value: Sendable>(within limit: Duration,
                                              _ work: @escaping @MainActor @Sendable () async -> Value) async -> Value? {
        let race = Race<Value>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                race.continuation = continuation
                guard !Task.isCancelled else { return race.finish(nil) }
                race.worker = Task { @MainActor in race.finish(await work()) }
                race.timer = Task { @MainActor in
                    try? await Task.sleep(for: limit)
                    race.finish(nil)
                }
            }
        } onCancel: {
            Task { @MainActor in race.finish(nil) }
        }
    }

    @MainActor
    private final class Race<Value: Sendable> {
        var continuation: CheckedContinuation<Value?, Never>?
        var worker: Task<Void, Never>?
        var timer: Task<Void, Never>?

        func finish(_ value: Value?) {
            guard let continuation else { return }
            self.continuation = nil
            worker?.cancel()
            timer?.cancel()
            continuation.resume(returning: value)
        }
    }
}

@MainActor
public final class MobileHeldReplies {
    private let store: MobileOutboxStoring
    private let now: () -> Date
    private let newID: () -> String

    public init(store: MobileOutboxStoring, now: @escaping () -> Date = Date.init,
                newID: @escaping () -> String = { UUID().uuidString }) {
        self.store = store
        self.now = now
        self.newID = newID
    }

    @discardableResult
    public func hold(macID: String, taskID: String, text: String) -> String? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return nil }
        let reply = MobileQueuedMessage(id: newID(), taskID: taskID, text: words, writtenAt: now())
        store.save(store.load(macID: macID) + [reply], macID: macID)
        return contains(macID: macID, id: reply.id) ? reply.id : nil
    }

    public func contains(macID: String, id: String) -> Bool {
        store.load(macID: macID).contains { $0.id == id }
    }

    public func take(macID: String) -> [MobileQueuedMessage] {
        let held = store.load(macID: macID)
        if !held.isEmpty { store.clear(macID: macID) }
        return held
    }

    public func forgetMac(_ macID: String) {
        store.clear(macID: macID)
    }

    public func keepOnly(_ macIDs: Set<String>) {
        store.keepOnly(macIDs)
    }
}
