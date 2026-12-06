import SwiftUI

struct TaskAccountMoveNotice {
    let accountName: String
    var waitsFor: AccountMoveBlocker = .turn
    let cancel: @MainActor () -> Void
}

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
            Label(text, systemImage: "person.crop.circle")
                .foregroundStyle(.secondary)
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

    private var text: String {
        let name = notice.accountName
        return switch notice.waitsFor {
        case .turn: L10n.format("Moving to %@ after this turn", name)
        case .request: L10n.format("Moving to %@ once its request is answered", name)
        case .messages: L10n.format("Moving to %@ once the message on its way is delivered", name)
        case .shellCommand: L10n.format("Moving to %@ when its shell command ends", name)
        case .backgroundWork: L10n.format("Moving to %@ when its background work ends", name)
        case .agents: L10n.format("Moving to %@ when the agents it runs finish", name)
        case .edit: L10n.format("Moving to %@ once you finish editing the message", name)
        case .otherChange: L10n.format("Moving to %@ when the change under way ends", name)
        }
    }
}
