import SwiftUI
import YardletRemote

struct RemoteTaskNoticeLines: View {
    let notices: RemoteTaskNotices
    var harness: HarnessKind = .claudeCode
    let cancelAccountMove: @MainActor () -> Void

    var body: some View {
        if let error = notices.error {
            TranscriptErrorCard(harness: harness, message: error, recoverable: true)
                .conversationColumn()
        }
        if let path = notices.missingFolder {
            TaskFolderMissingBanner(notice: TaskFolderMissingNotice(
                missing: TaskFolderMissing(path: path, worktreeBranch: notices.worktreeBranch),
                isRecreating: true, recreateWorktree: {}))
        }
        if case let provider = notices.providerNotices, ProviderNoticeLines.showsAnything(provider) {
            ProviderNoticeLines(notices: provider)
        }
        if let move = notices.accountMoveNotice(cancel: cancelAccountMove) { TaskAccountMoveLine(notice: move) }
    }
}
