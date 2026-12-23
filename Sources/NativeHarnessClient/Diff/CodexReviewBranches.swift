import Foundation

struct CodexReviewBranches: Equatable, Sendable {
    var names: [String] = []
    var base: String?

    init(names: [String] = [], base: GitBaseBranch = .missing) {
        self.names = names
        guard case let .found(reference) = base else {
            self.base = names.first
            return
        }
        let name = reference.replacingOccurrences(of: "refs/heads/", with: "")
            .replacingOccurrences(of: "refs/remotes/", with: "")
        self.base = names.contains(name) ? name : names.first
    }

    static func read(in workspaceURL: URL, service: GitDiffService = GitDiffService()) async -> CodexReviewBranches {
        CodexReviewBranches(names: (try? await service.branches(workspaceURL: workspaceURL)) ?? [],
                            base: (try? await service.baseBranch(workspaceURL: workspaceURL)) ?? .missing)
    }
}
