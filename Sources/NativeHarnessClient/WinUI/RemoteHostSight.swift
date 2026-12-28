import Foundation

@MainActor
final class RemoteHostSight {
    static let interval: Duration = .seconds(10)
    private let window: WindowActivity
    private let handle: @MainActor () -> UInt64
    private let interval: Duration
    private let sight: WindowsSight
    private let sees: @MainActor (UInt64) -> Bool
    private let tell: @MainActor (Bool) -> Void
    private let id = UUID()
    private var told: Bool?
    private var watch: Task<Void, Never>?
    private var isShown = false

    init(window: WindowActivity, handle: @escaping @MainActor () -> UInt64, interval: Duration = interval,
         sight: WindowsSight = .shared, sees: @escaping @MainActor (UInt64) -> Bool = { WindowsSight.isSeen($0) },
         tell: @escaping @MainActor (Bool) -> Void) {
        self.window = window
        self.handle = handle
        self.interval = interval
        self.sight = sight
        self.sees = sees
        self.tell = tell
    }

    func show(_ shown: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        if shown {
            window.follow(id) { [weak self] in self?.look() }
            look()
        } else {
            window.unfollow(id)
            watch?.cancel()
            watch = nil
            note(false)
        }
    }

    private func look() {
        guard isShown else { return }
        let handle = handle(), isSeen = handle == 0 || window.isSeen && sees(handle)
        watch?.cancel()
        watch = nil
        note(isSeen)
        guard isSeen else { return sight.whenSeen(handle, .task, id) { [weak self] in self?.look() } }
        watch = Task { [weak self, interval] in
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled else { return }
            self?.look()
        }
    }

    private func note(_ isSeen: Bool) {
        guard isSeen != told else { return }
        told = isSeen
        tell(isSeen)
    }
}
