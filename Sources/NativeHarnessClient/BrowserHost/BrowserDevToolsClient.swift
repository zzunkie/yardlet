import Foundation

enum BrowserDevToolsError: LocalizedError, Equatable {
    case notSent(String)
    case protocolError(String, JSONValue)
    case timedOut(String)
    case closed

    var errorDescription: String? {
        switch self {
        case .notSent(let method): "CDP \(method) could not be sent to the browser host"
        case .protocolError(let method, let error): "CDP \(method) failed: \(error.readableText ?? "")"
        case .timedOut(let method): "CDP \(method) timed out"
        case .closed: "The browser tab closed"
        }
    }
}

struct BrowserFrameSession: Equatable, Sendable {
    let id: String
    let frameID: String
    let parent: String?
}

@MainActor
final class BrowserDevToolsClient {
    static let defaultMaxRetainedEvents = 1_000
    private static let maxEvictedNonFileFrameUpdates = 256
    static let maxEvictedFileFrameUpdates = 256
    private static let maxPendingNavigationsBeforeMainFrame = 64

    struct MainNavigation: Equatable, Sendable {
        let mark: Int
        let url: String
        let loaderID: String?
        var loaded: Bool
    }

    private let transport: (String) -> Bool
    let maxRetainedEvents: Int
    private var nextID: Int64 = 1
    private var pending: [Int64: (method: String, session: String?, continuation: CheckedContinuation<JSONValue, Error>)] = [:]
    private var eventWaiters: [(token: Int64, method: String, continuation: CheckedContinuation<JSONValue?, Never>)] = []
    private(set) var events: [(method: String, params: JSONValue)] = []
    private(set) var eventBaseOffset = 0
    var eventCount: Int { eventBaseOffset + events.count }
    private(set) var lastMainNavigation: MainNavigation?
    private(set) var lastEvictedMainNavigation: MainNavigation?
    private var activePendingNavigations: [String: (mark: Int, url: String)] = [:]
    private(set) var evictedFrameUpdates: [String: (mark: Int, fileURL: String?)] = [:]
    private var evictedFileFrameCount = 0
    private var evictedNonFileFrameCount = 0
    private(set) var evictedFileFramesOverflowMark: Int?
    private(set) var frameSessions: [BrowserFrameSession] = []
    let network = BrowserNetworkLog()
    var mainFrameID: String? {
        didSet {
            guard let mainFrameID, !activePendingNavigations.isEmpty else { return }
            if let mainPending = activePendingNavigations[mainFrameID] {
                if activePendingNavigations.count > 1 {
                    activePendingNavigations = [mainFrameID: mainPending]
                }
            } else {
                activePendingNavigations.removeAll()
            }
        }
    }
    private var attachesFrames = false
    private var isTakingScreenshot = false
    private var screenshotsWaiting: [CheckedContinuation<Void, Never>] = []
    var onTimeout: ((String) -> Void)?
    var onAnswer: ((String) -> Void)?
    private var eventObservers: [UUID: (String, JSONValue) -> Void] = [:]
    var onVaultBinding: ((JSONValue, String?) -> Void)?
    var onFrameAttached: ((String) -> Void)?

    func observeEvents(_ observer: @escaping (String, JSONValue) -> Void) -> UUID {
        let token = UUID()
        eventObservers[token] = observer
        return token
    }

    func stopObservingEvents(_ token: UUID) {
        eventObservers[token] = nil
    }

    init(maxRetainedEvents: Int = defaultMaxRetainedEvents, transport: @escaping (String) -> Bool) {
        self.maxRetainedEvents = max(1, maxRetainedEvents)
        self.transport = transport
    }

    deinit {
        if !events.isEmpty {
            Self.releaseInBackground(events)
        }
    }

    func events(since mark: Int) -> ArraySlice<(method: String, params: JSONValue)> {
        let offset = max(0, mark - eventBaseOffset)
        guard offset < events.count else { return events[events.endIndex...] }
        return events[offset...]
    }

    func send(
        _ method: String, _ params: [String: JSONValue] = [:], session: String? = nil, timeout: Duration = .seconds(30)
    ) async throws -> JSONValue {
        guard method == "Page.captureScreenshot" else { return try await ask(method, params, session: session, timeout: timeout) }
        if isTakingScreenshot { await withCheckedContinuation { screenshotsWaiting.append($0) } }
        isTakingScreenshot = true
        defer {
            if screenshotsWaiting.isEmpty { isTakingScreenshot = false } else { screenshotsWaiting.removeFirst().resume() }
        }
        return try await ask(method, params, session: session, timeout: timeout)
    }

    private func ask(_ method: String, _ params: [String: JSONValue], session: String?, timeout: Duration) async throws -> JSONValue {
        let id = nextID
        nextID += 1
        var fields: [String: JSONValue] = ["id": .integer(id), "method": .string(method), "params": .object(params)]
        if let session { fields["sessionId"] = .string(session) }
        let message = String(decoding: try JSONEncoder().encode(JSONValue.object(fields)), as: UTF8.self)
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = (method, session, continuation)
            guard transport(message) else {
                pending.removeValue(forKey: id)?.continuation.resume(throwing: BrowserDevToolsError.notSent(method))
                return
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                guard let self, let request = self.pending.removeValue(forKey: id) else { return }
                if request.session == nil { self.onTimeout?(method) }
                request.continuation.resume(throwing: BrowserDevToolsError.timedOut(method))
            }
        }
    }

    func attachFrames() async throws {
        attachesFrames = true
        _ = try await send("Target.setAutoAttach", Self.frameAutoAttach, timeout: .seconds(15))
    }

    private static let frameAutoAttach: [String: JSONValue] = [
        "autoAttach": .bool(true), "waitForDebuggerOnStart": .bool(false), "flatten": .bool(true),
        "filter": .array([.object(["type": .string("iframe"), "exclude": .bool(false)]), .object(["exclude": .bool(true)])])
    ]

    func nextEvent(_ method: String, timeout: Duration = .seconds(30)) async -> JSONValue? {
        let token = nextID
        nextID += 1
        return await withCheckedContinuation { continuation in
            eventWaiters.append((token, method, continuation))
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                guard let self, let index = self.eventWaiters.firstIndex(where: { $0.token == token }) else { return }
                self.eventWaiters.remove(at: index).continuation.resume(returning: nil)
            }
        }
    }

    func receive(_ message: String) {
        receive(.text(message))
    }

    func receive(_ message: BrowserDevToolsMessage) {
        guard let value = message.value else { return }
        if let id = value["id"]?.integerValue {
            guard let request = pending.removeValue(forKey: id) else { return }
            if request.session == nil { onAnswer?(request.method) }
            if let error = value["error"] {
                request.continuation.resume(throwing: BrowserDevToolsError.protocolError(request.method, error))
            } else {
                request.continuation.resume(returning: value["result"] ?? .null)
            }
        } else if let method = value["method"]?.stringValue {
            let params = value["params"] ?? .null
            let session = value["sessionId"]?.stringValue
            followFrameSessions(method, params, from: session)
            if method == "Runtime.bindingCalled" {
                onVaultBinding?(params, session)
                if session == nil { eventObservers.values.forEach { $0(method, params) } }
                return
            }
            guard session == nil else { return }
            if method.hasPrefix("Network.") {
                network.receive(method, params, mainFrame: mainFrameID)
                return
            }
            if method == "Page.frameNavigated" { network.receive(method, params, mainFrame: mainFrameID) }
            let mark = eventCount
            events.append((method, params))
            recordLifecycleState(method, params, mark: mark)
            trimEventsIfNeeded()
            eventObservers.values.forEach { $0(method, params) }
            let matching = eventWaiters.filter { $0.method == method }
            eventWaiters.removeAll { $0.method == method }
            matching.forEach { $0.continuation.resume(returning: params) }
        }
    }

    private func recordLifecycleState(_ method: String, _ params: JSONValue, mark: Int) {
        switch method {
        case "Page.frameNavigated":
            guard let frame = params["frame"], frame["parentId"] == nil else { return }
            let id = frame["id"]?.stringValue
            if let id { mainFrameID = id }
            lastMainNavigation = MainNavigation(
                mark: mark,
                url: frame["url"]?.stringValue ?? "",
                loaderID: frame["loaderId"]?.stringValue,
                loaded: false)
            activePendingNavigations.removeAll()
        case "Page.loadEventFired":
            lastMainNavigation?.loaded = true
        case "Page.frameStoppedLoading":
            if let id = params["frameId"]?.stringValue {
                activePendingNavigations.removeValue(forKey: id)
            }
        case "Page.frameStartedNavigating":
            guard let id = params["frameId"]?.stringValue,
                  !["sameDocument", "historySameDocument"].contains(params["navigationType"]?.stringValue) else { return }
            let url = params["url"]?.stringValue ?? ""
            if let main = mainFrameID {
                if id == main {
                    activePendingNavigations = [id: (mark: mark, url: url)]
                }
            } else {
                if activePendingNavigations[id] == nil,
                   activePendingNavigations.count >= Self.maxPendingNavigationsBeforeMainFrame,
                   let oldest = activePendingNavigations.min(by: { $0.value.mark < $1.value.mark })?.key {
                    activePendingNavigations.removeValue(forKey: oldest)
                }
                activePendingNavigations[id] = (mark: mark, url: url)
            }
        default:
            break
        }
    }

    private func trimEventsIfNeeded() {
        guard events.count > maxRetainedEvents else { return }
        let keepCount = max(1, maxRetainedEvents - maxRetainedEvents / 4)
        let dropCount = events.count - keepCount
        guard dropCount > 0 else { return }
        let old = events
        for offset in 0..<dropCount {
            recordEvictedEvent(old[offset], mark: eventBaseOffset + offset)
        }
        eventBaseOffset += dropCount
        events = Array(old[dropCount...])
        Self.releaseInBackground(old)
    }

    private func recordEvictedEvent(_ event: (method: String, params: JSONValue), mark: Int) {
        switch event.method {
        case "Page.frameNavigated":
            guard let frame = event.params["frame"] else { return }
            let url = frame["url"]?.stringValue ?? ""
            if frame["parentId"] == nil {
                let loaded = lastMainNavigation?.mark == mark ? (lastMainNavigation?.loaded ?? false) : false
                lastEvictedMainNavigation = MainNavigation(
                    mark: mark,
                    url: url,
                    loaderID: frame["loaderId"]?.stringValue,
                    loaded: loaded)
                evictedFrameUpdates.removeAll(keepingCapacity: true)
                evictedFileFrameCount = 0
                evictedNonFileFrameCount = 0
                evictedFileFramesOverflowMark = nil
            }
            guard let id = frame["id"]?.stringValue else { return }
            recordEvictedFrameUpdate(id: id, mark: mark, fileURL: BrowserURLPolicy.scheme(of: url) == "file" ? url : nil)
        case "Page.frameDetached":
            guard let id = event.params["frameId"]?.stringValue else { return }
            recordEvictedFrameUpdate(id: id, mark: mark, fileURL: nil)
        default:
            break
        }
    }

    private func recordEvictedFrameUpdate(id: String, mark: Int, fileURL: String?) {
        if let fileURL {
            if let existing = evictedFrameUpdates[id] {
                if existing.fileURL == nil {
                    guard evictedFileFrameCount < Self.maxEvictedFileFrameUpdates else {
                        evictedFileFramesOverflowMark = mark
                        return
                    }
                    evictedNonFileFrameCount -= 1
                    evictedFileFrameCount += 1
                }
                evictedFrameUpdates[id] = (mark: mark, fileURL: fileURL)
            } else {
                guard evictedFileFrameCount < Self.maxEvictedFileFrameUpdates else {
                    evictedFileFramesOverflowMark = mark
                    return
                }
                evictedFrameUpdates[id] = (mark: mark, fileURL: fileURL)
                evictedFileFrameCount += 1
            }
            return
        }

        if let existing = evictedFrameUpdates[id] {
            if existing.fileURL != nil {
                evictedFileFrameCount -= 1
                evictedNonFileFrameCount += 1
            }
            evictedFrameUpdates[id] = (mark: mark, fileURL: nil)
        } else {
            evictedFrameUpdates[id] = (mark: mark, fileURL: nil)
            evictedNonFileFrameCount += 1
        }
        pruneEvictedNonFileFrameUpdatesIfNeeded()
    }

    private func pruneEvictedNonFileFrameUpdatesIfNeeded() {
        guard evictedNonFileFrameCount > Self.maxEvictedNonFileFrameUpdates else { return }
        let overflow = evictedNonFileFrameCount - Self.maxEvictedNonFileFrameUpdates
        let oldestTombstones = evictedFrameUpdates
            .filter { $0.value.fileURL == nil }
            .sorted { $0.value.mark < $1.value.mark }
        for (id, _) in oldestTombstones.prefix(overflow) {
            evictedFrameUpdates.removeValue(forKey: id)
            evictedNonFileFrameCount -= 1
        }
    }

    private nonisolated static func releaseInBackground(_ stale: [(method: String, params: JSONValue)]) {
        guard !stale.isEmpty else { return }
        Task.detached(priority: .utility) {
            withExtendedLifetime(stale) {}
        }
    }

    private func followFrameSessions(_ method: String, _ params: JSONValue, from parent: String?) {
        switch method {
        case "Target.attachedToTarget":
            guard let id = params["sessionId"]?.stringValue, params["targetInfo"]?["type"]?.stringValue == "iframe",
                  let frame = params["targetInfo"]?["targetId"]?.stringValue else { return }
            frameSessions.removeAll { $0.id == id }
            frameSessions.append(BrowserFrameSession(id: id, frameID: frame, parent: parent))
            if attachesFrames {
                Task { [weak self] in _ = try? await self?.send("Target.setAutoAttach", Self.frameAutoAttach, session: id) }
            }
            onFrameAttached?(id)
        case "Target.detachedFromTarget":
            guard let id = params["sessionId"]?.stringValue else { return }
            var gone: Set<String> = [id]
            while let next = frameSessions.first(where: { $0.parent.map(gone.contains) == true && !gone.contains($0.id) }) {
                gone.insert(next.id)
            }
            frameSessions.removeAll { gone.contains($0.id) }
        default:
            break
        }
    }

    static func pendingNavigation(in log: [(method: String, params: JSONValue)], mainFrame: String?, baseOffset: Int = 0)
        -> (index: Int, url: String)? {
        guard let main = mainFrame ?? log.last(where: {
            $0.method == "Page.frameNavigated" && $0.params["frame"]?["parentId"] == nil
        })?.params["frame"]?["id"]?.stringValue else { return nil }
        for index in log.indices.reversed() {
            let event = log[index]
            switch event.method {
            case "Page.frameNavigated" where event.params["frame"]?["id"]?.stringValue == main,
                 "Page.frameStoppedLoading" where event.params["frameId"]?.stringValue == main:
                return nil
            case "Page.frameStartedNavigating" where event.params["frameId"]?.stringValue == main:
                if ["sameDocument", "historySameDocument"].contains(event.params["navigationType"]?.stringValue) { continue }
                return (baseOffset + index, event.params["url"]?.stringValue ?? "")
            default:
                continue
            }
        }
        return nil
    }

    func pendingNavigation() -> (index: Int, url: String)? {
        if let found = Self.pendingNavigation(in: events, mainFrame: mainFrameID, baseOffset: eventBaseOffset) {
            return found
        }
        guard let main = mainFrameID ?? events.last(where: {
                  $0.method == "Page.frameNavigated" && $0.params["frame"]?["parentId"] == nil
              })?.params["frame"]?["id"]?.stringValue,
              let active = activePendingNavigations[main] else {
            return nil
        }
        return (active.mark, active.url)
    }

    func browserReleased() {
        failPending()
        network.browserReleased()
        let stale = events
        events = []
        eventBaseOffset = 0
        lastMainNavigation = nil
        lastEvictedMainNavigation = nil
        activePendingNavigations = [:]
        evictedFrameUpdates = [:]
        evictedFileFrameCount = 0
        evictedNonFileFrameCount = 0
        evictedFileFramesOverflowMark = nil
        Self.releaseInBackground(stale)
        mainFrameID = nil
        attachesFrames = false
        let waiters = eventWaiters
        eventWaiters = []
        waiters.forEach { $0.continuation.resume(returning: nil) }
    }

    func close() {
        browserReleased()
    }

    func failPending() {
        let waiting = pending
        pending = [:]
        frameSessions = []
        waiting.values.forEach { $0.continuation.resume(throwing: BrowserDevToolsError.closed) }
    }
}
