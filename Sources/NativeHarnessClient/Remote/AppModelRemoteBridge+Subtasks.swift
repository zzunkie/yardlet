import Foundation
import YardletRemote

extension AppModelRemoteBridge {
    func subtask(taskID: String, activityID: String, stop: Bool) async -> Result<RemoteSubtaskTranscript, RemoteError> {
        guard let model, let session = session(taskID), session.harness == .claudeCode else {
            return .failure(RemoteError(.notFound))
        }
        do {
            if stop {
                try await model.stopClaudeSubtask(activityID: activityID, from: session)
                return .success(RemoteSubtaskTranscript())
            }
            let snapshot = try await model.readClaudeSubtask(activityID: activityID, from: session)
            let presentation = TranscriptConversationProjection.presentation(from: snapshot.entries, harness: .claudeCode,
                status: .ready, latestTurnIsComplete: false)
            var turns: [RemoteTurn] = []
            let hasEarlier = snapshot.isTruncated || presentation.turns.count > 10
            for turn in presentation.turns.suffix(10).reversed() {
                var full = RemoteConversationProjection.Full()
                if let make = subtaskPreviewMaker {
                    let pictures = (turn.prompt + turn.notices + turn.work + turn.answers).flatMap { item -> [RemotePicture] in
                        switch item.kind {
                        case let .userMessage(_, images): return images.compactMap(\.url).map(RemotePicture.address)
                        case .tool: return RemoteConversationProjection.bodyPictures(item, workspaceURL: session.workspaceURL)
                        default: return []
                        }
                    }.filter { picture in
                        guard case let .address(url) = picture else { return true }
                        return url.scheme == "data" || (url.isFileURL
                            && RemoteFileReader.relativePath(url.path(percentEncoded: false), in: session.workspaceURL) != nil)
                    }
                    for picture in Set(pictures).prefix(8) {
                        guard let url = await picture.url() else { continue }
                        if let data = await make(url, RemoteImagePreviews.maximumSide) { full.previews[picture] = data }
                    }
                }
                let remote = RemoteConversationProjection.turn(turn, harness: .claudeCode,
                    workspaceURL: session.workspaceURL, full: full)
                turns.append(remote)
            }
            guard model.matchingSession(session) != nil, self.session(taskID) != nil else {
                return .failure(RemoteError(.notFound))
            }
            return .success(RemoteSubtaskTranscript.window(
                RemoteConversation(turns: turns.reversed(), hasEarlier: hasEarlier),
                omittedItemText: L10n.string("This part of the task is too large to show here.")))
        } catch { return .failure(RemoteError(.internal, error.localizedDescription, reason: .failed)) }
    }
}
