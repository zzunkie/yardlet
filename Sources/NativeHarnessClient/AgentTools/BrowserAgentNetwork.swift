import Foundation

@MainActor
final class BrowserNetworkLog {
    struct Request: Equatable, Sendable {
        var method: String
        var url: String
        var resourceType: String
        var status: Int?
        var failure: String?
        var fromCache = false
        var startedAt: Double?
        var duration: Double?
        var finished = false

        var failed: Bool { failure != nil || (status ?? 0) >= 400 }
    }

    static let capacity = 200
    static let idleTypes: Set<String> = ["XHR", "Fetch"]

    private var slots: [Request?] = Array(repeating: nil, count: BrowserNetworkLog.capacity)
    private var slotOwners: [String?] = Array(repeating: nil, count: BrowserNetworkLog.capacity)
    private var nextSequence = 0
    private var oldestSequence = 0
    private var current: [String: Int] = [:]
    private var pendingDocuments: [String: Int] = [:]
    private(set) var navigationStart = 0
    private var inFlight: [String: Int] = [:]
    private(set) var idleSince: ContinuousClock.Instant?
    private let clock: () -> ContinuousClock.Instant

    init(clock: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.clock = clock
        idleSince = clock()
    }

    var inFlightCount: Int { inFlight.count }

    var inFlightURLs: [String] {
        inFlight.sorted { $0.value < $1.value }.compactMap { request(at: $0.value)?.url }
    }

    var count: Int { nextSequence - oldestSequence }

    func requests(sinceNavigation: Bool) -> [Request] {
        let start = sinceNavigation ? max(navigationStart, oldestSequence) : oldestSequence
        return (start..<nextSequence).compactMap(request(at:))
    }

    func clear() {
        slots = Array(repeating: nil, count: Self.capacity)
        slotOwners = Array(repeating: nil, count: Self.capacity)
        current = [:]
        oldestSequence = nextSequence
        navigationStart = nextSequence
    }

    func browserReleased() {
        inFlight = [:]
        pendingDocuments = [:]
        noteIdle()
    }

    func receive(_ method: String, _ params: JSONValue, mainFrame: String?) {
        switch method {
        case "Network.requestWillBeSent": willBeSent(params, mainFrame: mainFrame)
        case "Network.responseReceived":
            update(params) { request in
                request.status = params["response"]?["status"]?.doubleValue.map { Int(saturating: $0) } ?? request.status
                if params["response"]?["fromDiskCache"]?.boolValue == true
                    || params["response"]?["fromServiceWorker"]?.boolValue == true {
                    request.fromCache = true
                }
                if let type = params["type"]?.stringValue { request.resourceType = type }
            }
            if let id = params["requestId"]?.stringValue, inFlight.removeValue(forKey: id) != nil { noteIdle() }
        case "Network.requestServedFromCache":
            update(params) { $0.fromCache = true }
        case "Network.loadingFinished":
            finish(params, failure: nil)
        case "Network.loadingFailed":
            var parts = [params["errorText"]?.stringValue ?? "failed"]
            if params["canceled"]?.boolValue == true { parts.append("canceled") }
            if let blocked = params["blockedReason"]?.stringValue { parts.append("blocked: \(blocked)") }
            if let cors = params["corsErrorStatus"]?["corsError"]?.stringValue { parts.append("CORS: \(cors)") }
            finish(params, failure: parts.count == 1 ? parts[0] : "\(parts[0]) (\(parts.dropFirst().joined(separator: ", ")))")
        case "Page.frameNavigated":
            guard let frame = params["frame"], frame["parentId"] == nil else { return }
            let loader = frame["loaderId"]?.stringValue
            navigationStart = loader.flatMap { pendingDocuments[$0] } ?? nextSequence
            pendingDocuments = [:]
            let before = navigationStart
            let stale = inFlight.filter { $0.value < before }.map(\.key)
            if !stale.isEmpty { stale.forEach { inFlight[$0] = nil }; noteIdle() }
        default:
            break
        }
    }

    private func willBeSent(_ params: JSONValue, mainFrame: String?) {
        guard let id = params["requestId"]?.stringValue, let request = params["request"] else { return }
        let timestamp = params["timestamp"]?.doubleValue
        if let redirect = params["redirectResponse"], let sequence = current[id], var hop = self.request(at: sequence) {
            hop.status = redirect["status"]?.doubleValue.map { Int(saturating: $0) }
            hop.finished = true
            if let start = hop.startedAt, let timestamp { hop.duration = max(0, (timestamp - start) * 1000) }
            store(hop, at: sequence)
        }
        let type = params["type"]?.stringValue ?? "Other"
        let sequence = append(Request(
            method: request["method"]?.stringValue ?? "GET",
            url: Self.scrubbedURL(request["url"]?.stringValue ?? ""),
            resourceType: type,
            startedAt: timestamp), id: id)
        if type == "Document", params["redirectResponse"] == nil, params["loaderId"]?.stringValue == id,
           mainFrame == nil || params["frameId"]?.stringValue == mainFrame {
            if pendingDocuments.count >= 8 { pendingDocuments = [:] }
            pendingDocuments[id] = sequence
        }
        if Self.idleTypes.contains(type) {
            if inFlight.isEmpty { idleSince = nil }
            inFlight[id] = sequence
        } else if inFlight[id] != nil {
            inFlight[id] = sequence
        }
    }

    private func finish(_ params: JSONValue, failure: String?) {
        update(params) { request in
            request.finished = true
            request.failure = failure
            if let start = request.startedAt, let end = params["timestamp"]?.doubleValue {
                request.duration = max(0, (end - start) * 1000)
            }
        }
        if let id = params["requestId"]?.stringValue, inFlight.removeValue(forKey: id) != nil { noteIdle() }
    }

    private func noteIdle() {
        if inFlight.isEmpty, idleSince == nil { idleSince = clock() }
    }

    private func update(_ params: JSONValue, _ change: (inout Request) -> Void) {
        guard let id = params["requestId"]?.stringValue, let sequence = current[id], var request = request(at: sequence)
        else { return }
        change(&request)
        store(request, at: sequence)
    }

    private func request(at sequence: Int) -> Request? {
        guard sequence >= oldestSequence, sequence < nextSequence else { return nil }
        return slots[sequence % Self.capacity]
    }

    private func store(_ request: Request, at sequence: Int) {
        slots[sequence % Self.capacity] = request
    }

    private func append(_ request: Request, id: String) -> Int {
        let sequence = nextSequence
        let slot = sequence % Self.capacity
        if let evicted = slotOwners[slot], current[evicted] == sequence - Self.capacity { current[evicted] = nil }
        slots[slot] = request
        slotOwners[slot] = id
        current[id] = sequence
        nextSequence += 1
        oldestSequence = max(oldestSequence, nextSequence - Self.capacity)
        return sequence
    }

    nonisolated static let hiddenValue = "[hidden]"

    nonisolated private static let secretFragments = [
        "token", "secret", "passw", "auth", "session", "signature", "credential", "apikey", "private", "saml"
    ]
    nonisolated private static let secretWords: Set<String> = [
        "key", "code", "sig", "pwd", "pass", "jwt", "otp", "sid", "ticket", "assertion"
    ]

    nonisolated static func isSecretName(_ name: String) -> Bool {
        let decoded = (name.removingPercentEncoding ?? name)
        let lower = decoded.lowercased()
        if secretFragments.contains(where: { lower.contains($0) }) { return true }
        var words: [String] = []
        var word = ""
        var previousWasLower = false
        for character in decoded {
            guard character.isLetter || character.isNumber else {
                if !word.isEmpty { words.append(word.lowercased()) }
                word = ""
                previousWasLower = false
                continue
            }
            if character.isUppercase, previousWasLower, !word.isEmpty {
                words.append(word.lowercased())
                word = ""
            }
            word.append(character)
            previousWasLower = character.isLowercase
        }
        if !word.isEmpty { words.append(word.lowercased()) }
        return words.contains(where: secretWords.contains)
    }

    nonisolated static func scrubbedURL(_ url: String) -> String {
        var rest = Substring(url)
        var prefix = ""
        if let scheme = rest.range(of: "://") {
            prefix = String(rest[..<scheme.upperBound])
            rest = rest[scheme.upperBound...]
            let authorityEnd = rest.firstIndex(where: { "/?#".contains($0) }) ?? rest.endIndex
            let authority = rest[..<authorityEnd]
            if let at = authority.lastIndex(of: "@") {
                rest = rest[rest.index(after: at)...]
            }
        }
        let fragmentStart = rest.firstIndex(of: "#")
        let beforeFragment = rest[..<(fragmentStart ?? rest.endIndex)]
        var path = beforeFragment
        var query: Substring?
        if let mark = beforeFragment.firstIndex(of: "?") {
            path = beforeFragment[..<mark]
            query = beforeFragment[beforeFragment.index(after: mark)...]
        }
        var result = prefix + path
        if let query { result += "?" + scrubbedPairs(query) }
        if let fragmentStart {
            let fragment = rest[rest.index(after: fragmentStart)...]
            result += "#" + (fragment.contains("=") ? scrubbedPairs(fragment) : String(fragment))
        }
        return result
    }

    nonisolated private static func scrubbedPairs(_ text: Substring) -> String {
        text.split(separator: "&", omittingEmptySubsequences: false).map { pair in
            guard let equals = pair.firstIndex(of: "="), isSecretName(String(pair[..<equals])),
                  pair.index(after: equals) < pair.endIndex else { return String(pair) }
            return String(pair[...equals]) + hiddenValue
        }.joined(separator: "&")
    }
}
