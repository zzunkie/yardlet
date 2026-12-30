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
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                words
                Spacer(minLength: ParitySpace.s8)
                actions
            }
            VStack(alignment: .leading, spacing: ParitySpace.s12) {
                words
                HStack { Spacer(minLength: 0); actions }
            }
        }
        .padding(.leading, ParitySpace.s16)
        .padding(.trailing, 14)
        .padding(.vertical, 13)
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
        } else {
            Button(L10n.string("Answer (home)"), action: onAnswer)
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
        return item.label(asking: request)
    }
}
