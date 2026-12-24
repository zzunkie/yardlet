import Foundation
import YardletRemote

extension AppModelRemoteBridge {
    func fileRewind(taskID: String, action: RemoteFileRewindAction, pointID: String?, receipt: String?,
                    confirmed: Bool, permit: RemoteFileWritePermit? = nil) async -> Result<RemoteFileRewind, RemoteError> {
        guard let model, let session = session(taskID), session.harness == .claudeCode else {
            return .failure(RemoteError(.notFound))
        }
        do {
            var value = RemoteFileRewind()
            switch action {
            case .points:
                value.points = try await model.loadClaudeFilePoints(in: session).suffix(200).map {
                    .init(id: $0.id, text: String($0.text.prefix(500)))
                }
                return .success(value)
            case .preview:
                guard let pointID else { return .failure(RemoteError(.badRequest)) }
                let preview = try await model.previewClaudeFiles(pointID: pointID, in: session)
                guard safeFiles(preview.result.filesChanged, session: session) else {
                    return .failure(RemoteError(.notAllowed))
                }
                remoteFilePreviews[taskID] = preview
                value = remoteRewindResult(preview.result, session: session)
                value.receipt = preview.id.uuidString
            case .restore:
                guard confirmed, let permit, permit.isValid, let preview = remoteFilePreviews[taskID], preview.id.uuidString == receipt,
                      preview.result.filesChanged != nil,
                      safeFiles(preview.result.filesChanged, session: session) else {
                    return .failure(RemoteError(.notAllowed))
                }
                remoteFilePreviews[taskID] = nil
                let result = try await model.restoreClaudeFiles(preview, authorizing: {
                    guard permit.isValid else { throw RemoteError(.notAllowed) }
                })
                guard safeFiles(result.filesChanged, session: session) else { return .failure(RemoteError(.notAllowed)) }
                value = remoteRewindResult(result, session: session)
            }
            return .success(value)
        } catch let error as RemoteError {
            return .failure(error)
        } catch {
            return .failure(Self.rewindRefusal(error))
        }
    }

    static func rewindRefusal(_ error: any Error) -> RemoteError {
        guard case let HarnessAdapterError.capabilityUnavailable(words) = error, !words.isEmpty else {
            return RemoteError(.unavailable, L10n.string("File restore is unavailable."), reason: .failed)
        }
        return RemoteError(.unavailable, String(words.prefix(500)), reason: .failed)
    }

    private func safeFiles(_ files: [String]?, session: SessionRecord) -> Bool {
        guard let files else { return true }
        return files.count <= 500 && files.allSatisfy { RemoteFileReader.relativePath($0, in: session.workspaceURL) != nil }
    }

    private func remoteRewindResult(_ result: HarnessFileRewindResult, session: SessionRecord) -> RemoteFileRewind {
        var value = RemoteFileRewind()
        value.canRewind = result.canRewind
        value.files = result.filesChanged?.compactMap { RemoteFileReader.relativePath($0, in: session.workspaceURL) }
        value.insertions = result.insertions; value.deletions = result.deletions
        value.skippedLinks = result.skippedLinks; value.inFlight = result.inFlight
        return value
    }
}
