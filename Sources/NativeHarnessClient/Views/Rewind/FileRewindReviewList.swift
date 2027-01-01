import SwiftUI

struct FileRewindReviewList: View {
    let review: FileRewindReview
    @Binding var selection: Set<String>
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s8) {
            if review.files.isEmpty {
                Text(L10n.string("No files to change."))
                    .font(.parity(.control, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text2)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(review.files) { file in row(file) }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 34 * 7 * interfaceScale)
                .fixedSize(horizontal: false, vertical: review.files.count <= 7)
            }
            if !review.skipped.isEmpty { skipped }
        }
        .padding(.top, ParitySpace.s4)
    }

    @ViewBuilder
    private func row(_ file: FileRewindReview.File) -> some View {
        HStack(spacing: 10) {
            if review.supportsFileSelection {
                Toggle(isOn: Binding(get: { selection.contains(file.path) },
                                     set: { if $0 { selection.insert(file.path) } else { selection.remove(file.path) } })) {
                    name(file.path, .control)
                }
                .toggleStyle(.designCheckbox)
            } else {
                Image(systemName: "doc.text")
                    .font(.system(size: 12.5 * interfaceScale))
                    .foregroundStyle(ParityTheme.text2)
                    .frame(width: 17)
                    .accessibilityHidden(true)
                name(file.path, .control)
            }
            Spacer(minLength: ParitySpace.s8)
            Text(file.note)
                .font(.parity(.caption, scale: interfaceScale))
                .foregroundStyle(file.unselectedReason == nil ? ParityTheme.text2 : ParityTheme.warningText)
                .lineLimit(1)
                .fixedSize()
        }
        .frame(minHeight: 34 * interfaceScale)
        .help(file.path)
    }

    private func name(_ path: String, _ type: ParityType) -> some View {
        let parts = FileRewindReview.nameAndFolder(path)
        return HStack(spacing: ParitySpace.s8) {
            Text(parts.name)
                .foregroundStyle(ParityTheme.text)
                .layoutPriority(1)
            if let folder = parts.folder {
                Text(folder)
                    .foregroundStyle(ParityTheme.text2)
                    .truncationMode(.head)
            }
        }
        .font(.parity(type, scale: interfaceScale))
        .lineLimit(1)
    }

    private var skipped: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s4) {
            Text(L10n.string(review.skipped.count == 1 ? "This file stays as it is:" : "These files stay as they are:"))
                .foregroundStyle(ParityTheme.text2)
            ForEach(review.skipped, id: \.path) { item in
                HStack(spacing: ParitySpace.s8) {
                    name(item.path, .caption)
                    Spacer(minLength: ParitySpace.s8)
                    Text(item.reason.words).foregroundStyle(ParityTheme.text2).lineLimit(1).fixedSize()
                }
                .help(item.path)
            }
        }
        .font(.parity(.caption, scale: interfaceScale))
        .padding(.top, ParitySpace.s4)
    }
}
