import Foundation

final class MailStreamCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var isClosed = false
    private var nextID = 0
    private var pending: [Int: @Sendable (Error) -> Void] = [:]

    func perform<Value: Sendable>(
        onCancel: @escaping @Sendable () -> Void,
        _ start: (@escaping @Sendable (Result<Value, Error>) -> Void) -> Void
    ) async throws -> Value {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let once = OnceContinuation(continuation)
                guard let id = add({ once.resume(with: .failure($0)) }) else {
                    once.resume(with: .failure(MailSocketFailure.closed))
                    return
                }
                start { [self] result in
                    remove(id)
                    once.resume(with: result)
                }
                if Task.isCancelled { onCancel() }
            }
        } onCancel: {
            onCancel()
        }
    }

    func close() {
        let failures = lock.withLock {
            isClosed = true
            defer { pending = [:] }
            return Array(pending.values)
        }
        for fail in failures { fail(MailSocketFailure.closed) }
    }

    private func add(_ fail: @escaping @Sendable (Error) -> Void) -> Int? {
        lock.withLock {
            guard !isClosed else { return nil }
            defer { nextID += 1 }
            pending[nextID] = fail
            return nextID
        }
    }

    private func remove(_ id: Int) {
        lock.withLock { pending[id] = nil }
    }
}

final class OnceContinuation<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?

    init(_ continuation: CheckedContinuation<Value, Error>) {
        self.continuation = continuation
    }

    func resume(with result: Result<Value, Error>) {
        lock.withLock {
            defer { continuation = nil }
            return continuation
        }?.resume(with: result)
    }
}
