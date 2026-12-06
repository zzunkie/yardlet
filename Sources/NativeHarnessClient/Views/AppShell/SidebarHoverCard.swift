import AppKit
import SwiftUI

enum SidebarHoverCardTiming {
    static let openDelay: Duration = .milliseconds(200)
    static let warmInterval: Duration = .milliseconds(300)
    static let closeGrace: Duration = .milliseconds(150)
}

enum SidebarHoverCardMetrics {
    static let width: CGFloat = 320
    static let gap: CGFloat = 4
    static let immediateWidth: CGFloat = 58
    static let margin: CGFloat = 8
    static let space = "SidebarHoverCard"
}

struct SidebarHoverCardContent: Equatable {
    struct Status: Equatable {
        let status: SidebarTaskStatus
        var text: String { status.help }
    }

    let taskID: UUID
    let title: String
    let harness: HarnessKind
    let projectName: String?
    let folder: String
    let worktree: String?
    let status: Status?
    let isScheduledRun: Bool
    let cpuPercent: Int?
    let pullRequest: TaskPullRequestRowMark?
    let accountName: String?
    let accountReason: String?

    init(session: SessionRecord, projectName: String?, status: SidebarTaskStatus?, isScheduledRun: Bool,
         cpuPercent: Int?, pullRequest: TaskPullRequestRowMark?, accountAssignment: AccountAssignment? = nil) {
        taskID = session.id
        title = session.title
        harness = session.harness
        self.projectName = projectName
        folder = (session.workspaceURL.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
        worktree = SidebarWorktreeProjection.detail(for: session)
        self.status = status.map(Status.init)
        self.isScheduledRun = isScheduledRun
        self.cpuPercent = cpuPercent
        self.pullRequest = pullRequest
        accountName = accountAssignment?.accountName
        accountReason = accountAssignment?.reasonLine()
    }
}

@MainActor @Observable
final class SidebarHoverCardState {
    struct Card: Equatable {
        var content: SidebarHoverCardContent
        var rowFrame: CGRect
    }

    private(set) var card: Card?

    @ObservationIgnored private var hovered: Card?
    @ObservationIgnored private var isPointerInCard = false
    @ObservationIgnored private var closedAt: ContinuousClock.Instant?
    @ObservationIgnored private var suppressedTaskID: UUID?
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var closing: Task<Void, Never>?
    @ObservationIgnored private let clock = ContinuousClock()
    @ObservationIgnored private var restingPointer: NSPoint?
    @ObservationIgnored private let pointerLocation: () -> NSPoint

    init(pointerLocation: @escaping () -> NSPoint = { NSEvent.mouseLocation }) {
        self.pointerLocation = pointerLocation
    }

    func rowHovered(_ content: SidebarHoverCardContent, frame: CGRect, atEnd: Bool) {
        closing?.cancel()
        closing = nil
        if let restingPointer {
            guard pointerLocation() != restingPointer else { return }
            self.restingPointer = nil
        }
        guard suppressedTaskID != content.taskID else { return }
        let pointed = Card(content: content, rowFrame: frame)
        let isNewRow = hovered?.content.taskID != content.taskID
        hovered = pointed
        if card?.content.taskID == content.taskID {
            card = pointed
            return
        }
        if card != nil || atEnd || isWarm {
            show(pointed)
        } else if isNewRow || opening == nil {
            opening?.cancel()
            opening = Task { [weak self] in
                try? await Task.sleep(for: SidebarHoverCardTiming.openDelay)
                guard !Task.isCancelled, let self, let hovered = self.hovered,
                      hovered.content.taskID == content.taskID else { return }
                self.show(hovered)
            }
        }
    }

    func rowLeft(_ taskID: UUID) {
        if suppressedTaskID == taskID { suppressedTaskID = nil }
        guard hovered?.content.taskID == taskID else { return }
        hovered = nil
        opening?.cancel()
        opening = nil
        closeSoon()
    }

    func rowChanged(_ content: SidebarHoverCardContent) {
        if hovered?.content.taskID == content.taskID { hovered?.content = content }
        if card?.content.taskID == content.taskID { card?.content = content }
    }

    func rowMoved(_ taskID: UUID, to frame: CGRect) {
        if hovered?.content.taskID == taskID { hovered?.rowFrame = frame }
        if card?.content.taskID == taskID { card?.rowFrame = frame }
    }

    func sidebarScrolled() {
        dismiss()
        closedAt = nil
        restingPointer = pointerLocation()
    }

    func cardHovered(_ isInside: Bool) {
        isPointerInCard = isInside
        if isInside {
            closing?.cancel()
            closing = nil
        } else {
            closeSoon()
        }
    }

    func dismiss() {
        if let pointed = hovered?.content.taskID ?? card?.content.taskID { suppressedTaskID = pointed }
        opening?.cancel()
        opening = nil
        closing?.cancel()
        closing = nil
        isPointerInCard = false
        close()
    }

    private var isWarm: Bool {
        closedAt.map { clock.now - $0 < SidebarHoverCardTiming.warmInterval } ?? false
    }

    private func show(_ pointed: Card) {
        opening?.cancel()
        opening = nil
        card = pointed
    }

    private func close() {
        guard card != nil else { return }
        card = nil
        closedAt = clock.now
    }

    private func closeSoon() {
        guard card != nil, closing == nil else { return }
        closing = Task { [weak self] in
            try? await Task.sleep(for: SidebarHoverCardTiming.closeGrace)
            guard !Task.isCancelled, let self else { return }
            self.closing = nil
            if self.isPointerInCard { return }
            if let hovered = self.hovered {
                self.show(hovered)
            } else {
                self.close()
            }
        }
    }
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
                    if content.worktree == nil {
                        Text(content.folder)
                            .foregroundStyle(.secondary)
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
                        Text(content.folder)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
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
                                .foregroundStyle(.secondary)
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
                        .foregroundStyle(status.status.isProblem ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if content.isScheduledRun {
                line(Image(systemName: "clock")) { Text(L10n.string("Scheduled task")) }
            }
            if let cpuPercent = content.cpuPercent {
                line(Image(systemName: "cpu")) { Text(SidebarCPUIndicatorView.help(cpuPercent)) }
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
                .foregroundStyle(.secondary)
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

extension SidebarTaskStatus {
    var isProblem: Bool {
        switch self {
        case .awaitingApproval, .needsInput, .waitingInBrowser, .failed, .usageLimit: true
        case .running, .reconnecting, .unread: false
        }
    }
}
