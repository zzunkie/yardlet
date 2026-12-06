import Foundation

enum ApprovalWait {
    @TaskLocal static var record: Record?
    @TaskLocal static var clock: (any PersonWaitClock)?
    @TaskLocal static var callStarted: ContinuousClock.Instant?

    final class Record: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Unanswered?

        var unanswered: Unanswered? { lock.withLock { value } }

        func note(_ unanswered: Unanswered) {
            lock.withLock { value = unanswered }
        }
    }

    struct Unanswered: Equatable, Sendable {
        var cardStays: Duration?
    }

    static func whilePersonReads<T>(isolation: isolated (any Actor)? = #isolation, _ wait: () async throws -> T) async rethrows -> T {
        let clock = clock
        clock?.personWaitBegan()
        defer { clock?.personWaitEnded() }
        return try await wait()
    }
}

protocol PersonWaitClock: AnyObject, Sendable {
    func personWaitBegan()
    func personWaitEnded()
}
