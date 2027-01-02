import SwiftUI

struct FilesDesignFileBar<MoreMenu: View>: View {
    let relativePath: String
    let saveStatus: WorkspaceFileSaveStatus
    let isDirty: Bool
    let canEdit: Bool
    let isSaving: Bool
    let hasConflict: Bool
    let autoSaveEnabled: Bool
    let showsViewToggle: Bool
    let fileView: WorkspaceFileView
    let allowsPreview: Bool
    let onSelectView: (WorkspaceFileView) -> Void
    let onSave: () -> Void
    let onRevert: () -> Void
    @ViewBuilder let moreMenu: () -> MoreMenu

    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        HStack(spacing: 6) {
            breadcrumb
            statusOrManualActions
            Spacer(minLength: 6)
            if showsViewToggle {
                DesignSegments(
                    label: L10n.string("File view"),
                    options: [WorkspaceFileView.preview, WorkspaceFileView.source],
                    selection: Binding(get: { allowsPreview ? fileView : .source }, set: { onSelectView($0) })
                ) { view in
                    view == .preview ? L10n.string("View") : L10n.string("File source", fallback: "Source")
                }
                .disabled(!allowsPreview)
                .scaleEffect(0.92, anchor: .trailing)
            }
            Menu(content: moreMenu) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13 * scale, weight: .medium))
                    .foregroundStyle(ParityTheme.text2)
                    .frame(width: 28 * scale, height: 28 * scale)
                    .contentShape(Circle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .parityPointer()
            .help(L10n.string("More"))
            .accessibilityLabel(L10n.string("More"))
        }
        .font(.parity(.control, scale: scale))
        .foregroundStyle(ParityTheme.text)
        .padding(.leading, 20)
        .padding(.trailing, 12)
        .frame(height: 38 * scale)
        .background {
            if isDirty && canEdit && !hasConflict {
                Button(L10n.string("Save"), action: onSave)
                    .keyboardShortcut("s", modifiers: .command)
                    .hidden()
                    .accessibilityHidden(true)
            }
        }
    }

    private var breadcrumb: some View {
        let split = TaskChangedFilesProjection.nameAndFolder(of: relativePath)
        return HStack(spacing: 6) {
            if let folder = split.folder {
                Text(folder)
                    .foregroundStyle(ParityTheme.text2)
                    .lineLimit(1)
                    .truncationMode(.head)
                Image(systemName: "chevron.right")
                    .font(.system(size: 8 * scale, weight: .bold))
                    .foregroundStyle(ParityTheme.text2)
                    .accessibilityHidden(true)
            }
            Text(split.name)
                .fontWeight(.medium)
                .foregroundStyle(ParityTheme.text)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    @ViewBuilder
    private var statusOrManualActions: some View {
        if hasConflict || saveStatus == .paused {
            Text(L10n.string("Save paused"))
                .foregroundStyle(ParityTheme.text2)
                .padding(.leading, 6)
                .lineLimit(1)
                .fixedSize()
        } else if !autoSaveEnabled && isDirty && canEdit {
            HStack(spacing: 6) {
                Button(L10n.string("Save"), action: onSave)
                    .designButton(.primary, height: DesignButtonMetrics.mini)
                    .disabled(isSaving)
                Button(L10n.string("Revert"), action: onRevert)
                    .designButton(.quiet, height: DesignButtonMetrics.mini)
                    .disabled(isSaving)
            }
            .padding(.leading, 6)
        } else if saveStatus == .saving {
            Text(L10n.string("Saving…"))
                .foregroundStyle(ParityTheme.text2)
                .padding(.leading, 6)
                .lineLimit(1)
                .fixedSize()
        } else if saveStatus == .saved || (autoSaveEnabled && !isDirty && canEdit) {
            Text(L10n.string("Saved"))
                .foregroundStyle(ParityTheme.text2)
                .padding(.leading, 6)
                .lineLimit(1)
                .fixedSize()
        }
    }
}
