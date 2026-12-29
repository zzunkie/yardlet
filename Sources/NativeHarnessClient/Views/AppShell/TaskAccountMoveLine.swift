import SwiftUI

private struct TaskAccountMoveNoticeKey: EnvironmentKey {
    static let defaultValue: TaskAccountMoveNotice? = nil
}

extension EnvironmentValues {
    var taskAccountMove: TaskAccountMoveNotice? {
        get { self[TaskAccountMoveNoticeKey.self] }
        set { self[TaskAccountMoveNoticeKey.self] = newValue }
    }
}

struct TaskAccountMoveLine: View {
    let notice: TaskAccountMoveNotice

    var body: some View {
        HStack(spacing: 8) {
            Label(notice.text, systemImage: "person.crop.circle")
                .foregroundStyle(.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
            Button(L10n.string("Cancel"), action: notice.cancel)
                .buttonStyle(.borderless)
                .foregroundStyle(.primary)
                .fixedSize()
                .parityPointer()
                .accessibilityLabel(L10n.string("Cancel account change"))
            Spacer(minLength: 0)
        }
        .font(.caption)
        .conversationColumn(alignment: .leading)
    }
}
