import SwiftUI

struct UnsavedFilesComposerBanner: View {
    let filePaths: [String]
    let isSaving: Bool
    let onSaveAndSend: () -> Void
    let onSendAnyway: () -> Void
    let onCancel: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 13 * scale, weight: .medium))
                .foregroundStyle(.warningTint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.parity(.control, weight: .semibold, scale: scale))
                    .foregroundStyle(ParityTheme.text)
                if !namesLine.isEmpty {
                    Text(namesLine)
                        .font(.parity(.caption, scale: scale))
                        .foregroundStyle(ParityTheme.text2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 8)
            Button(L10n.string("Cancel"), action: onCancel)
                .designButton(.quiet, height: DesignMetrics.small)
                .disabled(isSaving)
            Button(L10n.string("Send Anyway"), action: onSendAnyway)
                .designButton(.secondary, height: DesignMetrics.small)
                .disabled(isSaving)
            Button(L10n.string("Save and Send"), action: onSaveAndSend)
                .designButton(.primary, height: DesignMetrics.small)
                .disabled(isSaving)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(ParityTheme.card, in: RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous)
                .strokeBorder(ParityTheme.separator, lineWidth: 1)
        }
        .help(filePaths.joined(separator: "\n"))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private var title: String {
        filePaths.count == 1
            ? L10n.string("1 unsaved file")
            : L10n.format("%lld unsaved files", Int64(filePaths.count))
    }

    private var namesLine: String {
        filePaths.prefix(3).map { URL(filePath: $0).lastPathComponent }.joined(separator: ", ")
    }

    func attachedAboveComposer() -> some View {
        self
            .conversationColumn()
            .padding(.top, 6)
    }
}
