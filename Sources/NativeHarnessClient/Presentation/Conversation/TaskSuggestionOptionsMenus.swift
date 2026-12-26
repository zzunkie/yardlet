import Foundation

struct TaskSuggestionOptionsMenus {
    struct Item: Identifiable {
        var id: String
        var title: String
        var isChosen: Bool
        var isEnabled = true
    }

    struct Account {
        var title: String
        var items: [Item]
    }

    struct Place {
        var title: String
        var startsAsChat: Bool
        var projects: [Item]
    }

    enum Run: Equatable {
        case choosable(inWorktree: Bool)
        case localOnly
    }

    struct Preparation {
        var id: AnyHashable
        var run: @MainActor () async -> Void
    }

    var parentLabel: String?
    var harness: HarnessKind
    var harnesses: [HarnessKind]
    var chooseHarness: (HarnessKind) -> Void
    var account: Account?
    var chooseAccount: (String) -> Void = { _ in }
    var place: Place
    var choosePlace: (String?) -> Void
    var chooseFolder: ((_ done: @escaping () -> Void) -> Void)? = nil
    var run: Run?
    var chooseWorktree: (Bool) -> Void = { _ in }
    var options: ComposerSessionOptions
    var pick: (ComposerSessionChoice) -> Void
    var canStart: Bool
    var startConfirmation: ComposerPermissionSlot.Confirmation? = nil
    var start: (Bool) -> Void
    var loadModels: Preparation? = nil
    var checkAccounts: Preparation? = nil
}

@MainActor
protocol TaskSuggestionOptionsSource {
    func menus() -> TaskSuggestionOptionsMenus
}
