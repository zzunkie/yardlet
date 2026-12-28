import Foundation
import Observation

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
    let folder: String?
    let worktree: String?
    let status: Status?
    let isScheduledRun: Bool
    let cpuPercent: Int?
    let pullRequest: TaskPullRequestRowMark?
    let accountName: String?
    let accountReason: String?

    init(session: SessionRecord, projectName: String?, status: SidebarTaskStatus?, isScheduledRun: Bool,
         cpuPercent: Int?, pullRequest: TaskPullRequestRowMark?, accountAssignment: AccountAssignment? = nil,
         computer: String? = nil) {
        taskID = session.id
        title = session.title
        harness = session.harness
        self.projectName = projectName
        folder = RemoteSidebarMirror.isStandIn(session.workspaceURL)
            ? computer : ProjectSidebarPresentation.abbreviatedPath(for: session.workspaceURL)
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
    @ObservationIgnored private var restingPointer: CGPoint?
    @ObservationIgnored private let pointerLocation: @MainActor () -> CGPoint

    init(pointerLocation: @escaping @MainActor () -> CGPoint) {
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

    func rowFocused(_ content: SidebarHoverCardContent, frame: CGRect) {
        guard suppressedTaskID != content.taskID else { return }
        closing?.cancel()
        closing = nil
        let focused = Card(content: content, rowFrame: frame)
        hovered = focused
        show(focused)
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

extension SidebarTaskStatus {
    var isProblem: Bool {
        switch self {
        case .awaitingApproval, .needsInput, .waitingInBrowser, .failed, .usageLimit: true
        case .running, .reconnecting, .unread: false
        }
    }
}
