import Foundation
import YardletRemote

struct TaskWorktreeLayout: Equatable, Sendable {
    let rootURL: URL

    static let branchPrefix = "yardlet/"

    static func live(homeURL: URL = FileManager.default.homeDirectoryForCurrentUser) -> TaskWorktreeLayout {
        TaskWorktreeLayout(
            rootURL: homeURL
                .appending(path: YardletProduct.storageDirectoryName, directoryHint: .isDirectory)
                .appending(path: "worktrees", directoryHint: .isDirectory)
        )
    }

    func worktreeURL(repositoryFolder: String, name: String) -> URL {
        rootURL.appending(path: repositoryFolder, directoryHint: .isDirectory)
            .appending(path: name, directoryHint: .isDirectory)
    }

    func worktreeURL(containing workspaceURL: URL) -> URL? {
        let root = ProjectSidebarPresentation.normalizedPath(for: rootURL)
        let path = ProjectSidebarPresentation.normalizedPath(for: workspaceURL)
        guard let relative = PathRules.current.relativePath(of: path, in: root) else { return nil }
        let components = relative.split(separator: "/", omittingEmptySubsequences: true)
        guard components.count >= 2 else { return nil }
        return worktreeURL(repositoryFolder: String(components[0]), name: String(components[1]))
    }

    func shareWorktree(_ one: URL, _ other: URL) -> Bool {
        guard let one = worktreeURL(containing: one), let other = worktreeURL(containing: other) else { return false }
        return Project.isSamePath(one, other)
    }
}

enum TaskWorktreeNaming {
    static let maximumLength = 40
    private static let maximumWords = 5
    private static let trailingFillers: Set<String> = [
        "a", "an", "and", "at", "by", "for", "from", "in", "into", "of", "on", "or", "the", "to", "with"
    ]

    static func slug(from text: String, fallback: String = "task") -> String {
        let line = text.split(whereSeparator: \.isNewline)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map(String.init) ?? ""
        let latin = line.applyingTransform(.toLatin, reverse: false) ?? line
        let plain = (latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin).lowercased()
        var words = Array(plain
            .split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
            .prefix(maximumWords))
        while words.count > 1, let last = words.last, trailingFillers.contains(String(last)) {
            words.removeLast()
        }
        var slug = ""
        for word in words {
            let candidate = slug.isEmpty ? String(word) : slug + "-" + word
            if candidate.count > maximumLength {
                if slug.isEmpty { slug = String(word.prefix(maximumLength)) }
                break
            }
            slug = candidate
        }
        guard !slug.isEmpty else { return fallback }
        return PathRules.current.isWindows && PathRules.isReadAsAnotherNameOnWindows(slug) ? "\(fallback)-\(slug)" : slug
    }

    static func candidates(for slug: String, limit: Int = 50) -> [String] {
        [slug] + (2...max(2, limit)).map { "\(slug)-\($0)" }
    }
}

struct TaskWorktree: Equatable, Sendable {
    let workspaceURL: URL
    let worktreeURL: URL
    let sourceURL: URL
    let branch: String
    let baseCommit: String
    var largeFilesLeftAsPointers = 0

    var origin: WorkspaceGitOrigin {
        WorkspaceGitOrigin(originWorkspacePath: ProjectSidebarPresentation.normalizedPath(for: sourceURL),
                           worktreeName: worktreeURL.lastPathComponent, branch: branch)
    }
}

enum TaskWorktreeError: LocalizedError, Equatable, Sendable {
    case notARepository
    case noCommits
    case missingFolder(String)
    case timedOut
    case gitIsTooOld
    case gitFailed(String)

    var errorDescription: String? {
        switch self {
        case .notARepository:
            L10n.string("The folder isn't in a Git repository, so it can't have a worktree.")
        case .noCommits:
            L10n.string("The repository has no commits yet, so a worktree can't be made from it.")
        case let .missingFolder(folder):
            L10n.format("“%@” isn't in the repository's committed files, so the new worktree doesn't have it.", folder)
        case .timedOut:
            L10n.string("Git didn't finish in time.")
        case .gitIsTooOld: GitFailureWords.tooOld
        case let .gitFailed(message):
            L10n.format("Couldn't create the worktree: %@", message)
        }
    }
}

enum TaskWorktreeCleanup: Equatable, Sendable {
    case removed
    case keptUncommittedChanges
    case keptUnmergedCommits(branch: String?)
    case keptSubmoduleCommits(String)
    case failed(String)
    case untouched
}

enum TaskWorktreeRestoration: Equatable, Sendable {
    case recreated
    case recreatedBeside(leftovers: String)
    case notNeeded
    case repositoryMissing(String)
    case branchMissing(String?)
    case failed(String)
}
