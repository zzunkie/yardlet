import Foundation

enum GitDiffScope: String, CaseIterable, Codable, Sendable {
    case unstaged, staged, commit, branch
    case lastTurn

    var displayName: String {
        switch self {
        case .unstaged: L10n.string("Unstaged")
        case .staged: L10n.string("Staged")
        case .commit: L10n.string("Commit")
        case .branch: L10n.string("Branch")
        case .lastTurn: L10n.string("Last turn")
        }
    }

    var emptyTitle: String {
        switch self {
        case .unstaged: L10n.string("No unstaged changes")
        case .staged: L10n.string("No staged changes")
        case .commit: L10n.string("No changes in this commit")
        case .branch: L10n.string("No branch changes")
        case .lastTurn: L10n.string("No changes in the last turn")
        }
    }

    static func offered(includingLastTurn: Bool) -> [GitDiffScope] {
        allCases.filter { $0 != .lastTurn || includingLastTurn }
    }
}

struct DiffReviewPreferences: Codable, Equatable {
    var scope: GitDiffScope = .unstaged
    var selectedPaths: [GitDiffScope: String] = [:]
    var commit: String?
    var repositoryPath: String?
    var rendersMarkdown: Bool?

    var selectedPath: String? {
        get { selectedPaths[scope] }
        set { selectedPaths[scope] = newValue }
    }

    mutating func resolveRepository(among repositories: [URL], workspaceURL: URL) -> URL {
        guard repositories.count > 1 else {
            repositoryPath = nil
            return repositories.first ?? workspaceURL
        }
        if let match = repositories.first(where: { $0.path(percentEncoded: false) == repositoryPath }) {
            return match
        }
        repositoryPath = nil
        return repositories[0]
    }

    mutating func resolveCommit(among commits: [GitCommitSummary]) -> GitCommitSummary? {
        if let match = commits.first(where: { $0.id == commit }) { return match }
        commit = nil
        return commits.first
    }
}
