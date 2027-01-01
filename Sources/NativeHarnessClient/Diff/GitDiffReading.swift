import Foundation
import YardletRemote

enum ReviewLastTurn: Equatable, Sendable {
    case notOffered
    case offered(CodexLastTurnDiff?)

    var isOffered: Bool { self != .notOffered }

    var diff: CodexLastTurnDiff? {
        if case let .offered(diff) = self { diff } else { nil }
    }

    static func transcript(
        _ entries: [TranscriptEntry], harness: HarnessKind, isRunning: Bool, workspaceURL: URL
    ) -> ReviewLastTurn {
        guard ConversationFileChangeProjection.carriesFileChanges(entries) else { return .notOffered }
        return .offered(ConversationFileChangeProjection.lastTurnDiff(
            entries: entries, harness: harness, isRunning: isRunning, workspaceURL: workspaceURL
        ))
    }
}

protocol GitDiffReading: Sendable {
    var isRemote: Bool { get }
    var mutationUnavailableReason: String? { get }
    func lastTurn() async throws -> ReviewLastTurn?
    func repositories(containing roots: [URL]) async throws -> [URL]
    func load(workspaceURL: URL, target: GitDiffTarget) async throws -> DiffSnapshot
    func recentCommits(workspaceURL: URL, limit: Int) async throws -> [GitCommitSummary]
    func baseBranch(workspaceURL: URL) async throws -> GitBaseBranch
    func repositoryRoot(workspaceURL: URL) async throws -> URL
    func fileText(workspaceURL: URL, revision: String, path: String) async throws -> String?
    func workingText(_ url: URL) async throws -> String?
    func mutate(_ action: GitMutation, workspaceURL: URL, expected: DiffSnapshot) async throws
}

extension GitDiffReading {
    func lastTurn() async throws -> ReviewLastTurn? { nil }
}

extension GitDiffService: GitDiffReading {
    nonisolated var isRemote: Bool { false }
    nonisolated var mutationUnavailableReason: String? { nil }
    func workingText(_ url: URL) async throws -> String? {
        guard let values = try? url.fileValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? 0) <= 2 * 1024 * 1024,
              let data = try? Data(contentsOf: url) else { return nil }
        return DiffLetters.file.text(data)
    }
}
