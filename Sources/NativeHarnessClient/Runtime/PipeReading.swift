import Foundation

extension FileHandle {
    func readChunks(_ chunk: @escaping @Sendable (Data) -> Void, atEnd end: @escaping @Sendable () -> Void = {}) {
        readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                end()
                return
            }
            chunk(data)
        }
    }

    func readChunks(into continuation: AsyncStream<Data>.Continuation) {
        readChunks({ continuation.yield($0) }, atEnd: { continuation.finish() })
    }
}

final class PipeOutput: @unchecked Sendable {
    private static let deadlines = DispatchQueue(label: "Yardlet pipe output deadlines")

    private let handle: FileHandle
    private let lock = NSLock()
    private var data = Data()
    private var hasEnded = false
    private var waiter: CheckedContinuation<Data, Never>?

    init(reading handle: FileHandle) {
        self.handle = handle
        handle.readChunks({ [self] chunk in lock.withLock { data.append(chunk) } }, atEnd: { [self] in end() })
    }

    func finish(within grace: Duration) async -> Data {
        await withCheckedContinuation { continuation in
            let isRead = lock.withLock {
                if !hasEnded { waiter = continuation }
                return hasEnded
            }
            guard !isRead else { return continuation.resume(returning: lock.withLock { data }) }
            Self.deadlines.asyncAfter(deadline: .now() + grace / .seconds(1)) { [self] in
                if end() { stop() }
            }
        }
    }

    func stop() { handle.readabilityHandler = nil }

    @discardableResult
    private func end() -> Bool {
        let (isFirst, waiter, read) = lock.withLock {
            defer { hasEnded = true; self.waiter = nil }
            return (!hasEnded, self.waiter, data)
        }
        waiter?.resume(returning: read)
        return isFirst
    }
}
