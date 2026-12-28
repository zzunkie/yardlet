import Foundation

struct DiffReviewReading: Equatable, Sendable {
    static let lastTurnByteLimit = 2 * 1024 * 1024
    static let commitLimit = 50

    var snapshot = DiffSnapshot(lines: [], isTruncated: false)
    var target: GitDiffTarget?
    var emptyTitle: String?
    var commits: [GitCommitSummary]?
    var commit: String?
    var root: URL?

    static func read(
        _ review: DiffReviewPreferences, in repository: URL, using reading: any GitDiffReading,
        listed: @MainActor @Sendable ([GitCommitSummary]) -> Void = { _ in }
    ) async throws -> DiffReviewReading {
        var read = DiffReviewReading()
        read.commit = review.commit
        switch review.scope {
        case .unstaged:
            read.target = .unstaged
        case .staged:
            read.target = .staged
        case .commit:
            let commits = try await reading.recentCommits(workspaceURL: repository, limit: commitLimit)
            try Task.checkCancellation()
            await listed(commits)
            var resolved = review
            let commit = resolved.resolveCommit(among: commits)
            read.commits = commits
            read.commit = resolved.commit
            read.target = commit.map { .commit($0.id) }
            if commit == nil { read.emptyTitle = L10n.string("No commits") }
        case .branch:
            switch try await reading.baseBranch(workspaceURL: repository) {
            case let .found(base): read.target = .branch(base: base)
            case .missing: read.emptyTitle = L10n.string("No base branch")
            case .current: read.emptyTitle = L10n.string("On the base branch")
            }
        case .lastTurn:
            break
        }
        if let target = read.target {
            try Task.checkCancellation()
            async let besideDiff = reading.isRemote ? root(of: repository, using: reading) : nil
            read.snapshot = try await reading.load(workspaceURL: repository, target: target)
            if !read.snapshot.isEmpty {
                read.root = reading.isRemote ? await besideDiff : await root(of: repository, using: reading)
            }
        }
        try Task.checkCancellation()
        return read
    }

    private static func root(of repository: URL, using reading: any GitDiffReading) async -> URL? {
        try? await reading.repositoryRoot(workspaceURL: repository)
    }

    static func lastTurn(_ diff: CodexLastTurnDiff?) async -> DiffReviewReading {
        guard let diff else { return DiffReviewReading(emptyTitle: L10n.string("No turns yet")) }
        let snapshot = await Task.detached(priority: .userInitiated) {
            let parsed = UnifiedDiffParser().parse(diff.text, byteLimit: lastTurnByteLimit)
            return DiffSnapshot(lines: parsed.lines, isTruncated: parsed.isTruncated || diff.isTruncated)
        }.value
        return DiffReviewReading(snapshot: snapshot)
    }
}

extension DiffSnapshot {
    var countsTitle: String {
        guard !isEmpty else { return L10n.string("No changes") }
        let counts = L10n.format(fileCount == 1 ? "%d file · +%d −%d" : "%d files · +%d −%d", fileCount, additionCount, deletionCount)
        return isTruncated ? L10n.format("%@ or more", counts) : counts
    }
}
