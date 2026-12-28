import Foundation

public struct RemoteHostTarget: Equatable, Sendable {
    public var hostKey: Data
    public var direct: [String]
    public var relayURL: String?
    public var room: String?
    public var alternateRelayURL: String?

    public init(hostKey: Data, direct: [String], relayURL: String? = nil, room: String? = nil, alternateRelayURL: String? = nil) {
        self.hostKey = hostKey
        self.direct = direct
        self.relayURL = relayURL
        self.room = room
        self.alternateRelayURL = alternateRelayURL
    }

    public static func directURL(_ host: String) -> URL? {
        URL(string: "ws://\(host)/")
    }

    public static func relayURL(base: String, room: String) -> URL? {
        guard var components = URLComponents(string: base) else { return nil }
        switch components.scheme {
        case "https": components.scheme = "wss"
        case "http": components.scheme = "ws"
        case "wss", "ws": break
        default: return nil
        }
        let path = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = path + "/v1/rooms/\(room)/connect"
        return components.url
    }
}

public enum RemoteClientPath: Equatable, Sendable {
    case direct(String)
    case relay
}

public actor RemoteHostConnection {
    public enum State: Equatable, Sendable {
        case idle
        case connecting
        case connected(RemoteClientPath, RemoteHandshakeReply)
        case waiting(retryAt: Date, reason: String)
        case revoked
        case stopped
    }

    public enum Inbound: Sendable {
        case state(State)
        case response(RemoteResponse)
        case event(RemoteEvent)
    }

    public struct Timing: Sendable {
        public var directTimeout: TimeInterval = 3
        public var relayDelay: TimeInterval = 0.7
        public var relayTimeout: TimeInterval = 10
        public var pingInterval: TimeInterval = 25
        public var silenceLimit: TimeInterval = 60
        public var answerLimit: TimeInterval = 10
        public var answerLimitInDoubt: TimeInterval = 5
        public var backoff: [TimeInterval] = [1, 2, 4, 8, 16, 30]
        public var directRetryInterval: TimeInterval = 60

        public init() {}
    }

    public nonisolated let inbound: AsyncStream<Inbound>
    private let continuation: AsyncStream<Inbound>.Continuation
    private var target: RemoteHostTarget
    private let clientKey: RemoteKeyPair
    private let hello: RemoteHandshakeHello
    private let timing: Timing
    private var socket: RemoteClientSocket?
    private var path: RemoteClientPath?
    private var generation = 0
    private var running = false
    private var pace = RemoteRetryPace()
    private var nextTry: TimeInterval?
    private var lastFailure = ""
    private let began = RemoteMoment()
    private var loop: Task<Void, Never>?
    private var keepalive: Task<Void, Never>?
    private var upgrade: Task<Void, Never>?
    private var moving: Task<Void, Never>?
    private var movesAgain = false
    private var underWay = RemoteUnderWay()
    private var pingCounter = 0
    private var questions = 0
    private var unanswered: (asked: RemoteMoment, generation: Int)?
    private var discovered: [String] = []
    private var racing = false
    private var foundWhileRacing = false
    private var retryAfterRace = false
    private var networkMovedWhileRacing = false
    private var paused = false
    public private(set) var hasScheduledAttempt = false

    public init(target: RemoteHostTarget, clientKey: RemoteKeyPair, hello: RemoteHandshakeHello,
                timing: Timing = Timing()) {
        self.target = target
        self.clientKey = clientKey
        self.hello = hello
        self.timing = timing
        (inbound, continuation) = AsyncStream.makeStream(of: Inbound.self)
    }

    public func start() {
        guard !running else { return }
        running = true
        if !paused { connectSoon(after: 0) }
    }

    public func stop() {
        running = false
        loop?.cancel()
        keepalive?.cancel()
        upgrade?.cancel()
        moving?.cancel()
        hasScheduledAttempt = false
        generation += 1
        socket?.close()
        socket = nil
        path = nil
        continuation.yield(.state(.stopped))
        continuation.finish()
    }

    public func pause() {
        guard !paused else { return }
        paused = true
        guard socket == nil, !racing else { return }
        loop?.cancel()
        loop = nil
        hasScheduledAttempt = false
    }

    public func resume() {
        guard paused else { return }
        paused = false
        pace.woke(at: began.seconds)
        guard running, socket == nil else { return }
        if racing {
            retryAfterRace = true
        } else {
            connectSoon(after: 0)
        }
    }

    public func reconnectNow() {
        guard running else { return }
        if socket == nil {
            if racing {
                retryAfterRace = true
                return
            }
            pace.startOver()
            connectSoon(after: 0, asked: true)
        } else {
            doubtLine()
            if path == .relay { tryDirectUpgrade() }
        }
    }

    public func networkMoved() {
        guard running else { return }
        guard socket == nil else { return doubtLine() }
        guard !paused else { return }
        guard !racing else {
            networkMovedWhileRacing = true
            return
        }
        guard let delay = pace.networkMoved(at: began.seconds, nextTry: nextTry) else { return }
        if delay > 0 { continuation.yield(.state(.waiting(retryAt: Date().addingTimeInterval(delay), reason: lastFailure))) }
        connectSoon(after: delay)
    }

    private var openQuestion: RemoteMoment? {
        guard let unanswered, unanswered.generation == generation, let socket,
              socket.lastReceived.isBefore(unanswered.asked) else { return nil }
        return unanswered.asked
    }

    private func doubtLine() {
        guard running, let socket else { return }
        let limit = min(timing.answerLimit, timing.answerLimitInDoubt)
        let question = socket.isGettingThrough(within: limit) ? nil : openQuestion?.seconds
        switch RemoteLineDoubt(silentFor: socket.lastReceived.seconds, unansweredFor: question) {
        case .ask: askWhetherOpen(within: limit)
        case .wait: break
        case .replace: replaceLine()
        }
    }

    public func askWhetherOpen() {
        askWhetherOpen(within: timing.answerLimit)
    }

    private func askWhetherOpen(within limit: TimeInterval) {
        guard running, let socket else { return }
        questions += 1
        let asked = RemoteMoment()
        unanswered = (asked, generation)
        sendPing(on: socket)
        expectAnswer(to: questions, asked: asked, within: limit, on: generation)
    }

    private func expectAnswer(to question: Int, asked: RemoteMoment, within limit: TimeInterval, on current: Int) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(limit), clock: .suspending)
            await self?.closeUnlessAnswered(question, asked: asked, within: limit, on: current)
        }
    }

    private func closeUnlessAnswered(_ question: Int, asked: RemoteMoment, within limit: TimeInterval, on current: Int) {
        guard question == questions, current == generation, let socket, socket.lastReceived.isBefore(asked) else { return }
        guard !socket.isGettingThrough(within: limit) else {
            return expectAnswer(to: question, asked: asked, within: limit, on: current)
        }
        replaceLine()
    }

    private func replaceLine() {
        guard let socket else { return }
        generation += 1
        socket.close()
        closed(generation, RemoteClientSocket.Closing(code: nil, reason: "Closed"), retryingAfter: 0)
    }

    public func update(target: RemoteHostTarget) {
        self.target = target
    }

    public func discovered(_ addresses: [String]) {
        let added = !Set(addresses).isSubset(of: discovered)
        discovered = addresses
        guard running, added, !paused else { return }
        if path == .relay {
            tryDirectUpgrade()
        } else if socket == nil {
            if racing {
                foundWhileRacing = true
            } else {
                pace.startOver()
                connectSoon(after: 0)
            }
        }
    }

    public func send(id: String, _ request: RemoteRequest) -> Bool {
        send(id: id, request, onSocket: nil) != nil
    }

    public func send(id: String, _ request: RemoteRequest, onSocket expected: Int?) -> Int? {
        guard let socket, expected == nil || expected == generation else { return nil }
        underWay.sent(id, request)
        socket.send(RemoteRequestEnvelope(id: id, request: request).encoded())
        return generation
    }

    private func connectSoon(after delay: TimeInterval, asked: Bool = false) {
        loop?.cancel()
        hasScheduledAttempt = true
        nextTry = began.seconds + delay
        loop = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            await self?.connect(asked: asked)
        }
    }

    private func connect(asked: Bool) async {
        hasScheduledAttempt = false
        nextTry = nil
        guard running, asked || !paused, socket == nil, !Task.isCancelled else { return }
        continuation.yield(.state(.connecting))
        racing = true
        foundWhileRacing = false
        retryAfterRace = false
        networkMovedWhileRacing = false
        let result = await Self.race(Self.candidates(target, discovered: discovered, includeRelay: true, timing: timing),
                                     clientKey: clientKey, hostKey: target.hostKey, hello: hello)
        racing = false
        guard running, !Task.isCancelled else {
            if case let .success(won) = result { won.socket.close() }
            return
        }
        switch result {
        case let .success(won):
            adopt(won)
            if foundWhileRacing { tryDirectUpgrade() }
        case let .failure(failure):
            if Self.isRevoked(failure) {
                running = false
                continuation.yield(.state(.revoked))
                return
            }
            guard !paused else {
                continuation.yield(.state(.waiting(retryAt: Date(), reason: failure.reason)))
                return
            }
            let usual = pace.delayAfterFailure(timing.backoff)
            var delay = foundWhileRacing || retryAfterRace ? 0 : usual
            if networkMovedWhileRacing, let sooner = pace.networkMoved(at: began.seconds, nextTry: began.seconds + delay) {
                delay = sooner
            }
            waitToConnect(delay, reason: failure.reason)
        }
    }

    private func adopt(_ won: RaceWinner) {
        generation += 1
        let current = generation
        socket?.close()
        socket = won.socket
        path = won.path
        pace.startOver()
        underWay = RemoteUnderWay()
        moving = nil
        continuation.yield(.state(.connected(won.path, won.reply)))
        let continuation = continuation
        won.socket.start(onMessage: { [weak self] data in
            guard let inbound = Self.decode(data) else { return }
            continuation.yield(inbound)
            if won.path == .relay, case let .response(response) = inbound {
                Task { await self?.answered(response.re, on: current) }
            }
        }, onClose: { [weak self] closing in
            Task { await self?.closed(current, closing) }
        })
        startKeepalive(current)
        upgrade?.cancel()
        upgrade = nil
        if won.path == .relay {
            upgrade = Task { [weak self, interval = timing.directRetryInterval] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(interval))
                    guard !Task.isCancelled else { return }
                    await self?.tryDirectUpgrade()
                }
            }
        }
    }

    private func answered(_ id: String, on current: Int) {
        if current == generation { underWay.answered(id, at: began.seconds) }
    }

    private func waitToConnect(_ delay: TimeInterval, reason: String) {
        lastFailure = reason
        continuation.yield(.state(.waiting(retryAt: Date().addingTimeInterval(delay), reason: reason)))
        connectSoon(after: delay)
    }

    private func closed(_ current: Int, _ closing: RemoteClientSocket.Closing, retryingAfter soon: TimeInterval? = nil) {
        guard current == generation else { return }
        let wasInDoubt = openQuestion != nil
        socket = nil
        path = nil
        keepalive?.cancel()
        upgrade?.cancel()
        moving?.cancel()
        moving = nil
        guard running else { return }
        if closing.isRevoked {
            running = false
            continuation.yield(.state(.revoked))
            return
        }
        guard !paused else {
            continuation.yield(.state(.waiting(retryAt: Date(), reason: closing.reason)))
            return
        }
        waitToConnect(soon ?? (wasInDoubt ? 0 : pace.delayAfterFailure(timing.backoff)), reason: closing.reason)
    }

    private func startKeepalive(_ current: Int) {
        keepalive?.cancel()
        keepalive = Task { [weak self, interval = timing.pingInterval] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { return }
                await self?.ping(current)
            }
        }
    }

    private func ping(_ current: Int) {
        guard current == generation, let socket else { return }
        if socket.lastReceived.secondsAwake > timing.silenceLimit {
            socket.close()
        } else if socket.lastReceived.seconds > timing.silenceLimit {
            doubtLine()
        } else {
            sendPing(on: socket)
        }
    }

    private func sendPing(on socket: RemoteClientSocket) {
        pingCounter += 1
        socket.send(RemoteRequestEnvelope(id: "ping-\(pingCounter)", request: .ping).encoded())
    }

    private func tryDirectUpgrade() {
        guard path == .relay else { return }
        movesAgain = true
        guard moving == nil else { return }
        moving = Task { [weak self, current = generation] in await self?.moveToDirect(from: current) }
    }

    private func moveToDirect(from current: Int) async {
        let since = began.seconds
        while movesAgain, running, path == .relay, current == generation, !Task.isCancelled {
            guard underWay.allowsMove(at: began.seconds, waitingSince: since) else {
                try? await Task.sleep(for: .milliseconds(500))
                continue
            }
            movesAgain = false
            let candidates = Self.candidates(target, discovered: discovered, includeRelay: false, timing: timing)
            let result = await Self.race(candidates, clientKey: clientKey, hostKey: target.hostKey, hello: hello)
            guard case let .success(won) = result else { continue }
            guard running, path == .relay, current == generation, !Task.isCancelled else { return won.socket.close() }
            if underWay.allowsMove(at: began.seconds, waitingSince: since) { return adopt(won) }
            won.socket.close()
            movesAgain = true
        }
        if current == generation { moving = nil }
    }

    struct Candidate: Sendable {
        var url: URL
        var path: RemoteClientPath
        var delay: TimeInterval
        var timeout: TimeInterval
    }

    struct RaceWinner: Sendable {
        var socket: RemoteClientSocket
        var reply: RemoteHandshakeReply
        var path: RemoteClientPath
    }

    static func candidates(_ target: RemoteHostTarget, discovered: [String] = [], includeRelay: Bool,
                           timing: Timing) -> [Candidate] {
        let direct = Array(NSOrderedSet(array: discovered + target.direct)).compactMap { $0 as? String }
        var candidates = direct.compactMap { host in
            RemoteHostTarget.directURL(host).map {
                Candidate(url: $0, path: .direct(host), delay: 0, timeout: timing.directTimeout)
            }
        }
        if includeRelay, let room = target.room {
            let delay = candidates.isEmpty ? 0 : timing.relayDelay
            candidates += [target.relayURL, target.alternateRelayURL].compactMap { base in
                base.flatMap { RemoteHostTarget.relayURL(base: $0, room: room) }
                    .map { Candidate(url: $0, path: .relay, delay: delay, timeout: timing.relayTimeout) }
            }
        }
        return candidates
    }

    static func race(_ candidates: [Candidate], clientKey: RemoteKeyPair, hostKey: Data,
                     hello: RemoteHandshakeHello) async -> Result<RaceWinner, RemoteClientSocket.Failure> {
        guard !candidates.isEmpty else { return .failure(RemoteClientSocket.Failure("No address to try")) }
        return await withTaskGroup(of: Result<RaceWinner, RemoteClientSocket.Failure>.self) { group in
            for candidate in candidates {
                group.addTask {
                    if candidate.delay > 0 { try? await Task.sleep(for: .seconds(candidate.delay)) }
                    guard !Task.isCancelled else { return .failure(RemoteClientSocket.Failure("Cancelled")) }
                    do {
                        let (socket, reply) = try await RemoteClientSocket.open(
                            url: candidate.url, clientKey: clientKey, hostKey: hostKey, hello: hello, timeout: candidate.timeout)
                        return .success(RaceWinner(socket: socket, reply: reply, path: candidate.path))
                    } catch let failure as RemoteClientSocket.Failure {
                        return .failure(failure)
                    } catch {
                        return .failure(RemoteClientSocket.Failure(error.localizedDescription))
                    }
                }
            }
            var winner: RaceWinner?
            var failures: [RemoteClientSocket.Failure] = []
            for await result in group {
                switch result {
                case let .success(won):
                    if winner == nil {
                        winner = won
                        group.cancelAll()
                    } else {
                        won.socket.close()
                    }
                case let .failure(failure):
                    failures.append(failure)
                    if winner == nil, isDefinitive(failure) { group.cancelAll() }
                }
            }
            if let winner { return .success(winner) }
            return .failure(failures.first(where: isDefinitive)
                ?? failures.first { $0.reason == RemoteRelayClient.proxyWantsSignIn }
                ?? failures.last ?? RemoteClientSocket.Failure("No address answered"))
        }
    }

    static func isDefinitive(_ failure: RemoteClientSocket.Failure) -> Bool {
        if isRevoked(failure) { return true }
        switch failure.error?.code {
        case .pairingInvalid?, .pairingUnavailable?, .unsupportedVersion?: return true
        default: return false
        }
    }

    static func isRevoked(_ failure: RemoteClientSocket.Failure) -> Bool {
        failure.error?.code == .unknownDevice || failure.closeCode == Int(RemoteCloseCode.revoked.rawValue)
    }

    public static func pair(_ link: RemoteSecurePairingURL, clientKey: RemoteKeyPair, hello: RemoteHandshakeHello,
                            timing: Timing = Timing()) async throws -> RemoteHandshakeReply {
        var hello = hello
        hello.pair = RemoteEncoding.base64url(link.secret)
        let target = RemoteHostTarget(hostKey: link.macKey, direct: link.hosts, relayURL: link.relayURL, room: link.room,
                                      alternateRelayURL: link.alternateRelayURL)
        switch await race(candidates(target, includeRelay: true, timing: timing), clientKey: clientKey, hostKey: link.macKey,
                          hello: hello) {
        case let .success(won):
            won.socket.close()
            return won.reply
        case let .failure(failure):
            throw failure
        }
    }

    public enum LinkFailure: Error, Equatable, Sendable {
        case refused
        case expired
        case declined(RemoteError)
        case unreachable(String)
    }

    public static func link(_ target: RemoteHostTarget, clientKey: RemoteKeyPair, hello: RemoteHandshakeHello,
                            timing: Timing = Timing(),
                            onCode: @escaping @Sendable (String) -> Void) async throws -> RemoteHandshakeReply {
        let nonce = Data(RemoteRandom.bytes(RemoteLinkCode.nonceLength))
        var hello = hello
        hello.pair = nil
        hello.link = true
        hello.linkCommit = RemoteEncoding.base64url(RemoteLinkCode.commitment(phoneKey: clientKey.publicKey, nonce: nonce))
        let won: RaceWinner
        switch await race(candidates(target, includeRelay: true, timing: timing), clientKey: clientKey,
                          hostKey: target.hostKey, hello: hello) {
        case let .success(winner):
            won = winner
        case let .failure(failure):
            try Task.checkCancellation()
            if let error = failure.error { throw LinkFailure.declined(error) }
            throw LinkFailure.unreachable(failure.reason)
        }
        let socket = won.socket
        defer { socket.close() }
        if won.reply.ok, won.reply.deviceId != nil { return won.reply }
        guard won.reply.pending == true,
              let hostNonce = won.reply.linkNonce.flatMap(RemoteEncoding.data(base64url:)),
              hostNonce.count == RemoteLinkCode.nonceLength else {
            throw LinkFailure.declined(RemoteError(.unsupportedVersion, "The host did not take the link request"))
        }
        let code = RemoteLinkCode.code(macKey: target.hostKey, phoneKey: clientKey.publicKey, macNonce: hostNonce,
                                       phoneNonce: nonce)

        enum Arrival: Sendable {
            case inbound(Inbound)
            case closed(RemoteClientSocket.Closing)
        }
        let (arrivals, arrived) = AsyncStream.makeStream(of: Arrival.self)
        socket.start(onMessage: { data in
            if let inbound = decode(data) { arrived.yield(.inbound(inbound)) }
        }, onClose: { closing in
            arrived.yield(.closed(closing))
            arrived.finish()
        })
        socket.send(RemoteRequestEnvelope(id: "reveal", request: .revealLink(nonce: nonce)).encoded())
        let keepalive = Task {
            var count = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(timing.pingInterval))
                guard !Task.isCancelled else { return }
                if socket.lastReceived.secondsAwake > timing.silenceLimit { return socket.close() }
                count += 1
                socket.send(RemoteRequestEnvelope(id: "ping-\(count)", request: .ping).encoded())
            }
        }
        defer { keepalive.cancel() }
        return try await withTaskCancellationHandler {
            var refused = false
            for await arrival in arrivals {
                switch arrival {
                case let .inbound(.response(response)) where response.re == "reveal":
                    guard response.ok else {
                        throw LinkFailure.declined(response.error ?? RemoteError(.badRequest, "The host did not take the nonce"))
                    }
                    onCode(code)
                case let .inbound(.event(event)) where event.event == .linked:
                    var reply = won.reply
                    reply.deviceId = event.deviceId
                    return reply
                case let .inbound(.event(event)) where event.event == .linkRefused:
                    refused = true
                case let .closed(closing):
                    try Task.checkCancellation()
                    if closing.code == Int(RemoteCloseCode.idle.rawValue) { throw LinkFailure.expired }
                    if refused || closing.isRevoked { throw LinkFailure.refused }
                    throw LinkFailure.unreachable(closing.reason)
                default:
                    break
                }
            }
            try Task.checkCancellation()
            throw LinkFailure.unreachable("Closed")
        } onCancel: {
            socket.close()
        }
    }

    private struct Probe: Decodable {
        var re: String?
        var event: String?
    }

    static func decode(_ data: Data) -> Inbound? {
        if let event = RemotePictureMessage.event(data) { return .event(event) }
        guard let probe = try? JSONDecoder().decode(Probe.self, from: data) else { return nil }
        if let re = probe.re {
            return .response((try? JSONDecoder().decode(RemoteResponse.self, from: data)) ?? .failure(re, RemoteError(.internal)))
        }
        if probe.event != nil {
            return (try? JSONDecoder().decode(RemoteEvent.self, from: data)).map(Inbound.event)
        }
        return nil
    }
}
