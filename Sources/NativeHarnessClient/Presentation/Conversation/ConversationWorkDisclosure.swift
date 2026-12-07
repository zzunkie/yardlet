import Foundation

enum ConversationWorkDisclosure {
    static func lineStartsOpen(_ item: ConversationItem, choice: Bool? = nil, isLiveThought: Bool = false) -> Bool {
        if isLiveThought { return item.phase == .failed || (choice ?? true) }
        if case let .tool(tool) = item.kind, tool.drawsView { return choice ?? true }
        return item.phase == .failed || choice == true
    }

    static func groupStartsOpen(_ items: [ConversationItem], turnIsRunning: Bool, workWasOpened: Bool,
                                choice: Bool? = nil) -> Bool {
        groupHasFailure(items) || (choice ?? workWasOpened)
    }

    static func liveLineStartsOpen(_ items: [ConversationItem], choice: Bool?) -> Bool {
        groupHasFailure(items) || choice == true
    }

    static func groupHasFailure(_ items: [ConversationItem]) -> Bool {
        items.contains { $0.phase == .failed }
    }
}

@MainActor
final class ConversationDisclosureChoices {
    private var choices: [String: Bool] = [:]

    func choice(_ key: String?) -> Bool? {
        key.flatMap { choices[$0] }
    }

    func record(_ key: String?, isOpen: Bool) {
        guard let key else { return }
        choices[key] = isOpen
    }

    static func runKey(_ items: [ConversationItem]) -> String? {
        (items.first { ConversationWorkSummary.category(of: $0) != nil } ?? items.first).map { "run:" + $0.id }
    }
}
