#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation

enum BotEgressProxies {
    static func start(_ policy: BotEgressPolicy, socketPath: String? = nil) throws -> any BotEgressProxying {
        try POSIXBotEgressProxy(policy: policy, socketPath: socketPath)
    }
}

final class POSIXBotEgressProxy: BotEgressProxying, @unchecked Sendable {
    static let headTimeoutSeconds = 15
    static let stopPatience = DispatchTimeInterval.seconds(3)

    let port: Int
    let socketPath: String?
    private let policy: BotEgressPolicy
    private let lock = NSLock()
    private let workers = DispatchGroup()
    private var stopped = false
    private var connections: Set<Int32> = []

    init(policy: BotEgressPolicy, socketPath: String?) throws {
        self.policy = policy
        let (tcp, port) = try BotEgressSockets.loopbackListener()
        var listeners = [tcp]
        if let socketPath {
            do { listeners.append(try BotEgressSockets.unixListener(at: socketPath)) } catch {
                close(tcp)
                throw error
            }
        }
        self.port = port
        self.socketPath = socketPath
        for listener in listeners { spawn { [self] in accept(on: listener) } }
    }

    var openConnections: Int { lock.withLock { connections.count } }

    func stop() {
        let open: Set<Int32> = lock.withLock {
            stopped = true
            return connections
        }
        open.forEach(BotEgressSockets.shutdownBoth)
        _ = workers.wait(timeout: .now() + Self.stopPatience)
        if let socketPath { unlink(socketPath) }
    }

    private var isStopped: Bool { lock.withLock { stopped } }

    private func spawn(_ work: @escaping @Sendable () -> Void) {
        workers.enter()
        let thread = Thread { [workers] in
            work()
            workers.leave()
        }
        thread.stackSize = 256 * 1_024
        thread.start()
    }

    private func accept(on listener: Int32) {
        defer { close(listener) }
        while !isStopped {
            guard BotEgressSockets.waitReadable(listener, milliseconds: 100) else { continue }
            let client = Glue.accept(listener)
            guard client >= 0 else { continue }
            BotEgressSockets.prepare(client)
            guard track(client) else {
                close(client)
                return
            }
            spawn { [self] in
                serve(client)
                untrack(client)
            }
        }
    }

    private func track(_ fd: Int32) -> Bool {
        lock.withLock {
            guard !stopped else { return false }
            connections.insert(fd)
            return true
        }
    }

    private func untrack(_ fd: Int32) {
        lock.withLock { _ = connections.remove(fd) }
        close(fd)
    }

    private func serve(_ client: Int32) {
        BotEgressSockets.setReceiveTimeout(client, seconds: Self.headTimeoutSeconds)
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4_096)
        var headLength: Int?
        while headLength == nil, buffer.count <= BotEgressRequest.headLimit {
            let count = BotEgressSockets.read(client, into: &chunk)
            guard count > 0 else { return }
            buffer.append(contentsOf: chunk[0..<count])
            headLength = BotEgressRequest.headLength(in: buffer)
        }
        guard let headLength, let request = BotEgressRequest.parse(buffer.prefix(headLength)) else {
            BotEgressSockets.write(BotEgressRequest.refusal(400, "the request was not a proxy request"), to: client)
            return
        }
        let extra = buffer.dropFirst(headLength)
        switch policy.decide(host: request.host, port: request.port) {
        case let .refuse(reason):
            BotEgressSockets.write(BotEgressRequest.refusal(403, reason), to: client)
        case let .allow(reachesLoopback):
            let addresses = BotEgressSockets.resolve(request.host, port: request.port)
            guard BotEgressPolicy.permits(resolved: addresses.map(\.bytes), reachesLoopback: reachesLoopback) else {
                BotEgressSockets.write(BotEgressRequest.refusal(403, "\(request.host) does not lead to a public address"),
                                       to: client)
                return
            }
            var connected: Int32?
            for address in addresses where connected == nil { connected = BotEgressSockets.connect(to: address) }
            guard let upstream = connected else {
                BotEgressSockets.write(BotEgressRequest.refusal(502, "\(request.host) did not answer"), to: client)
                return
            }
            guard track(upstream) else {
                close(upstream)
                return
            }
            defer { untrack(upstream) }
            let opening = request.kind == .tunnel ? BotEgressRequest.established : Data()
            let first = request.kind == .tunnel ? Data(extra) : request.forwardedHead + extra
            guard BotEgressSockets.write(opening, to: client), BotEgressSockets.write(first, to: upstream) else { return }
            BotEgressSockets.setReceiveTimeout(client, seconds: 0)
            relay(client, upstream)
        }
    }

    private func relay(_ client: Int32, _ upstream: Int32) {
        let other = DispatchGroup()
        other.enter()
        spawn {
            Self.pump(from: client, to: upstream)
            other.leave()
        }
        Self.pump(from: upstream, to: client)
        other.wait()
    }

    private static func pump(from source: Int32, to target: Int32) {
        var chunk = [UInt8](repeating: 0, count: 16 * 1_024)
        while true {
            let count = BotEgressSockets.read(source, into: &chunk)
            guard count > 0, BotEgressSockets.write(Data(chunk[0..<count]), to: target) else { break }
        }
        BotEgressSockets.shutdownWrite(target)
    }

    private enum Glue {
        static func accept(_ listener: Int32) -> Int32 {
            #if canImport(Darwin)
            Darwin.accept(listener, nil, nil)
            #else
            Glibc.accept(listener, nil, nil)
            #endif
        }
    }
}
