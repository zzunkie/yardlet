import Foundation

@MainActor
final class SidebarPullRequestLooks {
    private let model: AppModel
    private let tasksInView: @MainActor () -> [UUID]
    private let screen = UUID()
    private var waiting: Task<Void, Never>?
    private var isEnded = false

    init(model: AppModel, tasksInView: @escaping @MainActor () -> [UUID]) {
        self.model = model
        self.tasksInView = tasksInView
    }

    func rowsChanged() {
        guard waiting == nil else { return }
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self else { return }
            self.waiting = nil
            self.look()
        }
    }

    func end() {
        isEnded = true
        model.pullRequests.showHome([], screen: screen)
    }

    private func look() {
        guard !isEnded else { return }
        let inView = Set(tasksInView())
        let targets = model.store.sessions.filter { inView.contains($0.id) }.map { TaskPullRequestTarget(session: $0) }
        model.pullRequests.showHome(targets, screen: screen)
    }
}
