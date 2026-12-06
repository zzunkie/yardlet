import Foundation

public protocol RemoteFrameChannel: AnyObject, Sendable {
    func sendFrame(_ frame: Data)
    func close(_ code: RemoteCloseCode)
}

public final class RemoteSecureConnection: RemoteChannel, @unchecked Sendable {
    private enum State {
        case awaitingHello
        case deciding
        case open(UUID)
        case closed
    }

    private let lock = NSLock()
    private let transport: any RemoteFrameChannel
    private let server: RemoteServer
    private let staticKey: RemoteKeyPair
    private let path: RemotePath
    private var state = State.awaitingHello
    private var sender: RemoteNoiseCipher?
    private var receiver: RemoteNoiseCipher?
    private var joiner = RemoteNoiseFraming.Joiner(limit: RemoteProtocol.maxSecureClientMessageBytes)
    private var held: [String] = []
    private enum Inbound {
        case hello(Data)
        case message(Data, UUID)
    }
    private var inbox: [Inbound] = []
    private var inboxBytes = 0
    private var inboxLimit = maxInboxBytes
    static let maxInboxFrames = 512
    static let maxInboxBytes = 16 * 1024 * 1024
    static let maxWaitingInboxBytes = 2 * RemoteProtocol.maxClientFrameBytes
    private var isDraining = false
    private var helloTimer: Task<Void, Never>?

    public init(transport: any RemoteFrameChannel, server: RemoteServer, staticKey: RemoteKeyPair, path: RemotePath,
                helloTimeout: TimeInterval = 10) {
        self.transport = transport
        self.server = server
        self.staticKey = staticKey
        self.path = path
        helloTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(helloTimeout))
            guard !Task.isCancelled else { return }
            self?.expireHello()
        }
    }

    @discardableResult
    public func receive(_ frame: Data) -> Bool {
        enum Next { case drain, wait, undecryptable, refuse(RemoteCloseCode) }
        let next = lock.withLock { () -> Next in
            let item: Inbound
            switch state {
            case .closed:
                return .wait
            case .deciding:
                return .refuse(.unauthenticated)
            case .awaitingHello where isDraining || !inbox.isEmpty:
                return .refuse(.unauthenticated)
            case .awaitingHello:
                item = .hello(frame)
            case let .open(id):
                guard var receiver else { return .wait }
                let message: Data?
                do {
                    message = try joiner.add(frame, with: &receiver)
                } catch let failure as RemoteNoise.Failure where failure == .undecryptable {
                    return .undecryptable
                } catch is RemoteNoiseFraming.Joiner.TooLarge {
                    return .refuse(.messageTooBig)
                } catch {
                    return .refuse(.unauthenticated)
                }
                self.receiver = receiver
                guard let message else { return .wait }
                item = .message(message, id)
            }
            let bytes: Int
            switch item {
            case let .hello(data), let .message(data, _): bytes = data.count
            }
            guard inbox.count < Self.maxInboxFrames, inboxBytes + bytes <= inboxLimit else { return .refuse(.rateLimited) }
            inbox.append(item)
            inboxBytes += bytes
            guard !isDraining else { return .wait }
            isDraining = true
            return .drain
        }
        switch next {
        case .drain: Task { await drain() }
        case .wait: break
        case .undecryptable: return false
        case let .refuse(code): fail(code)
        }
        return true
    }

    public func refuse(_ code: RemoteCloseCode = .unauthenticated) {
        fail(code)
    }

    public var isHandshaking: Bool {
        lock.withLock {
            switch state {
            case .awaitingHello, .deciding: true
            case .open, .closed: false
            }
        }
    }

    public func transportClosed() {
        let id = lock.withLock { () -> UUID? in
            helloTimer?.cancel()
            defer { state = .closed }
            if case let .open(id) = state { return id }
            return nil
        }
        if let id { Task { await server.closed(id) } }
    }

    private func drain() async {
        while true {
            let next = lock.withLock { () -> Inbound? in
                guard !inbox.isEmpty else {
                    isDraining = false
                    return nil
                }
                let item = inbox.removeFirst()
                switch item {
                case let .hello(data), let .message(data, _): inboxBytes -= data.count
                }
                return item
            }
            switch next {
            case nil:
                return
            case let .hello(frame):
                await handshake(frame)
            case let .message(message, id):
                await server.receive(message, on: id)
            }
        }
    }

    private func handshake(_ frame: Data) async {
        var noise: RemoteNoiseHandshake
        let hello: RemoteHandshakeHello
        let phoneKey: Data
        do {
            noise = try RemoteNoiseHandshake(role: .responder, localStatic: staticKey)
            let payload = try noise.readMessage1(frame)
            guard let key = noise.remoteStatic else { throw RemoteNoise.Failure("No initiator key") }
            phoneKey = key
            hello = (try? JSONDecoder().decode(RemoteHandshakeHello.self, from: payload)) ?? RemoteHandshakeHello(v: 0)
        } catch {
            fail(.unauthenticated)
            return
        }
        lock.withLock { state = .deciding }
        let outcome = await server.acceptHandshake(hello, publicKey: phoneKey, channel: self, path: path)
        let reply: RemoteHandshakeReply
        var opened: UUID?
        var closing: RemoteCloseCode?
        var isWaiting = false
        switch outcome {
        case let .accepted(id, answer):
            reply = answer
            opened = id
        case let .pending(id, answer):
            reply = answer
            opened = id
            isWaiting = true
        case let .refused(answer, code):
            reply = answer
            closing = code
        }
        let message2: Data
        do {
            message2 = try noise.writeMessage2(payload: Data(RemoteJSON.string(reply).utf8))
        } catch {
            if let opened { Task { await server.closed(opened) } }
            fail(.unauthenticated)
            return
        }
        let (outgoing, incoming) = noise.split()
        lock.withLock {
            helloTimer?.cancel()
            sender = outgoing
            receiver = incoming
            transport.sendFrame(message2)
            guard let opened, closing == nil else { return }
            if isWaiting {
                joiner.limit = RemoteProtocol.maxClientFrameBytes
                inboxLimit = Self.maxWaitingInboxBytes
            }
            state = .open(opened)
            for text in held { seal(text) }
            held = []
        }
        if let closing { fail(closing) }
    }

    private func expireHello() {
        let waiting = lock.withLock { () -> Bool in
            if case .awaitingHello = state { return true }
            return false
        }
        if waiting { fail(.idle) }
    }

    private func fail(_ code: RemoteCloseCode) {
        let id = lock.withLock { () -> UUID? in
            helloTimer?.cancel()
            defer { state = .closed; inbox = []; inboxBytes = 0 }
            if case let .open(id) = state { return id }
            return nil
        }
        RemoteLog.notice("Remote: closing a connection over \(path.rawValue) with code \(code.rawValue)"
            + (id == nil ? ", before it was a device's" : ""))
        transport.close(code)
        if let id { Task { await server.closed(id) } }
    }

    public func send(_ text: String) {
        lock.withLock {
            switch state {
            case .open:
                seal(text)
            case .awaitingHello, .deciding:
                held.append(text)
            case .closed:
                return
            }
        }
    }

    public func close(_ code: RemoteCloseCode) {
        lock.withLock {
            helloTimer?.cancel()
            state = .closed
            inbox = []
        }
        transport.close(code)
    }

    public func becameDevice() {
        lock.withLock {
            joiner.limit = RemoteProtocol.maxSecureClientMessageBytes
            inboxLimit = Self.maxInboxBytes
        }
    }

    private func seal(_ text: String) {
        guard var sender else { return }
        defer { self.sender = sender }
        let message = Data(text.utf8)
        guard message.count <= RemoteProtocol.maxServerMessageBytes,
              let frames = try? RemoteNoiseFraming.seal(message, with: &sender) else { return }
        for frame in frames { transport.sendFrame(frame) }
    }
}
