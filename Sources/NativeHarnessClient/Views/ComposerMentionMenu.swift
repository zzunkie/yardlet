import SwiftUI

struct ComposerMentionMenu: View {
    let choices: ComposerMentionChoices
    let search: ComposerFileMentionSearch
    let center: BotCenter?
    var showsFiles = true
    var showsRoot = false
    let onParty: (BotParty) -> Void
    let onFile: (WorkspaceFileMatch) -> Void
    @State private var rowsHeight: CGFloat = 0

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                rows.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowsHeight = $0 }
            }
            .frame(height: min(rowsHeight, 300))
            .onChange(of: choices.highlight) { _, index in proxy.scrollTo(index) }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 2) {
            if choices.showsFullNote { status(L10n.string("Up to three at a time")) }
            ForEach(ComposerMentionParties.sections(choices.parties), id: \.section) { entry in
                header(entry.section.title)
                ForEach(entry.parties, id: \.key) { party in
                    let index = choices.parties.firstIndex(of: party) ?? 0
                    Button { onParty(party) } label: {
                        HStack(spacing: 7) {
                            BotCallFace(party: party, center: center, size: 16)
                            Text(party.name).font(.callout.weight(.medium)).foregroundStyle(ParityTheme.text).lineLimit(1)
                            if let model = center?.otherAIModel(party) {
                                Text(model).font(.caption).foregroundStyle(.secondaryText).lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 9).padding(.vertical, 6)
                        .background(index == choices.highlight ? ParityTheme.selectedFill : .clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .parityPointer()
                    .id(index)
                    .accessibilityLabel(party.name)
                    .accessibilityAddTraits(index == choices.highlight ? .isSelected : [])
                }
            }
            if showsFiles {
                header(ComposerMentionSection.files.title)
                files
            }
        }
    }

    @ViewBuilder private var files: some View {
        if search.query?.isEmpty != false {
            status(L10n.string("Type to search for files"))
        } else if search.matches.isEmpty && search.isSearching {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L10n.string("Searching files…")).foregroundStyle(.secondaryText)
            }
            .padding(8)
        } else if search.failed {
            status(L10n.string("Unable to search files"))
        } else if search.matches.isEmpty {
            status(L10n.string("No matching files"))
        } else {
            ForEach(Array(search.matches.enumerated()), id: \.element.id) { offset, match in
                let index = choices.parties.count + offset
                Button { onFile(match) } label: {
                    ComposerFileMentionRow(match: match, showsRoot: showsRoot, isHighlighted: index == choices.highlight)
                }
                .buttonStyle(.plain)
                .parityPointer()
                .id(index)
                .accessibilityLabel(match.name)
                .accessibilityValue(match.relativePath)
                .accessibilityAddTraits(index == choices.highlight ? .isSelected : [])
            }
        }
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.caption)
            .foregroundStyle(.secondaryText)
            .padding(.horizontal, 9)
            .padding(.top, 6)
            .padding(.bottom, 2)
    }

    private func status(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondaryText).padding(.horizontal, 9).padding(.vertical, 6)
    }
}
