import SwiftUI

struct TaskDeleteDialog: View {
    @State var confirmation: TaskDeleteConfirmation
    let onCancel: () -> Void
    let onDelete: (SessionRecord, TaskProviderCopy) -> Void
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s12) {
            Text(confirmation.title)
                .font(.parity(.section, scale: interfaceScale))
                .foregroundStyle(ParityTheme.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(confirmation.message)
                .font(.parity(.body, scale: interfaceScale))
                .foregroundStyle(ParityTheme.text2)
                .fixedSize(horizontal: false, vertical: true)
                .animation(nil, value: confirmation.deletesProviderCopy)
            if confirmation.offersProviderCopy {
                Toggle(confirmation.checkboxTitle, isOn: $confirmation.deletesProviderCopy)
                    .toggleStyle(.designCheckbox)
                    .font(.parity(.control, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text)
            }
            HStack(spacing: ParitySpace.s8) {
                Spacer(minLength: 0)
                Button(L10n.string("Cancel"), action: onCancel)
                    .designButton(.secondary)
                Button(L10n.string("Delete task"), role: .destructive) {
                    onDelete(confirmation.session, confirmation.providerCopy)
                }
                .designButton(.danger)
            }
            .padding(.top, ParitySpace.s8)
        }
        .padding(DesignSidebarMetrics.deleteDialogPadding)
        .frame(width: DesignSidebarMetrics.deleteDialogWidth)
        .background(ParityTheme.card)
        .onMacShortcutExit(perform: onCancel)
    }
}

struct TaskDeletePresentation: ViewModifier {
    @Binding var session: SessionRecord?
    let onDelete: (SessionRecord, TaskProviderCopy) -> Void

    func body(content: Content) -> some View {
        content.sheet(item: Binding(get: { session.map { TaskDeleteConfirmation(session: $0) } },
                                    set: { if $0 == nil { session = nil } })) { confirmation in
            TaskDeleteDialog(confirmation: confirmation, onCancel: { session = nil }) { record, copy in
                session = nil
                onDelete(record, copy)
            }
        }
    }
}
