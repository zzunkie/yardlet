import Foundation

enum TaskProjectMove {
    struct Options: Equatable, Sendable {
        var destinations: [Project] = []
        var removableFrom: Project?
        var canMakeProject = false

        static let none = Options()

        var isEmpty: Bool { destinations.isEmpty && removableFrom == nil && !canMakeProject }

        func allows(_ destination: Project?) -> Bool {
            guard let destination else { return removableFrom != nil }
            return destinations.contains { $0.id == destination.id }
        }
    }

    struct Command: Identifiable, Equatable, Sendable {
        enum Target: Equatable, Sendable {
            case project(Project)
            case chats
            case newProject
        }

        let target: Target
        let title: String

        var destination: Project? {
            if case let .project(project) = target { return project }
            return nil
        }

        var id: String {
            switch target {
            case let .project(project): "move-to-project-\(project.id.uuidString)"
            case .chats: "move-to-chats"
            case .newProject: "move-to-new-project"
            }
        }
    }

    static func options(for session: SessionRecord, visibleProjects: [Project], projects: [Project]) -> Options {
        let current = ProjectProjection.project(for: session, in: projects)
        let destinations = visibleProjects.filter { !$0.isHidden && $0.id != current?.id }
        let canMakeProject = current == nil && !destinations.contains { $0.contains(root: session.workspaceURL) }
        return Options(destinations: destinations, removableFrom: current, canMakeProject: canMakeProject)
    }

    static var moveTitle: String { L10n.string("Move to project") }

    static var chatsTitle: String { L10n.string("Move to Chats") }

    static var newProjectTitle: String { L10n.string("New project") }

    static var newProjectCommandTitle: String { L10n.string("Move to new project") }

    static func projectName(for session: SessionRecord) -> String {
        SessionTitleProjection.titleUnderProject(session, projectNames: [session.workspaceURL.lastPathComponent])
    }

    static func commands(_ options: Options) -> [Command] {
        options.destinations.map { Command(target: .project($0), title: L10n.format("Move to project: %@", $0.name)) }
            + (options.canMakeProject ? [Command(target: .newProject, title: newProjectCommandTitle)] : [])
            + (options.removableFrom == nil ? [] : [Command(target: .chats, title: chatsTitle)])
    }

    static func additionalRoots(for session: SessionRecord, in project: Project?) -> [String] {
        additionalRoots(for: session.workspaceURL, origin: session.originWorkspaceURL, in: project)
    }

    static func additionalRoots(for folder: URL, origin: URL?, in project: Project?) -> [String] {
        guard let project else { return [] }
        let standIn = origin.flatMap { project.contains(root: $0) ? $0 : nil }
        return project.roots
            .filter { root in
                !Project.isSamePath(root, folder)
                    && !(standIn.map { Project.isSamePath(root, $0) } ?? false)
            }
            .map { ProjectSidebarPresentation.normalizedPath(for: $0) }
    }

    static func moved(_ session: SessionRecord, to project: Project?) -> SessionRecord {
        var copy = session
        copy.assignProject(project?.id, additionalRoots: additionalRoots(for: session, in: project))
        return copy
    }
}

struct NewProjectRequest: Identifiable, Equatable {
    let session: SessionRecord
    let name: String
    let primaryRoot: URL
    let otherRoots: [URL]

    init(session: SessionRecord, name: String, primaryRoot: URL? = nil, otherRoots: [URL] = []) {
        self.session = session
        self.name = name
        self.primaryRoot = Project.canonical(primaryRoot ?? session.workspaceURL)
        self.otherRoots = otherRoots.map(Project.canonical)
    }

    var id: UUID { session.id }

    func canRemove(_ root: URL) -> Bool {
        !Project.isSamePath(root, primaryRoot) && !Project.isSamePath(root, session.workspaceURL)
    }
}
