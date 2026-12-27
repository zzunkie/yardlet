import Observation

@MainActor
final class UnseenFacts<Facts: Equatable> {
    private(set) var value: Facts
    private(set) var reads = 0
    var onChange: @MainActor (_ isDifferent: Bool) -> Void = { _ in }
    private let read: @MainActor () -> Facts
    private var unseen = UnseenRedraws()

    init(_ value: Facts, read: @escaping @MainActor () -> Facts) {
        self.value = value
        self.read = read
    }

    func follow() {
        reads += 1
        let current = reads
        value = withObservationTracking {
            read()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.reads == current, self.unseen.mayDraw() else { return }
                self.readAgain()
            }
        }
    }

    func setPaused(_ paused: Bool) {
        if unseen.setPaused(paused) { readAgain() }
    }

    private func readAgain() {
        let before = value
        follow()
        onChange(value != before)
    }
}
