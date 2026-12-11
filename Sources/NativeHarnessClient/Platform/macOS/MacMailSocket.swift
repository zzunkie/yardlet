import Foundation
import os

struct LiveMailSockets: MailSocketOpening {
    static let isSupported = true

    func open(host: String, port: Int, tls: Bool) async throws -> any MailSocket {
        let socket = StreamMailSocket(host: host, port: port)
        if tls { try await socket.startTLS() }
        return socket
    }
}

final class StreamMailSocket: MailSocket, @unchecked Sendable {
    private let session: URLSession
    private let task: URLSessionStreamTask
    private let calls = MailStreamCalls()
    static let readTimeout: TimeInterval = 120

    init(host: String, port: Int) {
        session = URLSession(configuration: .ephemeral)
        task = session.streamTask(withHostName: host, port: port)
        task.resume()
    }

    func read() async throws -> Data {
        let task = task
        return try await calls.perform(onCancel: close) { finish in
            task.readData(ofMinLength: 1, maxLength: 65_536, timeout: Self.readTimeout) { data, _, error in
                finish(error.map { .failure(Self.failure($0)) } ?? .success(data ?? Data()))
            }
        }
    }

    func write(_ data: Data) async throws {
        let task = task
        try await calls.perform(onCancel: close) { (finish: @escaping @Sendable (Result<Void, Error>) -> Void) in
            task.write(data, timeout: 60) { error in
                finish(error.map { .failure(Self.failure($0)) } ?? .success(()))
            }
        }
    }

    func startTLS() async throws {
        task.startSecureConnection()
    }

    func close() {
        calls.close()
        task.cancel()
        session.invalidateAndCancel()
    }

    private static func failure(_ error: Error) -> Error {
        let code = (error as? URLError)?.code
        return switch code {
        case .timedOut?: MailSocketFailure.timedOut
        case .networkConnectionLost?, .cancelled?: MailSocketFailure.closed
        default: MailSocketFailure.unreachable(error.localizedDescription)
        }
    }
}

final class MailStreamCalls: Sendable {
    private struct State {
        var closed = false
        var nextID = 0
        var pending: [Int: @Sendable (Error) -> Void] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func perform<Value: Sendable>(
        onCancel: @escaping @Sendable () -> Void,
        _ start: (@escaping @Sendable (Result<Value, Error>) -> Void) -> Void
    ) async throws -> Value {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let once = OnceContinuation(continuation)
                let id = state.withLock { state -> Int? in
                    guard !state.closed else { return nil }
                    let id = state.nextID
                    state.nextID += 1
                    state.pending[id] = { once.resume(with: .failure($0)) }
                    return id
                }
                guard let id else {
                    once.resume(with: .failure(MailSocketFailure.closed))
                    return
                }
                start { [state] result in
                    _ = state.withLock { $0.pending.removeValue(forKey: id) }
                    once.resume(with: result)
                }
                if Task.isCancelled { onCancel() }
            }
        } onCancel: {
            onCancel()
        }
    }

    func close() {
        let failures = state.withLock { state in
            state.closed = true
            defer { state.pending = [:] }
            return Array(state.pending.values)
        }
        for fail in failures { fail(MailSocketFailure.closed) }
    }
}

final class OnceContinuation<Value: Sendable>: Sendable {
    private let continuation: OSAllocatedUnfairLock<CheckedContinuation<Value, Error>?>

    init(_ continuation: CheckedContinuation<Value, Error>) {
        self.continuation = OSAllocatedUnfairLock(initialState: continuation)
    }

    func resume(with result: Result<Value, Error>) {
        continuation.withLock { continuation in
            defer { continuation = nil }
            return continuation
        }?.resume(with: result)
    }
}
