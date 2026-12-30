import Foundation

enum ConversationWorkDisclosure {
    static func lineStartsOpen(_ item: ConversationItem, choice: Bool? = nil, isLiveThought: Bool = false) -> Bool {
        if isLiveThought { return item.phase == .failed || (choice ?? true) }
        if case let .tool(tool) = item.kind, tool.drawsView { return choice ?? true }
        return item.phase == .failed || choice == true
    }

    struct Opening: Equatable {
        let failures: Set<String>
        let workWasOpened: Bool

        init(_ items: [ConversationItem], putAway: Set<String>, workWasOpened: Bool = false) {
            failures = ConversationWorkDisclosure.failures(in: items).subtracting(putAway)
            self.workWasOpened = workWasOpened
        }

        func startsOpen(_ choice: Bool?) -> Bool { !failures.isEmpty || (choice ?? workWasOpened) }
    }

    static func groupStartsOpen(_ items: [ConversationItem], turnIsRunning: Bool, workWasOpened: Bool,
                                choice: Bool? = nil, putAway: Set<String> = []) -> Bool {
        Opening(items, putAway: putAway, workWasOpened: workWasOpened).startsOpen(choice)
    }

    static func liveLineStartsOpen(_ items: [ConversationItem], choice: Bool?, putAway: Set<String> = []) -> Bool {
        Opening(items, putAway: putAway).startsOpen(choice)
    }

    static func failures(in items: [ConversationItem]) -> Set<String> {
        Set(items.lazy.filter { $0.phase == .failed }.map(\.id))
    }
}

@MainActor
final class ConversationDisclosureChoices {
    private var choices: [String: Bool] = [:]
    private var putAway: [String: Set<String>] = [:]

    func choice(_ key: String?) -> Bool? {
        key.flatMap { choices[$0] }
    }

    func record(_ key: String?, isOpen: Bool) {
        guard let key else { return }
        choices[key] = isOpen
    }

    func record(_ key: String?, isOpen: Bool, of items: [ConversationItem]) {
        guard let key else { return }
        choices[key] = isOpen
        putAway[key] = isOpen ? nil : ConversationWorkDisclosure.failures(in: items)
    }

    func putAway(_ key: String?) -> Set<String> { key.flatMap { putAway[$0] } ?? [] }

    static func runKey(_ items: [ConversationItem]) -> String? {
        (items.first { ConversationWorkSummary.category(of: $0) != nil } ?? items.first).map { "run:" + $0.id }
    }
}
