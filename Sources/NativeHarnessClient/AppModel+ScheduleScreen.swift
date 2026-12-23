import Foundation

extension AppModel {
    func scheduledTaskContext() -> ScheduledTaskContext {
        ScheduledTaskContext(
            task: { [weak self] id in self?.store.sessions.first { $0.id == id } },
            projectName: { [weak self] schedule in
                let destination = schedule.destination
                if let project = self?.projects.project(id: destination.projectID) { return project.name }
                if let path = destination.workspacePath {
                    return ProjectSidebarPresentation.abbreviatedPath(for: URL(filePath: path))
                }
                return L10n.string("Chat (no project)")
            },
            accountName: { [weak self] schedule in
                guard let self else { return nil }
                let harness = schedule.destination.harness
                let choices = connections.choices(for: [harness], includingMoving: true)
                let id = schedule.destination.accountID ?? connections.selection[harness]
                    ?? AccountChoice.nativeID(for: harness)
                return choices.first { $0.id == id }?.title
            },
            usage: { [weak self] schedule in self?.tokenUsage(ofSchedule: schedule.id) })
    }

    func continuedTaskTitles(_ schedules: [ScheduledTask]) -> [UUID: String] {
        let targets = Set(schedules.compactMap { $0.destination.mode == .continueTask ? $0.destination.targetTaskID : nil })
        guard !targets.isEmpty else { return [:] }
        var titles: [UUID: String] = [:]
        for session in store.sessions where targets.contains(session.id) { titles[session.id] = session.title }
        return titles
    }

    func newScheduleDraft(projectID: UUID? = nil) -> ScheduleDraft {
        let place: ScheduleDraft.Place
        if let projectID, projects.project(id: projectID) != nil {
            place = .project(projectID)
        } else {
            place = projects.projects.first { !$0.isHidden }.map { .project($0.id) } ?? .chat
        }
        let harness = runtimeSelections.newTaskDescriptors.first { $0.isPrimaryCodingHarness }?.id
            ?? runtimeSelections.newTaskDescriptors.first?.id
        return ScheduleDraft(now: scheduledTasks.now(), place: place, harness: harness,
                             accountID: harness.flatMap { connections.selection[$0] })
    }
}
