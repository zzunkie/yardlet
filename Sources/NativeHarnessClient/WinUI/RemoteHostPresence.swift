import Foundation

@MainActor
final class WindowActivity {
    private(set) var isActive = false
    private(set) var isSeen = true
    private(set) var isCovered = false
    private(set) var isAway = false
    var isInView: Bool { isSeen && !isAway }
    var isUncovered: @MainActor () -> Bool = { true }
    private var followers: [UUID: @MainActor () -> Void] = [:]

    func note(isActive: Bool) {
        guard isActive != self.isActive else { return }
        self.isActive = isActive
        if isActive { isCovered = false }
        tell()
    }

    func note(isSeen: Bool) {
        guard isSeen != self.isSeen else { return }
        self.isSeen = isSeen
        tell()
    }

    func note(isAway: Bool) {
        guard isAway != self.isAway else { return }
        self.isAway = isAway
        isCovered = false
        tell()
    }

    func followSight() {
        WindowsSight.shared.follow(self) { [weak self] in self?.note(isAway: WindowsSight.shared.isAway) }
    }

    func look() {
        let covered = isInView && !isUncovered()
        guard covered != isCovered else { return }
        isCovered = covered
        tell()
    }

    func stopLooking() {
        guard isCovered else { return }
        isCovered = false
        tell()
    }

    private func tell() {
        for changed in Array(followers.values) { changed() }
    }

    func follow(_ id: UUID, changed: @escaping @MainActor () -> Void) { followers[id] = changed }

    func unfollow(_ id: UUID) { followers[id] = nil }
}

@MainActor
final class RemoteHostPresence {
    struct State: Equatable {
        var isPresent = false
        var isInFront = false
    }

    static let idleLimit: Double = 120
    static let checkInterval: Duration = .seconds(30)

    private let window: WindowActivity
    private let interval: Duration
    private let idleSeconds: @MainActor () -> Double
    private let isAway: @MainActor () -> Bool
    private let tell: @MainActor (State) -> Void
    private let id = UUID()
    private var told = State()
    private var watch: Task<Void, Never>?
    private var isShown = false

    init(window: WindowActivity, interval: Duration = checkInterval,
         idleSeconds: @escaping @MainActor () -> Double = { WindowsIdleTime.seconds },
         isAway: @escaping @MainActor () -> Bool = { WindowsSight.shared.isAway },
         tell: @escaping @MainActor (State) -> Void) {
        self.window = window
        self.interval = interval
        self.idleSeconds = idleSeconds
        self.isAway = isAway
        self.tell = tell
    }

    func show(_ shown: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        if shown {
            window.follow(id) { [weak self] in self?.update() }
        } else {
            window.unfollow(id)
        }
        update()
    }

    private func update() {
        watch?.cancel()
        watch = nil
        read()
        guard isShown, window.isActive else { return }
        watch = Task { [weak self, interval] in
            while true {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                self.read()
            }
        }
    }

    private func read() {
        let isInFront = isShown && window.isActive && !isAway()
        let state = State(isPresent: isInFront && idleSeconds() < Self.idleLimit, isInFront: isInFront)
        guard state != told else { return }
        told = state
        tell(state)
    }
}
