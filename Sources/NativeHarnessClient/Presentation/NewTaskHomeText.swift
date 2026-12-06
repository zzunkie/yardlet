import Foundation

enum NewTaskComposerText {
    static func placeholder(harnessName: String?) -> String {
        harnessName.map { L10n.format("Ask %@ to do anything", $0) } ?? L10n.string("Describe a task…")
    }
}

enum NewTaskHeroTitleKind: Equatable {
    case build(project: String)
    case workOn(project: String)
    case noProject

    init(startsChat: Bool, workspaceURL: URL?, isInRepository: Bool, projectName: (URL) -> String) {
        guard !startsChat, let workspaceURL else { self = .noProject; return }
        let name = Self.shortened(projectName(workspaceURL))
        self = isInRepository ? .build(project: name) : .workOn(project: name)
    }

    static func shortened(_ name: String, limit: Int = 40) -> String {
        guard name.count > limit else { return name }
        let half = (limit - 1) / 2
        return String(name.prefix(half)) + "…" + String(name.suffix(limit - 1 - half))
    }

    var parts: (before: String, project: String?, after: String) {
        let sentence: String
        let project: String
        switch self {
        case .noProject: return (L10n.string("What should we build?"), nil, "")
        case let .build(name): (sentence, project) = (L10n.string("What should we build in %@?"), name)
        case let .workOn(name): (sentence, project) = (L10n.string("What should we work on in %@?"), name)
        }
        return Self.split(sentence, around: project)
    }

    static func split(_ sentence: String, around project: String) -> (before: String, project: String?, after: String) {
        guard let range = sentence.range(of: "%@") else { return (sentence, project, "") }
        return (String(sentence[..<range.lowerBound]), project, String(sentence[range.upperBound...]))
    }

    var sentence: String {
        let parts = parts
        return parts.before + (parts.project ?? "") + parts.after
    }
}
