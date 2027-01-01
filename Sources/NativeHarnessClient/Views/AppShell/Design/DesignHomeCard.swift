import AppKit
import SwiftUI

struct DesignHomeCard: View, @MainActor Equatable {
    let item: DeskWaitingItem
    let request: NewTaskHomeRequestLine?
    let detail: DeskWaitingDetail?
    var approves = false
    var isHighlighted = false
    var isAnswering = false
    let onAnswer: () -> Void
    let onOpen: () -> Void
    var onApprove: (Bool) -> Void = { _ in }
    var onMarkRead: (() -> Void)?
    @Environment(\.locale) private var locale
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.request == rhs.request && lhs.detail == rhs.detail && lhs.approves == rhs.approves
            && lhs.isHighlighted == rhs.isHighlighted && lhs.isAnswering == rhs.isAnswering
            && (lhs.onMarkRead != nil) == (rhs.onMarkRead != nil)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous)
        DesignHomeCardLayout(minimumWords: 220 * interfaceScale) {
            words
            actions
        }
        .padding(.leading, DesignHomeMetrics.cardLeading)
        .padding(.trailing, DesignHomeMetrics.cardTrailing)
        .padding(.vertical, DesignHomeMetrics.cardPaddingY)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.card, in: shape)
        .overlay {
            if isAnswering { shape.strokeBorder(ParityTheme.strongSeparator, lineWidth: 1).allowsHitTesting(false) }
        }
        .designFocusRing(in: shape, isFocused: isHighlighted)
        .contextMenu { menu }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isAnswering ? .isSelected : [])
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                HarnessIdentityIcon(harness: item.session.harness, size: 14)
                    .accessibilityHidden(true)
                Text(place)
                    .font(.parity(.caption, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text2)
                    .lineLimit(1)
            }
            Text(ask)
                .font(.parity(.body, weight: .semibold, scale: interfaceScale))
                .foregroundStyle(ParityTheme.text)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if let detail, detail.isCommand {
                Text(detail.text)
                    .font(.system(size: ParityType.caption.size * interfaceScale, design: .monospaced))
                    .foregroundStyle(ParityTheme.text2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { (NSApp.currentEvent?.clickCount ?? 1) > 1 ? onOpen() : onAnswer() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([item.session.harness.displayName, place, ask, detail?.isCommand == true ? detail?.text : nil]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onAnswer() }
        .accessibilityAction(named: L10n.string("Open task"), onOpen)
    }

    @ViewBuilder
    private var actions: some View {
        if approves {
            HStack(spacing: ParitySpace.s8) {
                Button(L10n.string("Deny")) { onApprove(false) }
                    .designButton(.secondary)
                Button(L10n.string("Allow once")) { onApprove(true) }
                    .designButton(.primary)
            }
        } else if case .request = item.kind {
            Button(L10n.string("Answer (home)"), action: onAnswer)
                .designButton(.secondary)
        } else {
            Button(L10n.string("Open"), action: onOpen)
                .designButton(.secondary)
        }
    }

    @ViewBuilder
    private var menu: some View {
        Button(L10n.string("Open task"), action: onOpen)
        if let onMarkRead { Button(L10n.string("Mark as read"), action: onMarkRead) }
    }

    private var place: String {
        let time = item.session.updatedAt.formatted(
            Date.RelativeFormatStyle(presentation: .named, unitsStyle: .abbreviated, locale: locale))
        return [item.session.title, time].joined(separator: " · ")
    }

    private var ask: String {
        if let detail, !detail.isCommand { return detail.text }
        if let reason = request?.reason { return reason }
        if case .stopped(.failed) = item.kind { return L10n.string("Stopped without giving a reason") }
        return item.label(asking: request)
    }
}

struct DesignHomeCardLayout: Layout {
    var spacing: CGFloat = 14
    var rowSpacing: CGFloat = ParitySpace.s12
    var minimumWords: CGFloat = 220

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let actions = subviews[1].sizeThatFits(.unspecified)
        guard let width = proposal.width else {
            let words = subviews[0].sizeThatFits(.unspecified)
            return CGSize(width: words.width + spacing + actions.width, height: max(words.height, actions.height))
        }
        if fitsInRow(width, actions: actions) {
            let words = subviews[0].sizeThatFits(ProposedViewSize(width: width - actions.width - spacing, height: nil))
            return CGSize(width: width, height: max(words.height, actions.height))
        }
        let words = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width, height: words.height + rowSpacing + actions.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let actions = subviews[1].sizeThatFits(.unspecified)
        if fitsInRow(bounds.width, actions: actions) {
            let width = bounds.width - actions.width - spacing
            let words = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil))
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                              proposal: ProposedViewSize(width: width, height: words.height))
            subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: ProposedViewSize(actions))
        } else {
            let words = subviews[0].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            subviews[0].place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: words.height))
            subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.maxY), anchor: .bottomTrailing,
                              proposal: ProposedViewSize(actions))
        }
    }

    private func fitsInRow(_ width: CGFloat, actions: CGSize) -> Bool {
        NewTaskHomeLayout.fitsBeside(width: width, actions: actions.width, spacing: spacing, minimumWords: minimumWords)
    }
}
