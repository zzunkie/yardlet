import Dispatch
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

    func chunks(until exit: ProcessExit) -> AsyncStream<Data> {
        let (stream, continuation) = AsyncStream<Data>.makeStream()
        let reader = PipeReader(self)
        reader.start({ continuation.yield($0) }, atEnd: { continuation.finish() })
        exit.whenEnded(after: PipeOutput.leftoverTime) {
            reader.stop()
            continuation.finish()
        }
        return stream
    }
}

final class PipeReader: @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()
    private var isReading = false
    private var isStopped = false

    init(_ handle: FileHandle) { self.handle = handle }

    func start(_ chunk: @escaping @Sendable (Data) -> Void, atEnd end: @escaping @Sendable () -> Void) {
        handle.readabilityHandler = { [self] handle in
            let mayRead = lock.withLock {
                isReading = !isStopped
                return isReading
            }
            guard mayRead else { return }
            let data = handle.availableData
            let wasStopped = lock.withLock {
                isReading = false
                return isStopped
            }
            guard !wasStopped else { return close() }
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                end()
                return
            }
            chunk(data)
        }
    }

    func stop() {
        handle.readabilityHandler = nil
        let mayClose = lock.withLock {
            defer { isStopped = true }
            return !isStopped && !isReading
        }
        if mayClose { close() }
    }

    private func close() {
        #if os(Windows)
        Thread.detachNewThread { [handle] in try? handle.close() }
        #endif
    }
}

final class PipeOutput: @unchecked Sendable {
    static let leftoverTime: Duration = .seconds(2)

    private static let deadlines = DispatchQueue(label: "Yardlet pipe output deadlines")

    private let reader: PipeReader
    private let lock = NSLock()
    private var data = Data()
    private var hasEnded = false
    private var waiter: (@Sendable (Data) -> Void)?

    init(reading handle: FileHandle, limit: Int = .max) {
        reader = PipeReader(handle)
        reader.start({ [self] chunk in
            let isFull = lock.withLock {
                data.append(chunk)
                return data.count >= limit
            }
            if isFull, end() { stop() }
        }, atEnd: { [self] in end() })
    }

    convenience init(reading handle: FileHandle, until exit: ProcessExit, limit: Int = .max) {
        self.init(reading: handle, limit: limit)
        exit.whenEnded(after: Self.leftoverTime) { [self] in
            end()
            stop()
        }
    }

    func finish(within grace: Duration) async -> Data {
        await withCheckedContinuation { continuation in
            guard !whenRead({ continuation.resume(returning: $0) }) else { return }
            Self.deadlines.asyncAfter(deadline: .now() + grace / .seconds(1)) { [self] in
                if end() { stop() }
            }
        }
    }

    func whole() async -> Data {
        await withCheckedContinuation { continuation in whenRead { continuation.resume(returning: $0) } }
    }

    func wholeBlockingThread() -> Data {
        let semaphore = DispatchSemaphore(value: 0)
        whenRead { _ in semaphore.signal() }
        semaphore.wait()
        return lock.withLock { data }
    }

    func stop() { reader.stop() }

    @discardableResult
    private func whenRead(_ action: @escaping @Sendable (Data) -> Void) -> Bool {
        let read: Data? = lock.withLock {
            if !hasEnded { waiter = action }
            return hasEnded ? data : nil
        }
        if let read { action(read) }
        return read != nil
    }

    @discardableResult
    private func end() -> Bool {
        let (isFirst, waiter, read) = lock.withLock {
            defer { hasEnded = true; self.waiter = nil }
            return (!hasEnded, self.waiter, data)
        }
        waiter?(read)
        return isFirst
    }
}
