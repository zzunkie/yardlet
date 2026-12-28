import SwiftUI

struct CodexPromptAttachmentRow: View {
    let chips: [CodexPromptChipContent]

    @Environment(\.openURL) private var openURL

    var body: some View {
        SentAttachmentFlow(spacing: 6) {
            ForEach(Array(chips.enumerated()), id: \.offset) { _, chip in
                if let link = chip.link {
                    Button { openURL(link) } label: { label(chip) }
                        .buttonStyle(.plain)
                        .parityPointer()
                        .help(chip.help ?? "")
                        .accessibilityLabel(chip.detail.map { "\(chip.title) \($0)" } ?? chip.title)
                        .conversationLinkMenu(link)
                } else {
                    label(chip).help(chip.help ?? "")
                }
            }
        }
    }

    private func label(_ chip: CodexPromptChipContent) -> CodexPromptChip {
        CodexPromptChip(symbol: Self.symbol(for: chip.kind), title: chip.title, detail: chip.detail)
    }

    private static func symbol(for kind: CodexPromptChipContent.Kind) -> String {
        switch kind {
        case .priorConversation: "clock.arrow.circlepath"
        case .folder: "folder"
        case .pastedText: "doc.plaintext"
        case .image: "photo"
        case .file: "doc"
        case .pullRequest: "arrow.triangle.pull"
        case .failingChecks: "xmark.circle"
        case .mergeConflict: "arrow.triangle.merge"
        case .annotations: "pencil.tip.crop.circle"
        case .comments: "text.bubble"
        case .selections: "text.quote"
        }
    }
}

struct CodexPromptChip: View {
    let symbol: String
    let title: String
    var detail: String? = nil

    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 10 * interfaceScale))
                .foregroundStyle(ConversationDesign.tertiary)
                .accessibilityHidden(true)
            Text(verbatim: title)
                .font(.system(size: 12 * interfaceScale, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
            if let detail {
                Text(verbatim: detail)
                    .font(.system(size: 12 * interfaceScale))
                    .foregroundStyle(ConversationDesign.tertiary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: 320 * interfaceScale)
        .background(ParityTheme.subtleFill, in: Capsule(style: .circular))
        .overlay { Capsule(style: .circular).stroke(ParityTheme.separator) }
        .contentShape(Capsule(style: .circular))
        .accessibilityElement(children: .combine)
    }
}

struct CodexPromptModes: View {
    let titles: [String]

    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: 8) {
            ForEach(titles, id: \.self) { title in
                Text(title)
            }
        }
        .font(.system(size: 11 * interfaceScale))
        .foregroundStyle(ConversationDesign.secondary)
        .padding(.horizontal, 4)
    }
}
