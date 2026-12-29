import SwiftUI

struct ConversationWorkStretchFold: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let title: String?
    let isOpen: Bool
    let toggle: () -> Void

    var body: some View {
        let title = title ?? L10n.string("Work details")
        Button(action: toggle) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if ConversationDesign.showsFoldSymbol {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 11 * interfaceScale, weight: .medium))
                        .centeredOnCapHeight(ofTextSize: CodexWorkSummaryLabel.fontSize * interfaceScale)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .conversationSelectionText(title)
                DisclosureCaret(isOpen: isOpen, size: 8 * interfaceScale)
                    .centeredOnCapHeight(ofTextSize: CodexWorkSummaryLabel.fontSize * interfaceScale)
            }
            .font(.system(size: CodexWorkSummaryLabel.fontSize * interfaceScale))
            .foregroundStyle(ParityTheme.text2)
            .accessibilityElement(children: .combine)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .accessibilityValue(L10n.string(isOpen ? "Expanded" : "Collapsed"))
        .accessibilityHint(isOpen ? L10n.string("Hide work details") : L10n.string("Show work details"))
    }
}
