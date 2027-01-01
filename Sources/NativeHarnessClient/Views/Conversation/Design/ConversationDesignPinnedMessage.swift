import SwiftUI

struct ConversationDesignFinding: View {
    let tracker: ConversationMarkTracker
    var pins = true
    let hasMoreTurns: Bool
    let onJump: (ConversationMark) -> Void
    let onLoadMore: () -> Void

    static let wideWidth = ParityTheme.contentWidth - 2 * ParityTheme.conversationInset + 100

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if pins {
                    ConversationDesignPinnedSlot(tracker: tracker, onJump: onJump)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                ConversationDesignTurnMarks(tracker: tracker, height: proxy.size.height, hasMoreTurns: hasMoreTurns,
                                            onJump: onJump, onLoadMore: onLoadMore)
                    .padding(.leading, proxy.size.width >= Self.wideWidth ? 10 : 4)
                    .padding(.vertical, ConversationDesignPinnedMessage.clearance)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
    }
}

private struct ConversationDesignPinnedSlot: View {
    let tracker: ConversationMarkTracker
    let onJump: (ConversationMark) -> Void

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.conversationPinnedMessage)
#endif
        if let mark = tracker.pinned {
            ConversationDesignPinnedMessage(mark: mark) { onJump(mark) }
                .transition(.opacity)
        }
    }
}

struct ConversationDesignPinnedMessage: View {
    let mark: ConversationMark
    let action: () -> Void

    static let height: CGFloat = DesignPinnedMessageMetrics.height
    static let maximumWidth: CGFloat = DesignPinnedMessageMetrics.maximumWidth
    static let topInset: CGFloat = DesignPinnedMessageMetrics.above
    static let fade: CGFloat = DesignPinnedMessageMetrics.fade
    static let clearance: CGFloat = topInset + height + 12

    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        let title = mark.title
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.parity(.control, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "arrow.up")
                    .font(.system(size: 10.5 * interfaceScale, weight: .semibold))
                    .foregroundStyle(ParityTheme.text2)
            }
            .padding(.leading, 14)
            .padding(.trailing, 12)
            .frame(height: Self.height)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(ParityTheme.text)
        .designFloating(in: Capsule(), isControl: true)
        .designFocusRing(in: Capsule())
        .parityPointer()
        .help(L10n.string("Go to this message"))
        .accessibilityLabel(title)
        .accessibilityHint(L10n.string("Go to this message"))
        .frame(maxWidth: Self.maximumWidth, alignment: .trailing)
        .conversationColumn(alignment: .trailing)
        .padding(.top, Self.topInset)
        .padding(.bottom, Self.fade)
        .background {
            LinearGradient(stops: [.init(color: ParityTheme.canvas, location: 0),
                                   .init(color: ParityTheme.canvas, location: 0.7),
                                   .init(color: ParityTheme.canvas.opacity(0), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        }
    }
}
