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
