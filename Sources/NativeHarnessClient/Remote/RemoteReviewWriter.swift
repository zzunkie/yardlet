import Foundation
import YardletRemote

enum RemoteReviewWriter {
    static func write(_ change: RemoteReviewChange, confirmed: Bool, scope: RemoteFileScope,
                      authorize: @Sendable () throws -> Void) async -> RemoteError? {
        guard change.isValid else { return RemoteError(.badRequest) }
        guard change.action != .discard || confirmed else { return RemoteError(.notAllowed, reason: .confirmation) }
        let service = GitDiffService()
        do {
            guard let selected = RemoteReviewReader.selection(change.repository, in: scope) else {
                return RemoteError(.notFound)
            }
            guard let root = try await RemoteReviewReader.allowedRoot(of: selected, in: scope, service: service) else {
                return RemoteError(.notAllowed)
            }
            let mutation: GitMutation = switch change.action {
            case .stage: .stage
            case .unstage: .unstage
            case .discard: .discard
            }
            let current = try await service.load(workspaceURL: root, target: mutation == .unstage ? .staged : .unstaged)
            guard !current.isEmpty, !current.isTruncated,
                  RemoteReviewChange.fingerprint(current.text) == change.expected else { return changed }
            try await service.mutate(mutation, workspaceURL: root, expected: current, authorizing: authorize)
            return nil
        } catch GitDiffServiceError.changedSinceReview {
            return changed
        } catch let error as GitDiffServiceError {
            return RemoteReviewReader.failure(error)
        } catch let error as RemoteError {
            return error
        } catch {
            return RemoteError(.unavailable)
        }
    }

    private static let changed = RemoteError(.notAllowed, "The changes differ from the ones reviewed", reason: .changing)
}
