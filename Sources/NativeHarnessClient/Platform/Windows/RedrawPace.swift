import Foundation

@MainActor
final class RedrawPace {
    nonisolated static let shortest = Duration.milliseconds(50)
    nonisolated static let longest = Duration.milliseconds(500)
    private let clock = ContinuousClock()
    private var ended: ContinuousClock.Instant?
    private var pause = RedrawPace.shortest
    private var waiting: Task<Void, Never>?

    nonisolated static func pause(after drawing: Duration, from shortest: Duration = shortest,
                                  to longest: Duration = longest) -> Duration {
        min(longest, max(shortest, drawing * 3))
    }

    func draw(_ body: () -> Void) {
        waiting?.cancel()
        waiting = nil
        let began = clock.now
        body()
        let ended = clock.now
        pause = Self.pause(after: ended - began)
        self.ended = ended
    }

    func drawSoon(_ body: @escaping @MainActor () -> Void) {
        guard waiting == nil else { return }
        let left = ended.map { pause - (clock.now - $0) } ?? .zero
        guard left > .zero else { return body() }
        waiting = Task { [weak self] in
            try? await Task.sleep(for: left)
            guard !Task.isCancelled else { return }
            self?.waiting = nil
            body()
        }
    }
}
