import SwiftUI

struct MarkdownReviewView: View {
    let rows: [MarkdownReviewDiff.Row]
    let documentFolder: URL?

    @State private var openedRuns: Set<Int> = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !rows.contains(where: { if case .block = $0 { true } else { false } }) {
                    Text(L10n.string("The rendered document has no changed blocks."))
                        .font(.callout).foregroundStyle(.secondaryText)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                }
                ForEach(rows) { row in
                    switch row {
                    case let .block(block):
                        MarkdownReviewBlock(block: block)
                    case let .unchanged(id, blocks):
                        if openedRuns.contains(id) {
                            ForEach(blocks) { MarkdownReviewBlock(block: $0) }
                        } else {
                            foldedRun(id: id, count: blocks.count)
                        }
                    }
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.vertical, ParitySpace.s8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .environment(\.transcriptWorkspaceURL, documentFolder)
    }

    private func foldedRun(id: Int, count: Int) -> some View {
        Button { openedRuns.insert(id) } label: {
            Label(L10n.format("%d unchanged blocks", count), systemImage: "ellipsis")
                .font(.caption)
                .foregroundStyle(.secondaryText)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ParityTheme.subtleFill)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .help(L10n.string("Show unchanged blocks"))
    }
}

private struct MarkdownReviewBlock: View {
    let block: MarkdownReviewDiff.Block

    var body: some View {
        TranscriptMarkdownText(text: block.source)
            .textSelection(.enabled)
            .opacity(block.change == .removed ? 0.6 : 1)
            .padding(.leading, 14).padding(.trailing, ParitySpace.s12).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint)
            .overlay(alignment: .leading) {
                if block.change != .unchanged { Rectangle().fill(bar).frame(width: 3) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityValue(accessibilityValue)
    }

    private var tint: Color {
        switch block.change {
        case .added: .successTint.opacity(0.075)
        case .removed: .badTint.opacity(0.075)
        case .unchanged: .clear
        }
    }

    private var bar: Color {
        block.change == .added ? .successTint : .badTint
    }

    private var accessibilityValue: String {
        switch block.change {
        case .added: L10n.string("Added")
        case .removed: L10n.string("Deleted")
        case .unchanged: ""
        }
    }
}

struct MarkdownReviewToggle: View {
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            Image(systemName: "doc.richtext")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 26, height: 24)
                .background(isOn ? ParityTheme.selectedFill : .clear, in: RoundedRectangle(cornerRadius: ParityRadius.control))
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(isOn ? AnyShapeStyle(.primary) : .secondaryText)
        .parityPointer()
        .help(L10n.string("Rendered preview"))
        .accessibilityLabel(L10n.string("Rendered preview"))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
