import Foundation

struct PersonalAgentCloudTask: Identifiable, Equatable, Sendable {
    let agent: PersonalAgent
    let accountChoiceID: String
    let thread: PersonalAgentThread

    var id: String { thread.id }
}

enum SidebarCloudItem: Identifiable, Equatable, Sendable {
    case codexCloud(CodexCloudTask)
    case personalAgent(PersonalAgentCloudTask)

    var id: String {
        switch self {
        case let .codexCloud(task): "cloud:" + task.id
        case let .personalAgent(task): "dot:" + task.id
        }
    }

    var title: String {
        switch self {
        case let .codexCloud(task): task.title
        case let .personalAgent(task): task.thread.displayTitle
        }
    }

    var updatedAt: Date? {
        switch self {
        case let .codexCloud(task): task.updatedAt
        case let .personalAgent(task): task.thread.updatedAt ?? task.thread.createdAt ?? task.thread.attachedAt
        }
    }

    var status: SidebarTaskStatus? {
        switch self {
        case let .codexCloud(task):
            switch task.status {
            case .pending: .running
            case .error: .failed(message: nil)
            case .ready, .applied, nil: nil
            }
        case let .personalAgent(task):
            switch task.thread.status {
            case .active: .running
            case .systemError: .failed(message: nil)
            case .idle, .notLoaded, .unknown, nil: nil
            }
        }
    }

    var source: String {
        switch self {
        case .codexCloud: L10n.string("Codex Cloud")
        case let .personalAgent(task): task.agent.name
        }
    }

    var stateName: String? {
        switch self {
        case let .codexCloud(task):
            switch task.status {
            case .ready: L10n.string("Ready")
            case .applied: L10n.string("Applied")
            case .pending, .error, nil: status?.accessibilityName
            }
        case .personalAgent:
            status?.accessibilityName
        }
    }

    var detail: String? {
        if case let .codexCloud(task) = self { return task.environment }
        return nil
    }

    var url: URL? {
        if case let .codexCloud(task) = self { return task.url }
        return nil
    }

    static func merged(codexCloud: [CodexCloudTask], personalAgents: [PersonalAgentCloudTask]) -> [SidebarCloudItem] {
        let items = codexCloud.map(SidebarCloudItem.codexCloud) + personalAgents.map(SidebarCloudItem.personalAgent)
        return items.enumerated().sorted { a, b in
            switch (a.element.updatedAt, b.element.updatedAt) {
            case let (x?, y?) where x != y: x > y
            case (_?, nil): true
            case (nil, _?): false
            default: a.offset < b.offset
            }
        }.map(\.element)
    }

    static func matching(_ items: [SidebarCloudItem], search: String) -> [SidebarCloudItem] {
        let search = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !search.isEmpty else { return items }
        return items.filter {
            $0.title.localizedStandardContains(search) || $0.source.localizedStandardContains(search)
                || $0.detail?.localizedStandardContains(search) == true
        }
    }
}
