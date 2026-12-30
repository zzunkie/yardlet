import Foundation
import YardletRemote

enum RemoteReviewReader {
    static func read(_ query: RemoteReviewQuery, scope: RemoteFileScope) async -> Result<RemoteReviewResult, RemoteError> {
        guard query.isValid else { return .failure(RemoteError(.badRequest)) }
        let service = GitDiffService()
        do {
            var result = RemoteReviewResult()
            let folders = [scope.folder] + scope.otherFolders
            if query.operation == .context {
                result.workspace = shown(scope.folder)
                result.additionalRoots = scope.otherFolders.map(shown)
                return .success(result)
            }
            guard let selected = selection(query.repository, in: scope) else { return .failure(RemoteError(.notFound)) }
            if query.operation == .repositories {
                result.repositories = try await service.repositories(containing: folders)
                    .map(shown).filter { RemoteFileReader.allowsPage($0, in: scope) }
                return .success(result)
            }
            if query.operation == .text, query.revision == nil {
                guard let path = query.path else { return .failure(RemoteError(.badRequest)) }
                let file = query.repository != nil && PathRules.current.isRelative(path) ? shown(selected.appending(path: path)) : path
                let part = await RemoteFileReader.perform(in: scope) { RemoteFileReader.read(file, offset: 0, in: scope) }
                let read = try part.get()
                guard read.size <= 2 * 1024 * 1024 else { return .failure(RemoteError(.tooLarge)) }
                result.text = String(decoding: read.data, as: UTF8.self)
                return .success(result)
            }
            guard let root = try await allowedRoot(of: selected, in: scope, service: service) else {
                return .failure(RemoteError(.notAllowed))
            }
            switch query.operation {
            case .context, .repositories: break
            case .lastTurn: return .failure(RemoteError(.unavailable))
            case .root: result.root = shown(root)
            case .commits:
                result.commits = try await service.recentCommits(workspaceURL: root).map {
                    RemoteReviewCommit(id: $0.id, shortID: $0.shortID, subject: $0.subject,
                                       timestamp: RemoteJSON.milliseconds($0.date))
                }
            case .baseBranch:
                switch try await service.baseBranch(workspaceURL: root) {
                case let .found(ref): result.baseBranch = ref
                case .missing: result.baseBranch = "missing"
                case .current: result.baseBranch = "current"
                }
            case .diff:
                let target: GitDiffTarget
                switch query.target {
                case "unstaged": target = .unstaged
                case "staged": target = .staged
                case "commit":
                    guard let revision = query.revision, validHash(revision) else { return .failure(RemoteError(.badRequest)) }
                    target = .commit(revision)
                case "branch":
                    guard case let .found(base) = try await service.baseBranch(workspaceURL: root) else {
                        return .failure(RemoteError(.unavailable))
                    }
                    target = .branch(base: base)
                default: return .failure(RemoteError(.badRequest))
                }
                let snapshot = try await service.load(workspaceURL: root, target: target)
                result.text = snapshot.text
                result.truncated = snapshot.isTruncated
            case .text:
                guard let path = query.path, PathRules.current.isRelative(path),
                      !PathRules.current.names(path).contains(".."), !path.isEmpty else {
                    return .failure(RemoteError(.badRequest))
                }
                if let revision = query.revision {
                    guard revision.isEmpty || revision == "HEAD" || validHash(revision) else {
                        return .failure(RemoteError(.badRequest))
                    }
                    result.text = try await service.fileText(workspaceURL: root, revision: revision, path: path)
                }
            }
            return .success(result)
        } catch let error as GitDiffServiceError { return .failure(failure(error)) }
        catch let error as RemoteError { return .failure(error) }
        catch { return .failure(RemoteError(.unavailable)) }
    }

    static var anotherOwner: String {
        L10n.string("Git won’t open this repository because its folder belongs to another user. Review on that computer shows the command that allows it.")
    }

    static func failure(_ error: GitDiffServiceError) -> RemoteError {
        switch error {
        case .notARepository: RemoteError(.notFound)
        case .anotherOwner: RemoteError(.unavailable, anotherOwner, reason: .failed)
        case .trackedAs, .tooManyNames, .submoduleStays: RemoteError(.unavailable, error.localizedDescription, reason: .failed)
        default: RemoteError(.unavailable)
        }
    }

    static func selection(_ repository: String?, in scope: RemoteFileScope) -> URL? {
        let selected = repository.map { URL(filePath: $0) } ?? scope.folder
        guard ([scope.folder] + scope.otherFolders).contains(where: { $0.standardizedFileURL == selected.standardizedFileURL })
                || RemoteFileReader.allowsPage(shown(selected), in: scope) else { return nil }
        return selected
    }

    static func allowedRoot(of selected: URL, in scope: RemoteFileScope, service: GitDiffService) async throws -> URL? {
        let root = try await service.repositoryRoot(workspaceURL: selected)
        return RemoteFileReader.allowsPage(shown(root), in: scope) ? root : nil
    }

    private static func shown(_ url: URL) -> String { PathRules.current.shownPath(of: url) }

    private static func validHash(_ value: String) -> Bool {
        (value.count == 40 || value.count == 64) && value.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }
}
