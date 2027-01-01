import SwiftUI

struct FileRewindDock: View {
    let actions: TaskFileRewindActions
    @State private var request: FileRewindRequest?

    var body: some View {
        let state = actions.state
        let showsNotices = actions.isIdle && !state.entries.isEmpty
        VStack(alignment: .leading, spacing: ParitySpace.s8) {
            if actions.offersRewind {
                TurnChangedFilesCard(changes: state.changes, lineCounts: state.lineCounts) { request = .rewind }
            }
            if actions.isIdle {
                ForEach(state.entries) { entry in
                    FileRewindNoticeRow(entry: entry) { request = entry.reapplyRecordID.map(FileRewindRequest.reapply) }
                }
            }
        }
        .padding(.bottom, actions.offersRewind || showsNotices ? ParitySpace.s8 : 0)
        .task(id: actions.isIdle) { await actions.refresh() }
        .sheet(item: $request) { request in
            FileRewindReviewSheet(request: request, actions: actions) { self.request = nil }
        }
    }
}

struct TurnChangedFilesCard: View {
    let changes: [TurnFileChange]
    let lineCounts: [String: RewindLineCounts]
    let onRewind: () -> Void
    static let visibleRows = DesignRewindMetrics.visibleFiles
    @Environment(\.openTaskChanges) private var openTaskChanges
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: ParitySpace.s8) {
                    title.fixedSize()
                    Spacer(minLength: ParitySpace.s8)
                    buttons
                }
                VStack(alignment: .leading, spacing: ParitySpace.s4) {
                    title
                    HStack(spacing: ParitySpace.s8) { buttons }
                }
                .padding(.vertical, ParitySpace.s8)
            }
            .padding(.leading, ParitySpace.s16)
            .padding(.trailing, 10)
            .frame(minHeight: 46 * interfaceScale)
            ForEach(changes.prefix(Self.visibleRows), id: \.path) { change in
                DesignRule().padding(.horizontal, ParitySpace.s16)
                HStack(spacing: 9) {
                    Text((change.path as NSString).lastPathComponent)
                        .foregroundStyle(ParityTheme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(change.path)
                    Spacer(minLength: ParitySpace.s8)
                    if let counts = lineCounts[change.path] {
                        SessionRailInfoChange(additions: counts.additions, deletions: counts.deletions)
                            .font(.parity(.caption, weight: .medium, scale: interfaceScale))
                            .fixedSize()
                    }
                }
                .font(.parity(.control, scale: interfaceScale))
                .padding(.horizontal, ParitySpace.s16)
                .frame(minHeight: 36 * interfaceScale)
            }
            if changes.count > Self.visibleRows {
                DesignRule().padding(.horizontal, ParitySpace.s16)
                Text(L10n.format("%lld more files", Int64(changes.count - Self.visibleRows)))
                    .font(.parity(.control, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text2)
                    .padding(.horizontal, ParitySpace.s16)
                    .frame(minHeight: 36 * interfaceScale)
            }
        }
        .background(ParityTheme.card, in: RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private var title: some View {
        Text(changes.count == 1 ? L10n.string("Changed 1 file") : L10n.format("Changed %lld files", Int64(changes.count)))
            .font(.parity(.control, weight: .semibold, scale: interfaceScale))
            .foregroundStyle(ParityTheme.text)
            .lineLimit(1)
    }

    @ViewBuilder
    private var buttons: some View {
        Button(L10n.string("Rewind…"), action: onRewind)
            .designButton(.quiet, height: DesignMetrics.small)
        if let openTaskChanges {
            Button(L10n.string("View changes")) { openTaskChanges() }
                .designButton(.secondary, height: DesignMetrics.small)
        }
    }
}

struct FileRewindNoticeRow: View {
    let entry: FileRewindTimelineEntry
    let onReapply: () -> Void
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: entry.notice.kind == .reverted ? "arrow.uturn.backward" : "arrow.uturn.forward")
                .font(.system(size: 12 * interfaceScale, weight: .medium))
                .accessibilityHidden(true)
            Text(entry.notice.timelineText)
                .font(.parity(.control, scale: interfaceScale))
                .lineLimit(1)
                .help(entry.notice.paths.joined(separator: "\n"))
            if entry.reapplyRecordID != nil {
                Button(L10n.string("Reapply"), action: onReapply)
                    .designButton(.quiet, height: 26)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(ParityTheme.text2)
        .frame(minHeight: 28 * interfaceScale)
        .accessibilityElement(children: .contain)
    }
}
