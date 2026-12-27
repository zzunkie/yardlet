import Foundation

final class HermesStartedSessions: @unchecked Sendable {
    static let shared = HermesStartedSessions()
    private let lock = NSLock()
    private var sessions: [String: String] = [:]
    private var waiting: [UUID: (room: String, continuation: AsyncStream<String>.Continuation)] = [:]

    func session(of room: String) -> String? { lock.withLock { sessions[room] } }

    func note(_ session: String, of room: String) {
        let told = lock.withLock {
            sessions[room] = session
            return waiting.values.filter { $0.room == room }.map(\.continuation)
        }
        told.forEach { $0.yield(session) }
    }

    func forget(_ session: String, of room: String) {
        lock.withLock { if sessions[room] == session { sessions[room] = nil } }
    }

    func started(in room: String) -> AsyncStream<String> {
        let (stream, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        continuation.onTermination = { [weak self] _ in self?.stopWaiting(id) }
        let known = lock.withLock {
            waiting[id] = (room, continuation)
            return sessions[room]
        }
        if let known { continuation.yield(known) }
        return stream
    }

    private func stopWaiting(_ id: UUID) { lock.withLock { waiting[id] = nil } }
}
