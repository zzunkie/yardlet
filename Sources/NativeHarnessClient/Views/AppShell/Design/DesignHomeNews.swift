import AppKit
import SwiftUI

struct DesignHomeNewsHeader: View {
    let onMarkAll: () -> Void
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack {
            Text(L10n.string("New replies (home)"))
                .font(.parity(.control, weight: .semibold, scale: interfaceScale))
                .foregroundStyle(ParityTheme.text)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: ParitySpace.s8)
            Button(L10n.string("Mark all as read"), action: onMarkAll)
                .designButton(.quiet, height: 26)
                .padding(.trailing, -9)
        }
    }
}

struct DesignHomeNewsRow: View {
    let harness: HarnessKind
    let title: String
    let line: String?
    let date: Date
    var folds: Bool?
    var indent: CGFloat = 0
    var isHighlighted = false
    var isAnswering = false
    let action: () -> Void
    var onOpen: (() -> Void)?
    var onMarkRead: (() -> Void)?
    @State private var isHovering = false
    @Environment(\.locale) private var locale
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous)
        Button(action: action) {
            HStack(spacing: 9) {
                HarnessIdentityIcon(harness: harness, size: 14)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.parity(.control, weight: .semibold, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text)
                    .lineLimit(1)
                    .layoutPriority(1)
                if let line {
                    Text(line)
                        .font(.parity(.control, scale: interfaceScale))
                        .foregroundStyle(ParityTheme.text2)
                        .lineLimit(1)
                }
                if let folds {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9 * interfaceScale, weight: .bold))
                        .foregroundStyle(ParityTheme.text2)
                        .rotationEffect(.degrees(folds ? 0 : 90))
                        .accessibilityHidden(true)
                }
                Spacer(minLength: ParitySpace.s8)
                Text(date.formatted(Date.RelativeFormatStyle(presentation: .named, unitsStyle: .abbreviated, locale: locale)))
                    .font(.parity(.caption, scale: interfaceScale).monospacedDigit())
                    .foregroundStyle(ParityTheme.text2)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.leading, ParitySpace.s12 + indent)
            .padding(.trailing, ParitySpace.s12)
            .frame(height: DesignHomeMetrics.row * interfaceScale)
            .background(isHovering || isAnswering ? ParityTheme.hoverFill : .clear, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .parityPointer()
        .onHover { isHovering = $0 }
        .designFocusRing(in: shape, isFocused: isHighlighted)
        .contextMenu {
            if let onOpen { Button(L10n.string("Open task"), action: onOpen) }
            if let onMarkRead { Button(L10n.string("Mark as read"), action: onMarkRead) }
        }
        .accessibilityLabel([title, line].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(folds.map { $0 ? L10n.string("Collapsed") : L10n.string("Expanded") } ?? "")
        .accessibilityAddTraits(isAnswering ? .isSelected : [])
    }
}

struct DesignHomeRunningLine: View {
    let count: Int
    let isOpen: Bool
    var isHighlighted = false
    let onToggle: () -> Void
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 9) {
                DesignSpinner(size: 12 * interfaceScale).frame(width: 16).accessibilityHidden(true)
                Text(L10n.format("%lld running", count))
                    .font(.parity(.control, scale: interfaceScale))
                Image(systemName: "chevron.right")
                    .font(.system(size: 9 * interfaceScale, weight: .bold))
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(ParityTheme.text2)
            .frame(height: DesignHomeMetrics.row * interfaceScale)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .designFocusRing(in: Capsule(), isFocused: isHighlighted)
        .accessibilityValue(isOpen ? L10n.string("Expanded") : L10n.string("Collapsed"))
    }
}

struct DesignHomeFamily: View, @MainActor Equatable {
    let family: DeskFamily
    let place: String
    var isHighlighted = false
    let latestTurn: (UUID) -> TaskLatestTurn?
    let onOpen: (UUID) -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.family == rhs.family && lhs.place == rhs.place && lhs.isHighlighted == rhs.isHighlighted
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Button { onOpen(family.root.id) } label: {
                HStack(spacing: 9) {
                    mark(family.status).accessibilityHidden(true)
                    HarnessIdentityIcon(harness: family.root.harness, size: 14).accessibilityHidden(true)
                    Text(family.root.title)
                        .font(.parity(.control, weight: .medium, scale: interfaceScale))
                        .foregroundStyle(ParityTheme.text)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Text(([place] + family.facts).joined(separator: " · "))
                        .font(.parity(.caption, scale: interfaceScale))
                        .foregroundStyle(ParityTheme.text2)
                        .lineLimit(1)
                    Spacer(minLength: ParitySpace.s8)
                    if family.members.isEmpty, family.status.map(DeskProjection.runs) == true,
                       let since = latestTurn(family.root.id)?.startedAt {
                        NewTaskHomeElapsed(since: since)
                    }
                }
                .padding(.horizontal, ParitySpace.s12)
                .frame(height: 34 * interfaceScale)
                .background(isHovering ? ParityTheme.hoverFill : .clear, in: shape)
                .contentShape(shape)
            }
            .buttonStyle(.plain)
            .parityPointer()
            .onHover { isHovering = $0 }
            .designFocusRing(in: shape, isFocused: isHighlighted)
            .accessibilityLabel(([family.root.title, place] + family.facts).joined(separator: ", "))
            ForEach(family.members.prefix(DeskLines.members)) { member in
                Button { onOpen(member.id) } label: {
                    HStack(spacing: 9) {
                        mark(member.status).accessibilityHidden(true)
                        Text(member.session.title)
                            .font(.parity(.caption, scale: interfaceScale))
                            .foregroundStyle(ParityTheme.text)
                            .lineLimit(1)
                        Spacer(minLength: ParitySpace.s8)
                        Text(member.status.homeName)
                            .font(.parity(.caption, scale: interfaceScale))
                            .foregroundStyle(ParityTheme.text2)
                            .lineLimit(1)
                    }
                    .padding(.leading, 37)
                    .padding(.trailing, ParitySpace.s12)
                    .frame(height: 26 * interfaceScale)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .parityPointer()
                .accessibilityLabel(member.session.title + ", " + member.status.accessibilityName)
            }
        }
    }

    @ViewBuilder
    private func mark(_ status: SidebarTaskStatus?) -> some View {
        if let status, !DeskProjection.runs(status) {
            SidebarTaskStatusView(status: status).frame(width: 16)
        } else {
            DesignSpinner(size: 11 * interfaceScale).frame(width: 16)
        }
    }
}
