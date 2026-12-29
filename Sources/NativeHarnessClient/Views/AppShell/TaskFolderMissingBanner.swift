import SwiftUI

private struct TaskFolderMissingNoticeKey: EnvironmentKey {
    static let defaultValue: TaskFolderMissingNotice? = nil
}

extension EnvironmentValues {
    var taskFolderMissing: TaskFolderMissingNotice? {
        get { self[TaskFolderMissingNoticeKey.self] }
        set { self[TaskFolderMissingNoticeKey.self] = newValue }
    }
}

struct TaskFolderMissingBanner: View {
    let notice: TaskFolderMissingNotice

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "folder.badge.questionmark")
                .foregroundStyle(.secondaryText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.string("Task folder not found"))
                    .font(.callout.weight(.semibold))
                Text(notice.detail)
                    .font(.caption)
                    .foregroundStyle(.secondaryText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                SentAttachmentFlow(spacing: 6, alignsTrailing: false) {
                    ForEach(notice.actions, id: \.title) { Button($0.title, action: $0.run) }
                }
                .controlSize(.small)
                .disabled(notice.isRecreating)
                .parityPointer()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(ParityTheme.subtleFill, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(ParityTheme.separator, lineWidth: 1)
        }
        .conversationColumn()
        .accessibilityElement(children: .contain)
    }
}
