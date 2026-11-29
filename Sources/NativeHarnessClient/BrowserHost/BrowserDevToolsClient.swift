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

/// A frame from another site that renders in a process of its own and answers on a DevTools session of its own
/// (an out-of-process iframe), which the tab's session attached to (`attachFrames()`).
struct BrowserFrameSession: Equatable, Sendable {
    /// The session's id, which a message for the frame carries as `sessionId`.
    let id: String
    /// The frame's id (its target's id).
    let frameID: String
    /// The session it was attached from: nil for the tab's own, or the session of the frame that holds it.
    let parent: String?
}

/// Chrome DevTools Protocol over the browser host's `devTools` messages. It knows only CDP JSON,
/// so the same client serves any host that speaks CDP (CEF, WebView2).
@MainActor
final class BrowserDevToolsClient {
    /// Maximum number of recent main-session CDP events retained in `events`.
    static let defaultMaxRetainedEvents = 1_000
    /// Maximum number of evicted non-file frame tombstones kept for `BrowserAgentPage.shownFiles()`.
    private static let maxEvictedNonFileFrameUpdates = 256
    /// Maximum number of evicted active `file:` frame entries kept before flagging overflow for a fail-closed
    /// `Page.getFrameTree` refresh.
    static let maxEvictedFileFrameUpdates = 256
    /// Maximum number of per-frame pending navigations tracked while `mainFrameID` is still unknown.
    private static let maxPendingNavigationsBeforeMainFrame = 64

    /// The latest main-frame navigation committed in this session, preserved even when older entries in `events`
    /// have been trimmed.
    struct MainNavigation: Equatable, Sendable {
        let mark: Int
        let url: String
        let loaderID: String?
        var loaded: Bool
    }

    /// Delivers a raw message to the host; returns false when it cannot.
    private let transport: (String) -> Bool
    let maxRetainedEvents: Int
    private var nextID: Int64 = 1
    private var pending: [Int64: (method: String, session: String?, continuation: CheckedContinuation<JSONValue, Error>)] = [:]
    private var eventWaiters: [(token: Int64, method: String, continuation: CheckedContinuation<JSONValue?, Never>)] = []
    /// Recent events of the tab's own session received, in order, excluding `Runtime.bindingCalled`. A frame session's
    /// events stay out of it. Once the buffer exceeds `maxRetainedEvents`, the oldest entries are trimmed and released
    /// off the main actor while `eventBaseOffset` advances so monotonic marks (`eventCount`) stay valid.
    private(set) var events: [(method: String, params: JSONValue)] = []
    /// Number of events trimmed from the front of `events` since the tab opened or last released its browser.
    private(set) var eventBaseOffset = 0
    /// Monotonic count of main-session events recorded since the tab opened or last released its browser.
    var eventCount: Int { eventBaseOffset + events.count }
    /// The latest main-frame `Page.frameNavigated` committed in this session.
    private(set) var lastMainNavigation: MainNavigation?
    /// The latest main-frame `Page.frameNavigated` trimmed out of `events`.
    private(set) var lastEvictedMainNavigation: MainNavigation?
    /// Pending navigations (`Page.frameStartedNavigating`) that have neither committed nor ended, preserved across
    /// event-log trimming. Keyed by frame ID so subframe navigations arriving while `mainFrameID == nil` cannot
    /// shadow the main frame; once `mainFrameID` is known, only the main frame's entry is retained.
    private var activePendingNavigations: [String: (mark: Int, url: String)] = [:]
    /// Frame `file:` state changes from events trimmed out of `events`, so `shownFiles()` cannot miss a `file:`
    /// navigation that occurred before a trim. Active `file:` entries are never dropped; if more than
    /// `maxEvictedFileFrameUpdates` distinct active `file:` frames are evicted, `evictedFileFramesOverflowMark` is set
    /// so `BrowserAgentTools` forces a fail-closed `Page.getFrameTree` refresh.
    private(set) var evictedFrameUpdates: [String: (mark: Int, fileURL: String?)] = [:]
    private var evictedFileFrameCount = 0
    private var evictedNonFileFrameCount = 0
    /// Monotonic mark of the latest evicted active `file:` frame update that exceeded `maxEvictedFileFrameUpdates`.
    private(set) var evictedFileFramesOverflowMark: Int?
    /// The frames from other sites attached now, in the order they attached (`attachFrames()`).
    private(set) var frameSessions: [BrowserFrameSession] = []
    /// The page's main frame, which keeps its id for the tab's life: from the tree a caller read (`Page.getFrameTree`),
    /// and from each main-frame commit after.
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
    /// Whether each frame session attaches the frames it holds in turn.
    private var attachesFrames = false
    /// Called when a call times out, and when one is answered, with its method: whether the page
    /// answers is what `BrowserTab.unresponsive` follows.
    var onTimeout: ((String) -> Void)?
    var onAnswer: ((String) -> Void)?
    /// Called with every event as it arrives (the panel's vault watch).
    private var eventObservers: [UUID: (String, JSONValue) -> Void] = [:]
    /// Called when a `Runtime.bindingCalled` arrives on the tab's session or any attached OOPIF session. The vault's
    /// panel observer reads it (and the OOPIF's session id, which the page cannot forge) and refuses an event from an
    /// OOPIF whose chain is not same-site to the main frame.
    var onVaultBinding: ((JSONValue, String?) -> Void)?
    /// Called with the session id of every iframe `Target.attachedToTarget` the client sees, including nested OOPIFs
    /// whose attach arrives on an OOPIF session. The vault installs the watch on each attached OOPIF this way.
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

    /// Retained events recorded at or after a monotonic `mark` obtained from `eventCount`.
    func events(since mark: Int) -> ArraySlice<(method: String, params: JSONValue)> {
        let offset = max(0, mark - eventBaseOffset)
        guard offset < events.count else { return events[events.endIndex...] }
        return events[offset...]
    }

    /// Sends a command to the tab's own session, or with `session` to a frame's (`frameSessions`). Whether the
    /// page answers (`onTimeout`, `onAnswer`) follows the tab's own session only.
    func send(
        _ method: String, _ params: [String: JSONValue] = [:], session: String? = nil, timeout: Duration = .seconds(30)
    ) async throws -> JSONValue {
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

    /// Attaches the page's frames from other sites, now and as they come, each on a session of its own
    /// (`Target.setAutoAttach` with flattened sessions, as Puppeteer reaches them); each such frame attaches the
    /// frames it holds in turn. Only frames: no worker or other target.
    func attachFrames() async throws {
        attachesFrames = true
        _ = try await send("Target.setAutoAttach", Self.frameAutoAttach, timeout: .seconds(15))
    }

    private static let frameAutoAttach: [String: JSONValue] = [
        "autoAttach": .bool(true), "waitForDebuggerOnStart": .bool(false), "flatten": .bool(true),
        "filter": .array([.object(["type": .string("iframe"), "exclude": .bool(false)]), .object(["exclude": .bool(true)])])
    ]

    /// Waits for the next event with this method name; nil after the timeout.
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
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(message.utf8)) else { return }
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
            // `Runtime.bindingCalled` from any attached session goes to the vault observer with the session id the
            // CDP envelope carried (a page's own script cannot write that id); the observer refuses an event from a
            // session whose chain is not same-site to the main frame, so a cross-site OOPIF cannot push a save or a
            // typed-secret notice onto the main frame. The tab's own session (`session == nil`) also continues to
            // reach the generic event observers, so `RemoteTabCopies` and the tests that watch for a binding keep
            // seeing it. OOPIF events stay isolated to the vault callback and never enter `events`/`eventLog`.
            if method == "Runtime.bindingCalled" {
                onVaultBinding?(params, session)
                if session == nil { eventObservers.values.forEach { $0(method, params) } }
                return
            }
            guard session == nil else { return }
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

    /// Trims the oldest chunk of `events` once the buffer exceeds `maxRetainedEvents`, preserving evicted
    /// navigation/file-frame metadata and offloading the dropped `JSONValue` trees off the main actor.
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

    /// Releases a detached copy of event payloads off the main actor so freeing large nested `JSONValue` trees
    /// cannot stall `@MainActor`.
    private nonisolated static func releaseInBackground(_ stale: [(method: String, params: JSONValue)]) {
        guard !stale.isEmpty else { return }
        Task.detached(priority: .utility) {
            withExtendedLifetime(stale) {}
        }
    }

    /// Keeps `frameSessions` as the browser attaches and detaches frames, and has each new one attach its own.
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
            // A nested OOPIF attaches on its parent OOPIF's session (`parent != nil`), so the vault installs the watch
            // on it here too; the main-session case stays the same.
            onFrameAttached?(id)
        case "Target.detachedFromTarget":
            guard let id = params["sessionId"]?.stringValue else { return }
            // A frame's own frames go with it.
            var gone: Set<String> = [id]
            while let next = frameSessions.first(where: { $0.parent.map(gone.contains) == true && !gone.contains($0.id) }) {
                gone.insert(next.id)
            }
            frameSessions.removeAll { gone.contains($0.id) }
        default:
            break
        }
    }

    /// A navigation of the main frame to another document that Chromium started and that has neither committed nor
    /// ended, read from a tab's event log: where its start is in the log (as a monotonic event mark), and its address.
    /// The browser logs the start when it takes the navigation (`Page.frameStartedNavigating`), before the page's
    /// beforeunload handlers run and the request goes out, then a commit (`Page.frameNavigated`) or an end without one
    /// (`Page.frameStoppedLoading`); a navigation that replaces it logs a start of its own. The main frame is
    /// `mainFrame`, else the frame its latest commit in the log names. Read from the end of the log, back to that
    /// commit at most.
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
                // A move within the document commits in the renderer and waits for nothing.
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

    /// Closes the client when its tab ends, failing pending commands and releasing retained event payloads off the
    /// main actor so tab teardown cannot stall `@MainActor`.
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
