import Foundation

extension NewTaskDraft {
    func project(in projects: [Project]) -> Project? {
        if let id = projectID, let match = projects.first(where: { $0.id == id }) { return match }
        guard let workspaceURL else { return nil }
        return projects.first { $0.contains(root: workspaceURL) }
    }

    func placeName(in projects: [Project]) -> String {
        if startsChat { return L10n.string("Chat (no project)") }
        if let project = project(in: projects) { return project.name }
        return workspaceURL?.lastPathComponent ?? L10n.string("Choose project")
    }
}
