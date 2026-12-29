import Foundation

struct TaskSuggestionActions {
    var resolution: @MainActor (String) -> TaskSuggestionResolution?
    var progress: @MainActor (String) -> TaskSuggestionStore.Progress? = { _ in nil }
    var start: @MainActor (ConversationTaskSuggestion) -> Void
    var doHere: @MainActor (ConversationTaskSuggestion) -> Void = { _ in }
    var optionsContext: @MainActor (ConversationTaskSuggestion) -> (any TaskSuggestionOptionsSource)? = { _ in nil }
    var optionsUnavailable: String? = nil
    var startPlace: @MainActor (ConversationTaskSuggestion) -> TaskSuggestionStartPlace = {
        TaskSuggestionStartPlace(startsInWorktree: $0.startsInNewWorktree)
    }
    var dismiss: @MainActor (String) -> Void
    var openTask: (@MainActor (UUID) -> Void)?
    var canOpenTask: @MainActor (UUID) -> Bool = { _ in false }
}

struct TaskSuggestionStartPlace: Equatable {
    var label: String? = nil
    var startsInWorktree: Bool
    var settings: String? = nil

    var words: [String] {
        [label, startsInWorktree ? L10n.string("In a worktree") : nil].compactMap { $0 }
    }

    var line: String { summary(tldr: nil) }

    func summary(tldr: String?) -> String {
        (words + [settings, tldr].compactMap { $0 }).joined(separator: " · ")
    }
}

enum TaskSuggestionList {
    static func countText(_ count: Int) -> String {
        count == 1 ? L10n.string("1 suggested task") : L10n.format("%lld suggested tasks", count)
    }

    static func shownRows(
        _ rows: [(ConversationTaskSuggestion, TaskSuggestionResolution?)]
    ) -> [(ConversationTaskSuggestion, TaskSuggestionResolution?)] {
        let shown = rows.filter { $0.1?.outcome != .dismissed }
        return shown.count == 1 && shown[0].1?.outcome == .sentHere ? [] : shown
    }
}
