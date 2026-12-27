import Foundation
import Observation

@MainActor
final class ShownPullRequests {
    private let read: @MainActor () -> [TaskPullRequestTarget]
    private let show: @MainActor ([TaskPullRequestTarget]) -> Void
    private var shown: [TaskPullRequestTarget] = []

    init(read: @escaping @MainActor () -> [TaskPullRequestTarget], show: @escaping @MainActor ([TaskPullRequestTarget]) -> Void) {
        self.read = read
        self.show = show
    }

    func follow() {
        let targets = withObservationTracking(read) { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        guard targets != shown else { return }
        shown = targets
        show(targets)
    }
}
