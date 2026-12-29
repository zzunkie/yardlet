import Foundation

@MainActor
final class RedrawPace {
    nonisolated static let shortest = Duration.milliseconds(50)
    nonisolated static let longest = Duration.milliseconds(500)
    nonisolated static let behind = Duration.seconds(5)
    private static var resting: [Resting] = []

    private struct Resting {
        weak var pace: RedrawPace?
    }

    private let clock = ContinuousClock()
    private let shortest: Duration
    private let longest: Duration
    private let least: Duration
    private let isBehind: @MainActor () -> Bool
    private var ended: ContinuousClock.Instant?
    private var pause: Duration
    private var waiting: Task<Void, Never>?
    private var held: (@MainActor () -> Void)?

    init(from shortest: Duration = shortest, to longest: Duration = longest, after least: Duration = .zero,
         isBehind: @escaping @MainActor () -> Bool = { false }) {
        self.shortest = shortest
        self.longest = longest
        self.least = least
        self.isBehind = isBehind
        pause = shortest
    }

    nonisolated static func pause(after drawing: Duration, from shortest: Duration = shortest,
                                  to longest: Duration = longest) -> Duration {
        min(longest, max(shortest, drawing * 3))
    }

    static func catchUp() {
        let paces = resting.compactMap(\.pace)
        resting = []
        for pace in paces { pace.goOn() }
    }

    func draw(_ body: () -> Void) {
        stopWaiting()
        let began = clock.now
        body()
        let ended = clock.now
        pause = Self.pause(after: ended - began, from: shortest, to: longest)
        self.ended = ended
    }

    func drawSoon(_ body: @escaping @MainActor () -> Void) {
        guard waiting == nil else { return }
        WindowCover.shared.noteDrawing()
        let rests = isBehind()
        let left = max(least, ended.map { (rests ? max(pause, Self.behind) : pause) - (clock.now - $0) } ?? .zero)
        guard left > .zero else { return body() }
        held = body
        if rests { rest() }
        waiting = Task { [weak self] in
            try? await Task.sleep(for: left)
            guard !Task.isCancelled else { return }
            self?.drawHeld()
        }
    }

    func forget() {
        stopWaiting()
        ended = nil
    }

    static func rests(of pace: RedrawPace) -> Int { resting.count { $0.pace === pace } }

    private func rest() {
        Self.resting.removeAll { $0.pace == nil || $0.pace === self }
        Self.resting.append(Resting(pace: self))
    }

    private func goOn() {
        guard waiting != nil else { return }
        if isBehind() { rest() } else { drawHeld() }
    }

    private func drawHeld() {
        let body = held
        stopWaiting()
        body?()
    }

    private func stopWaiting() {
        waiting?.cancel()
        (waiting, held) = (nil, nil)
    }
}
