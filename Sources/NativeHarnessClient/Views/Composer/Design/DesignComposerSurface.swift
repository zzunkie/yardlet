import SwiftUI

struct DesignComposerSurface: ViewModifier {
    let isFocused: Bool
    let accentBorder: Bool

    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: ParityRadius.composer, style: .continuous)
        content
            .designFloating(in: shape)
            .overlay {
                if accentBorder || isFocused {
                    shape.strokeBorder(accentBorder ? ParityTheme.accent
                                       : ParityTheme.text.opacity(contrast == .increased ? DesignComposerMetrics.strongFocusOpacity
                                                                  : DesignComposerMetrics.focusOpacity),
                                       lineWidth: DesignComposerMetrics.focusBorder)
                        .allowsHitTesting(false)
                }
            }
    }
}

struct DesignApprovalWaitHint: View, Equatable {
    let hasText: Bool
    let wait: ApprovalWaitSend

    @Environment(\.yardletInterfaceScale) private var interfaceScale

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.hasText == rhs.hasText && lhs.wait == rhs.wait }

    var body: some View {
        if hasText {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: wait == .mustAnswerFirst ? "hand.raised" : "arrow.uturn.left")
                    .accessibilityHidden(true)
                Text(wait.hint)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .font(.parity(.caption, scale: interfaceScale))
            .foregroundStyle(ParityTheme.text2)
            .padding(.horizontal, DesignComposerMetrics.hintSide)
            .padding(.top, DesignComposerMetrics.hintAbove)
            .accessibilityElement(children: .combine)
        }
    }
}

struct DockedRequestWaitsKey: PreferenceKey {
    static let defaultValue: [DockedRequestWait] = []

    static func reduce(value: inout [DockedRequestWait], nextValue: () -> [DockedRequestWait]) {
        value += nextValue()
    }
}
