import Dispatch
import Foundation
import Glibc

enum LinuxSignals {
    nonisolated(unsafe) private static var pipeWrite: Int32 = -1
    nonisolated(unsafe) private static var sources: [any DispatchSourceRead] = []

    static func handle(_ signals: [Int32], on queue: DispatchQueue, _ handler: @escaping @Sendable (Int32) -> Void) {
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { return }
        for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        _ = fcntl(ends[1], F_SETFL, fcntl(ends[1], F_GETFL) | O_NONBLOCK)
        pipeWrite = ends[1]
        let read = ends[0]
        let source = DispatchSource.makeReadSource(fileDescriptor: read, queue: queue)
        source.setEventHandler {
            var number: UInt8 = 0
            guard Glibc.read(read, &number, 1) == 1 else { return }
            handler(Int32(number))
        }
        source.resume()
        sources.append(source)
        for number in signals {
            _ = signal(number) { number in
                var byte = UInt8(truncatingIfNeeded: number)
                _ = write(LinuxSignals.pipeWrite, &byte, 1)
            }
        }
    }

    static func absorb(_ number: Int32) {
        _ = signal(number) { _ in }
    }
}
