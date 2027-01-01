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
                Text(Self.text(wait))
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

    static func text(_ wait: ApprovalWaitSend) -> String {
        switch wait {
        case .declinesAndSteers:
            L10n.string("Sending denies the waiting request and adds this message to the turn")
        case .declinesAndDeliversNextStep:
            L10n.string("Sending denies the waiting request and gives this message at the next step")
        case .declinesAndStopsTurn:
            L10n.string("Sending denies the waiting request, stops this turn and starts a new one with this message")
        case .mustAnswerFirst:
            L10n.string("This message doesn’t answer the waiting request. Answer it above.")
        }
    }
}

struct DockedRequestWaitsKey: PreferenceKey {
    static let defaultValue: [DockedRequestWait] = []

    static func reduce(value: inout [DockedRequestWait], nextValue: () -> [DockedRequestWait]) {
        value += nextValue()
    }
}
