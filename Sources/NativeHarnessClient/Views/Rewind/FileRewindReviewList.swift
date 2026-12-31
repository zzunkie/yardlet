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
                    name(file.path)
                }
                .toggleStyle(.designCheckbox)
            } else {
                Image(systemName: "doc.text")
                    .font(.system(size: 12.5 * interfaceScale))
                    .foregroundStyle(ParityTheme.text2)
                    .frame(width: 17)
                    .accessibilityHidden(true)
                name(file.path)
            }
            Spacer(minLength: ParitySpace.s8)
            Text(Self.note(for: file))
                .font(.parity(.caption, scale: interfaceScale))
                .foregroundStyle(file.unselectedReason == nil ? ParityTheme.text2 : ParityTheme.warningText)
                .lineLimit(1)
                .fixedSize()
        }
        .frame(minHeight: 34 * interfaceScale)
        .help(file.path)
    }

    private func name(_ path: String) -> some View {
        let parts = Self.nameAndFolder(path)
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
        .font(.parity(.control, scale: interfaceScale))
        .lineLimit(1)
    }

    static func nameAndFolder(_ path: String) -> (name: String, folder: String?) {
        guard let slash = path.lastIndex(where: { $0 == "/" || $0 == "\\" }), slash != path.startIndex else { return (path, nil) }
        return (String(path[path.index(after: slash)...]), String(path[..<slash]))
    }

    private var skipped: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s4) {
            Text(L10n.string(review.skipped.count == 1 ? "This file stays as it is:" : "These files stay as they are:"))
                .foregroundStyle(ParityTheme.text2)
            ForEach(review.skipped, id: \.path) { item in
                HStack(spacing: ParitySpace.s8) {
                    Text(item.path).foregroundStyle(ParityTheme.text).lineLimit(1).truncationMode(.head)
                    Spacer(minLength: ParitySpace.s8)
                    Text(Self.reason(item.reason)).foregroundStyle(ParityTheme.text2).lineLimit(1).fixedSize()
                }
                .help(item.path)
            }
        }
        .font(.parity(.caption, scale: interfaceScale))
        .padding(.top, ParitySpace.s4)
    }

    static func note(for file: FileRewindReview.File) -> String {
        switch file.unselectedReason {
        case .changedAfterward: return L10n.string("Changed after this turn")
        case .anotherTaskRanAlongside: return L10n.string("Another task worked here too")
        case nil: break
        }
        switch file.action {
        case .restore: return L10n.string("Modified")
        case .remove: return L10n.string("Will be deleted")
        case .recreate: return L10n.string("Will come back")
        }
    }

    static func reason(_ reason: RewindSkipReason) -> String {
        switch reason {
        case .symbolicLink: L10n.string("Link")
        case .outsideWorkspace: L10n.string("Outside the task folder")
        case .tooLargeNewFile, .tooLargeFile: L10n.string("Too large to keep")
        case .notAFile: L10n.string("Not a file")
        case .unreadable: L10n.string("Earlier version not kept")
        case .harnessUnsupported: L10n.string("Changed by a command")
        }
    }
}
