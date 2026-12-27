import Foundation

@MainActor
final class WindowsClipboardClearing {
    typealias Sleep = @MainActor (Duration) async throws -> Void

    static let firstPause: Duration = .milliseconds(100)
    static let longestPause: Duration = .seconds(10)

    private let after: Duration
    private let sleep: Sleep
    private let clear: @MainActor (UInt32) -> Bool
    private var pending: UInt32?
    private var isDue = false
    private var work: Task<Void, Never>?

    init(after: Duration, sleep: @escaping Sleep = { try await Task.sleep(for: $0) }, clear: @escaping @MainActor (UInt32) -> Bool) {
        self.after = after
        self.sleep = sleep
        self.clear = clear
    }

    var isPending: Bool { pending != nil }

    func start(_ number: UInt32) {
        pending = number
        isDue = false
        run(after: after)
    }

    func tryAgainNow() {
        guard pending != nil, isDue else { return }
        run(after: nil)
    }

    func finish(_ clear: @MainActor (UInt32) -> Bool) {
        guard let number = pending, clear(number) else { return }
        pending = nil
        work?.cancel()
        work = nil
    }

    private func run(after delay: Duration?) {
        work?.cancel()
        work = Task { [weak self, sleep] in
            if let delay { do { try await sleep(delay) } catch { return } }
            var pause = Self.firstPause
            while !Task.isCancelled, let self, let number = self.pending {
                self.isDue = true
                guard !self.clear(number) else {
                    self.pending = nil
                    return
                }
                do { try await sleep(pause) } catch { return }
                pause = min(pause * 2, Self.longestPause)
            }
        }
    }
}
