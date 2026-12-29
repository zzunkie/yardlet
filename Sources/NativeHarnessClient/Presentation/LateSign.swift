import Foundation

@MainActor
final class LateSign {
    private(set) var isShown = false
    private let delay: Duration
    private let draw: @MainActor (Bool) -> Void
    private var wait: Task<Void, Never>?

    init(after delay: Duration = .milliseconds(300), draw: @escaping @MainActor (Bool) -> Void) {
        self.delay = delay
        self.draw = draw
    }

    func show(_ isWaiting: Bool) {
        guard isWaiting else {
            wait?.cancel()
            wait = nil
            guard isShown else { return }
            isShown = false
            return draw(false)
        }
        guard !isShown, wait == nil else { return }
        wait = Task { [weak self, delay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            wait = nil
            isShown = true
            draw(true)
        }
    }
}
