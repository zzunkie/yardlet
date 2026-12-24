import Foundation

extension RemoteHostModel {
    func fileRewindActions(taskID: String, session: SessionRecord) -> ConversationRewindActions {
        ConversationRewindActions(
            beginCodexEdit: { _ in }, beginClaudeEdit: { _ in }, cancelEdit: {},
            loadFilePoints: { try await self.filePoints(in: taskID) },
            previewFiles: { try await self.previewFiles($0, in: taskID, session: session) },
            restoreFiles: { try await self.restoreFiles($0, in: taskID) }, confirmsRestore: true)
    }
}
