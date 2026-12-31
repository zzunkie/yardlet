import Foundation

@MainActor
struct RailActions {
    let chips: ComposerOptionChips
    var isOnHost = false
    var openURL: @MainActor (URL) -> Void = { _ in }
    var openFile: @MainActor (URL) -> Void = { _ in }
    var openInItsApp: @MainActor (URL) -> Void = { _ in }
    var reveal: (@MainActor (URL) -> Void)?
    var openChanges: (@MainActor () -> Void)?
    var openBrowserTab: (@MainActor (UUID) -> Void)?
    var openHostBrowser: @MainActor () -> Void = {}
    var chooseAccount: (@MainActor () -> Void)?
    var checkUsage: (@MainActor () -> Void)?
    var chooseOption: @MainActor (_ id: String, _ value: String, _ apply: ComposerApplyPath) -> Void = { _, _, _ in }
    var compact: ContextUsageDetails.Compact?
    var setConnector: @MainActor (UUID, Bool) -> Void = { _, _ in }
    var signInConnector: (@MainActor (UUID) -> Void)?
    var refreshConnectors: (@MainActor () async -> Void)?
    var manageConnectors: (@MainActor (_ adding: Bool) -> Void)?
    var suggestions: TaskSuggestionActions?
    var openTask: @MainActor (UUID) -> Void = { _ in }
    var openDetail: (@MainActor (TaskSideDetail) -> Void)?
    var answers: RailAnswers?
    var stopAgent: (@MainActor (SessionRailAgents.Agent) -> Void)?
    var stopTask: (@MainActor (HarnessActivity) -> Void)?
    var stopTerminal: (@MainActor (CodexBackgroundTerminal) -> Void)?
    var stopEverything: (@MainActor () -> Void)?
    var openSchedule: (@MainActor (UUID) -> Void)?
    var pullRequest: RailPullRequestActions?
    var otherPullRequest: (@MainActor (TaskPullRequest) -> RailPullRequestActions?)?

    func opening(_ detail: TaskSideDetail) -> (@MainActor () -> Void)? {
        guard let openDetail else { return nil }
        if isOnHost {
            guard case .subtask = detail else { return nil }
        }
        return { openDetail(detail) }
    }
}
