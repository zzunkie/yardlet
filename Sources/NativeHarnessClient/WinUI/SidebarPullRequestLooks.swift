import Foundation

@MainActor
final class SidebarPullRequestLooks {
    private let model: AppModel
    private let tasksInView: @MainActor () -> [UUID]
    private let screen = UUID()
    private var waiting: Task<Void, Never>?
    private var drawn: Drawn?
    private var isEnded = false

    struct Drawn: Equatable {
        struct Place: Equatable {
            let folder: URL
            let conversation: String?
            let isWorking: Bool
        }

        let rows: [[String]]
        let places: [String: Place]

        init(rows: [[String]], sessions: [SessionRecord]) {
            self.rows = rows
            let listed = Set(rows.joined())
            var places: [String: Place] = [:]
            for session in sessions {
                let key = SidebarRowKey.task(session.id)
                guard listed.contains(key) else { continue }
                places[key] = Place(folder: session.workspaceURL, conversation: session.providerSessionID,
                                    isWorking: session.status == .running || session.status == .waitingForApproval)
            }
            self.places = places
        }
    }

    init(model: AppModel, tasksInView: @escaping @MainActor () -> [UUID]) {
        self.model = model
        self.tasksInView = tasksInView
    }

    func rowsDrawn(_ rows: [[String]]) {
        let next = Drawn(rows: rows, sessions: model.store.sessions)
        guard next != drawn else { return }
        drawn = next
        rowsChanged()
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
