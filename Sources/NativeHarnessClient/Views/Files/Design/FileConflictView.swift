import SwiftUI

struct FileConflictView: View {
    let conflict: WorkspaceFileConflict
    let onSelectChoice: (Int, FileMergeChoice) -> Void
    let onCompareAll: (() -> Void)?
    let onSave: () -> Void
    let onDiscard: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if conflict.isMissingOnDisk {
                    missingOptions
                } else if let merge = conflict.merge {
                    ForEach(merge.conflicts) { item in
                        conflictSection(item)
                    }
                }
                actionsRow
            }
            .foregroundStyle(ParityTheme.text)
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 24)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Resolve file conflict"))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(headline)
                .font(.parity(.section, weight: .bold, scale: scale))
                .foregroundStyle(ParityTheme.text)
            Text(summary)
                .font(.parity(.control, scale: scale))
                .lineSpacing(4)
                .foregroundStyle(ParityTheme.text2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 2)
    }

    private var headline: String {
        if conflict.isMissingOnDisk {
            return L10n.string("This file was removed on disk")
        }
        if let author = conflict.authorName, !author.isEmpty {
            return L10n.format("%@ also edited this file", author)
        }
        return L10n.string("This file changed on disk")
    }

    private var summary: String {
        if conflict.isMissingOnDisk {
            return L10n.string("Your edits are preserved as a draft. Choose whether to save your copy or discard your edits.")
        }
        let count = conflict.merge?.conflicts.count ?? 1
        let part1 = count == 1
            ? L10n.string("1 place overlaps. Choose what to keep to save.")
            : L10n.format("%lld places overlap. Choose what to keep to save.", Int64(count))
        guard conflict.autoMergedCount > 0 else { return part1 }
        let part2 = conflict.autoMergedCount == 1
            ? L10n.string("1 non-overlapping change was kept.")
            : L10n.format("%lld non-overlapping changes were kept.", Int64(conflict.autoMergedCount))
        return part1 + " " + part2
    }

    private var missingOptions: some View {
        let selected = conflict.choices[0] ?? .mine
        return VStack(alignment: .leading, spacing: 10) {
            optionCard(
                title: L10n.string("Keep mine"),
                harness: nil,
                preview: conflict.mineText,
                isSelected: selected == .mine
            ) { onSelectChoice(0, .mine) }
            optionCard(
                title: L10n.string("Discard my edits"),
                harness: nil,
                preview: nil,
                isSelected: selected == .disk
            ) { onSelectChoice(0, .disk) }
        }
    }

    private func conflictSection(_ item: FileMergeConflict) -> some View {
        let selected = conflict.choices[item.id] ?? .mine
        let diskLabel = conflict.authorName.map { L10n.format("Keep %@'s", $0) }
            ?? L10n.string("Keep what's on disk")
        return VStack(alignment: .leading, spacing: 10) {
            Text(locationLabel(for: item))
                .font(.parity(.caption, weight: .medium, scale: scale))
                .foregroundStyle(ParityTheme.text2)
            optionCard(
                title: L10n.string("Keep mine"),
                harness: nil,
                preview: previewText(item.mineText),
                isSelected: selected == .mine
            ) { onSelectChoice(item.id, .mine) }
            optionCard(
                title: diskLabel,
                harness: conflict.authorHarness,
                preview: previewText(item.diskText),
                isSelected: selected == .disk
            ) { onSelectChoice(item.id, .disk) }
            optionCard(
                title: L10n.string("Keep both"),
                harness: nil,
                preview: nil,
                isSelected: selected == .both
            ) { onSelectChoice(item.id, .both) }
        }
    }

    private func optionCard(
        title: String,
        harness: HarnessKind?,
        preview: String?,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                DesignRadioMark(isOn: isSelected)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        if let harness {
                            HarnessIdentityIcon(harness: harness, size: 15)
                        }
                        Text(title)
                            .font(.parity(.control, weight: .medium, scale: scale))
                            .foregroundStyle(ParityTheme.text)
                    }
                    if let preview, !preview.isEmpty {
                        Text(preview)
                            .font(.parity(.body, scale: scale))
                            .foregroundStyle(ParityTheme.text)
                            .lineSpacing(5)
                            .lineLimit(8)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(isSelected ? ParityTheme.selectedFill : ParityTheme.card,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .parityPointer()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var actionsRow: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            if !conflict.isMissingOnDisk, let onCompareAll {
                Button(L10n.string("Compare all"), action: onCompareAll)
                    .designButton(.secondary)
            }
            if conflict.isMissingOnDisk && conflict.choices[0] == .disk {
                Button(L10n.string("Discard my edits"), role: .destructive, action: onDiscard)
                    .designButton(.danger)
            } else {
                Button(L10n.string("Save"), action: onSave)
                    .designButton(.primary)
            }
        }
        .padding(.top, 4)
    }

    private func locationLabel(for item: FileMergeConflict) -> String {
        let lineText = item.startLine == item.endLine
            ? L10n.format("Line %lld", Int64(item.startLine))
            : L10n.format("Lines %lld–%lld", Int64(item.startLine), Int64(item.endLine))
        if let heading = item.contextHeading, !heading.isEmpty {
            return "\(heading) › \(lineText)"
        }
        return lineText
    }

    private func previewText(_ raw: String) -> String {
        raw.isEmpty ? L10n.string("(Removed)") : raw
    }
}
