import AppKit
import SwiftUI

extension SidebarHoverCardState {
    convenience init() { self.init(pointerLocation: { NSEvent.mouseLocation }) }
}

private struct SidebarHoverCardStateKey: EnvironmentKey {
    static let defaultValue: SidebarHoverCardState? = nil
}

extension EnvironmentValues {
    var sidebarHoverCard: SidebarHoverCardState? {
        get { self[SidebarHoverCardStateKey.self] }
        set { self[SidebarHoverCardStateKey.self] = newValue }
    }
}

struct SidebarHoverCardLayer: View {
    let state: SidebarHoverCardState
    var onOpenPullRequest: (URL) -> Void = { NSWorkspace.shared.open($0) }
    @State private var cardHeight: CGFloat = 0
    @Environment(\.controlActiveState) private var windowState

    var body: some View {
        GeometryReader { container in
            if let card = state.card {
                let maxY = container.size.height - SidebarHoverCardMetrics.margin - cardHeight
                SidebarHoverCardView(content: card.content, onOpenPullRequest: { url in
                    state.dismiss()
                    onOpenPullRequest(url)
                })
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
                .onHover { state.cardHovered($0) }
                .offset(x: card.rowFrame.maxX + SidebarHoverCardMetrics.gap,
                        y: max(SidebarHoverCardMetrics.margin, min(card.rowFrame.minY, maxY)))
                .transition(.opacity)
            }
        }
        .allowsHitTesting(state.card != nil)
        .onChange(of: windowState) { _, now in
            if now != .key { state.dismiss() }
        }
        .onDisappear { state.dismiss() }
    }
}

struct SidebarHoverCardView: View {
    let content: SidebarHoverCardContent
    var onOpenPullRequest: (URL) -> Void = { _ in }
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(content.title)
                .font(.system(size: 13 * interfaceScale, weight: .medium))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 2)
            line(Image(systemName: "folder")) {
                HStack(spacing: 6) {
                    Text(content.projectName ?? L10n.string("Chats"))
                        .lineLimit(1)
                        .layoutPriority(1)
                    if content.worktree == nil, let folder = content.folder {
                        Text(folder)
                            .foregroundStyle(.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            if let worktree = content.worktree {
                line(Image(systemName: "arrow.triangle.branch")) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(L10n.format("Worktree %@", worktree))
                            .lineLimit(1)
                        if let folder = content.folder {
                            Text(folder)
                                .foregroundStyle(.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
            }
            line(HarnessIdentityIcon(harness: content.harness, size: 12 * interfaceScale)) {
                if let accountName = content.accountName {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: "\(content.harness.displayName) · \(accountName)")
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let reason = content.accountReason {
                            Text(reason)
                                .foregroundStyle(.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else {
                    Text(content.harness.displayName)
                }
            }
            if let status = content.status {
                line(SidebarTaskStatusView(status: status.status)) {
                    Text(status.text)
                        .foregroundStyle(status.status.isProblem ? AnyShapeStyle(.primary) : AnyShapeStyle.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if content.isScheduledRun {
                line(Image(systemName: "clock")) { Text(L10n.string("Scheduled task")) }
            }
            if let cpuPercent = content.cpuPercent {
                line(Image(systemName: "cpu")) { Text(SidebarCPUWords.help(cpuPercent)) }
            }
            if let pullRequest = content.pullRequest {
                Button { onOpenPullRequest(pullRequest.url) } label: {
                    line(Image(systemName: pullRequest.glyph.systemName)
                        .foregroundStyle(TaskPullRequestBadgeView.color(pullRequest.tone))) {
                        Text(pullRequest.help)
                            .monospacedDigit()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(SidebarHoverCardLinkStyle())
                .parityPointer()
                .accessibilityLabel(pullRequest.openTitle)
                .accessibilityValue(pullRequest.accessibilityName)
                .accessibilityAddTraits(.isLink)
            }
        }
        .font(.system(size: 13 * interfaceScale))
        .frame(width: SidebarHoverCardMetrics.width * interfaceScale, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(ParityTheme.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(ParityTheme.separator)
        }
        .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func line<Icon: View, Words: View>(_ icon: Icon, @ViewBuilder words: () -> Words) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            icon
                .font(.system(size: 11 * interfaceScale, weight: .medium))
                .foregroundStyle(.secondaryText)
                .frame(width: 16 * interfaceScale, height: 20 * interfaceScale)
                .centeredOnCapHeight(ofTextSize: 13 * interfaceScale)
            words()
                .frame(minHeight: 20 * interfaceScale, alignment: .leading)
        }
    }
}

private struct SidebarHoverCardLinkStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 4)
            .background(isHovered || configuration.isPressed ? ParityTheme.hoverFill : .clear,
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .padding(.horizontal, -4)
            .onHover { isHovered = $0 }
    }
}
