import SwiftUI

enum FileRewindRequest: Identifiable, Equatable {
    case rewind
    case reapply(UUID)

    var id: String {
        switch self {
        case .rewind: "rewind"
        case let .reapply(recordID): recordID.uuidString
        }
    }
}

struct FileRewindReviewSheet: View {
    let request: FileRewindRequest
    let actions: TaskFileRewindActions
    let onClose: () -> Void
    var initialReview: FileRewindReview? = nil
    var initialConflict: [String] = []

    @State private var review: FileRewindReview?
    @State private var selection: Set<String> = []
    @State private var isBusy = false
    @State private var error: String?
    @State private var conflict: [String] = []
    @State private var isStale = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s8) {
            Text(title)
                .font(.parity(.body, weight: .semibold, scale: interfaceScale))
                .foregroundStyle(ParityTheme.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(.parity(.control, scale: interfaceScale))
                .foregroundStyle(ParityTheme.text2)
                .fixedSize(horizontal: false, vertical: true)
            content
            if !conflict.isEmpty { FileRewindConflictNote(paths: conflict) }
            if let error {
                Text(error)
                    .font(.parity(.caption, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.statusBad)
                    .fixedSize(horizontal: false, vertical: true)
            }
            buttons.padding(.top, ParitySpace.s8)
        }
        .padding(ParitySpace.s20)
        .frame(width: DesignRewindMetrics.sheetWidth)
        .background(ParityTheme.card)
        .onMacShortcutExit(perform: { if !isBusy { onClose() } })
        .task {
            if let initialReview { show(initialReview, conflict: initialConflict) } else { await load() }
        }
    }

    private var isReapply: Bool {
        if case .reapply = request { return true }
        return false
    }

    private var title: String {
        L10n.string(isReapply ? "Reapply the files you rewound?" : "Rewind the files this turn changed?")
    }

    private var message: String {
        L10n.string(isReapply ? "The files go back to how they were before the rewind. The conversation stays as it is."
                              : "Only the files go back to how they were before. The conversation stays as it is.")
    }

    @ViewBuilder
    private var content: some View {
        if let review {
            FileRewindReviewList(review: review, selection: $selection)
                .disabled(isBusy)
        } else if error == nil {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 60)
        }
    }

    private var buttons: some View {
        HStack(spacing: ParitySpace.s8) {
            if isStale {
                Button(L10n.string("Review again")) { Task { await load() } }
                    .designButton(.quiet)
                    .disabled(isBusy)
            }
            Spacer(minLength: 0)
            Button(L10n.string("Cancel"), action: onClose)
                .designButton(.secondary)
                .disabled(isBusy)
            Button(L10n.string(isReapply ? "Reapply" : "Rewind")) { Task { await apply() } }
                .designButton(.primary)
                .keyboardShortcut(MacShortcut.confirmDialog.binding)
                .disabled(isBusy || review == nil || selection.isEmpty || isStale || !actions.isIdle)
        }
    }

    private func show(_ value: FileRewindReview, conflict paths: [String]) {
        review = value
        selection = value.defaultSelection
        conflict = paths
        isStale = !paths.isEmpty
    }

    private func load() async {
        isBusy = true
        error = nil
        defer { isBusy = false }
        do {
            let value = switch request {
            case .rewind: try await actions.review()
            case let .reapply(recordID): try await actions.reviewReapply(recordID)
            }
            show(value, conflict: [])
        } catch {
            review = nil
            self.error = error.localizedDescription
            isStale = true
        }
    }

    private func apply() async {
        guard let review, !isBusy else { return }
        isBusy = true
        error = nil
        defer { isBusy = false }
        do {
            _ = try await actions.apply(review, selection)
            onClose()
        } catch let FileRewindError.changedSincePreview(paths) {
            conflict = paths
            isStale = true
        } catch {
            self.error = error.localizedDescription
            isStale = true
        }
    }
}

struct FileRewindConflictNote: View {
    let paths: [String]
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s4) {
            Text(L10n.string("These files changed after this list was made, so nothing was changed:"))
                .foregroundStyle(ParityTheme.warningText)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(paths, id: \.self) { path in
                Text(path).foregroundStyle(ParityTheme.text).lineLimit(1).truncationMode(.middle)
            }
        }
        .font(.parity(.caption, scale: interfaceScale))
        .padding(ParitySpace.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.hoverFill, in: RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous))
    }
}
