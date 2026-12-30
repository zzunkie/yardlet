import Foundation
import Observation
import UWP
import WindowsFoundation
import WinSDK
import WinUI

@MainActor
final class SidebarHoverCard {
    private let state = SidebarHoverCardState(pointerLocation: SidebarHoverCard.pointer)
    private let root: @MainActor () -> Grid?
    private let card = Grid()
    private let lines = StackPanel()
    private let shadow = CardShadow(cornerRadius: SidebarHoverCard.radius, fill: WindowsTheme.elevated)
    private var drawn: SidebarHoverCardContent?
    private var isPlaced = false
    private var moves: EventCleanup?
    private var row: (task: Foundation.UUID, view: FrameworkElement)?
    private static let radius: Double = 10
    private nonisolated static let standardWidth = Double(SidebarHoverCardMetrics.width) + 20
    private nonisolated static let minimumWidth: Double = 220
    private static var besideWords: Double { 28 + TextScale.shared.value.room(16, holding: 11) }

    nonisolated static func place(besideRowEndingAt rowEnd: Double, windowWidth: Double) -> (left: Double, width: Double) {
        let left = rowEnd + Double(SidebarHoverCardMetrics.gap), margin = Double(SidebarHoverCardMetrics.margin)
        guard windowWidth.isFinite, windowWidth > 0 else { return (left, standardWidth) }
        let width = min(standardWidth, max(minimumWidth, windowWidth - margin - left))
        return (max(margin, min(left, windowWidth - margin - width)), width)
    }

    init(root: @escaping @MainActor () -> Grid?) {
        self.root = root
        shadow.isRaised = true
        card.children.append(shadow.view)
        let outline = Border()
        outline.background = WindowsTheme.elevated.brush
        outline.borderBrush = WindowsTheme.separator.brush
        outline.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        outline.cornerRadius = ConversationStyle.corners(Self.radius)
        outline.padding = Thickness(left: 10, top: 8, right: 10, bottom: 8)
        lines.spacing = 4
        outline.child = lines
        card.children.append(outline)
        card.width = Self.standardWidth
        card.horizontalAlignment = .left
        card.verticalAlignment = .top
        card.pointerEntered.addHandler { [weak self] _, _ in self?.state.cardHovered(true) }
        card.pointerExited.addHandler { [weak self] _, _ in self?.state.cardHovered(false) }
        follow()
    }

    func pointed(at row: FrameworkElement, content: SidebarHoverCardContent, atEnd: Bool) {
        guard let frame = frame(of: row) else { return }
        self.row = (content.taskID, row)
        state.rowHovered(content, frame: frame, atEnd: atEnd)
    }

    func focused(_ row: FrameworkElement, content: SidebarHoverCardContent) {
        guard let frame = frame(of: row) else { return }
        self.row = (content.taskID, row)
        state.rowFocused(content, frame: frame)
    }

    private func followRow() {
        guard isPlaced, let shown = state.card, let row, row.task == shown.content.taskID else { return }
        guard let now = frame(of: row.view) else { return state.rowLeft(row.task) }
        if Self.hasMoved(from: shown.rowFrame, to: now) { state.rowMoved(row.task, to: now) }
    }

    nonisolated static func hasMoved(from old: CGRect, to new: CGRect) -> Bool {
        guard new.width > 0, new.height > 0 else { return false }
        return abs(new.minY - old.minY) >= 0.5 || abs(new.maxX - old.maxX) >= 0.5
    }

    private func frame(of row: FrameworkElement) -> CGRect? {
        guard let root = root(), let corner = try? row.transformToVisual(root)?.transformPoint(Point(x: 0, y: 0)) else { return nil }
        return CGRect(x: Double(corner.x), y: Double(corner.y), width: row.actualWidth, height: row.actualHeight)
    }

    func left(_ task: Foundation.UUID) { state.rowLeft(task) }

    func follows(_ task: Foundation.UUID) -> Bool { state.card?.content.taskID == task }

    func changed(_ content: SidebarHoverCardContent) { state.rowChanged(content) }

    func scrolled() { state.sidebarScrolled() }

    func dismiss() { state.dismiss() }

    private static func pointer() -> CGPoint {
        var place = POINT()
        GetCursorPos(&place)
        return CGPoint(x: Double(place.x), y: Double(place.y))
    }

    private func follow() {
        let shown = withObservationTracking {
            state.card
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        draw(shown)
    }

    private func draw(_ shown: SidebarHoverCardState.Card?) {
        guard let shown, let root = root() else { return remove() }
        let place = Self.place(besideRowEndingAt: Double(shown.rowFrame.maxX), windowWidth: root.actualWidth)
        if drawn != shown.content || card.width != place.width {
            drawn = shown.content
            fill(shown.content, width: place.width)
            QAEventLog.shared.write("hover card: \(QAEventLog.masked(shown.content.title)), \(lines.children.size) lines")
        }
        if !isPlaced {
            isPlaced = true
            try? Grid.setColumnSpan(card, max(1, Int32(root.columnDefinitions.size)))
            try? Grid.setRowSpan(card, max(1, Int32(root.rowDefinitions.size)))
            root.children.append(card)
            moves = card.layoutUpdated.addHandler { [weak self] _, _ in self?.followRow() }
        }
        card.width = place.width
        try? card.measure(Size(width: Float(card.width), height: .infinity))
        let margin = Double(SidebarHoverCardMetrics.margin)
        let height = Double(card.desiredSize.height) - card.margin.top
        let lowest = root.actualHeight - margin - height
        card.margin = Thickness(left: place.left,
                                top: max(margin, min(shown.rowFrame.minY, lowest)), right: 0, bottom: 0)
    }

    private func remove() {
        guard isPlaced else { return }
        isPlaced = false
        moves?.dispose()
        moves = nil
        var index: UInt32 = 0
        if let root = root(), root.children.indexOf(card, &index) { root.children.removeAt(index) }
    }

    private func fill(_ content: SidebarHoverCardContent, width: Double) {
        lines.children.clear()
        let title = words(content.title, tone: WindowsTheme.text, wraps: 3)
        title.fontWeight = UWP.FontWeight(weight: 500)
        title.margin = Thickness(left: 0, top: 0, right: 0, bottom: 2)
        lines.children.append(title)
        lines.children.append(line(icon(ComposerParts.Glyph.folder), place(content, in: width - Self.besideWords)))
        if let worktree = content.worktree {
            lines.children.append(line(icon(ConversationStyle.Glyph.branch), stack([
                MiddleLabel(L10n.format("Worktree %@", worktree), color: WindowsTheme.text, weight: 400).view
            ] + (content.folder.map { [MiddleLabel($0, weight: 400).view] } ?? []))))
        }
        let harness = HarnessIcon.element(for: content.harness, size: 12) ?? icon(ConversationStyle.Glyph.message)
        lines.children.append(line(harness, account(content)))
        if let status = content.status {
            let tone = status.status.isProblem ? WindowsTheme.text : WindowsTheme.secondaryText
            lines.children.append(line(SidebarStatusMark.view(status.status), words(status.text, tone: tone, wraps: 0)))
        }
        if content.isScheduledRun {
            lines.children.append(line(icon(ConversationStyle.Glyph.clock), words(L10n.string("Scheduled task"))))
        }
        if let percent = content.cpuPercent {
            lines.children.append(line(icon("\u{E950}"), words(SidebarCPUWords.help(percent), wraps: 0)))
        }
        if let pullRequest = content.pullRequest { lines.children.append(link(pullRequest)) }
    }

    private func place(_ content: SidebarHoverCardContent, in room: Double) -> FrameworkElement {
        let name = words(content.projectName ?? L10n.string("Chats"))
        guard content.worktree == nil, let shown = content.folder else { return name }
        let row = Grid()
        row.columnSpacing = 6
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star])
        name.maxWidth = min(Double(SidebarHoverCardMetrics.width) * 0.8, max(0, room))
        row.children.append(name)
        let folder = MiddleLabel(shown, weight: 400).view
        try? Grid.setColumn(folder, 1)
        row.children.append(folder)
        return row
    }

    private func account(_ content: SidebarHoverCardContent) -> FrameworkElement {
        guard let name = content.accountName else { return words(content.harness.displayName) }
        let first = MiddleLabel("\(content.harness.displayName) · \(name)", color: WindowsTheme.text, weight: 400).view
        guard let reason = content.accountReason else { return first }
        return stack([first, words(reason, tone: WindowsTheme.secondaryText, wraps: 0)])
    }

    private func link(_ pullRequest: TaskPullRequestRowMark) -> FrameworkElement {
        let button = Button()
        let mark = ComposerParts.glyph(PullRequestTones.glyph(pullRequest.glyph), size: 11,
                                       color: PullRequestTones.colors(pullRequest.tone).text)
        button.content = line(mark, words(pullRequest.help, wraps: 0))
        ComposerParts.styleFlat(button, radius: 5)
        button.padding = Thickness(left: 4, top: 0, right: 4, bottom: 0)
        button.margin = Thickness(left: -4, top: 0, right: -4, bottom: 0)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .left
        button.isTabStop = false
        try? AutomationProperties.setName(button, pullRequest.openTitle)
        try? AutomationProperties.setItemStatus(button, pullRequest.accessibilityName)
        let url = pullRequest.url
        button.click.addHandler { [weak self] _, _ in
            self?.dismiss()
            _ = WindowsBrowser.openLink(url)
        }
        return button
    }

    private func icon(_ glyph: String) -> FrameworkElement { ComposerParts.glyph(glyph, size: 11) }

    private func words(_ text: String, tone: ThemeColor = WindowsTheme.text, wraps lineLimit: Int32 = 1) -> TextBlock {
        let block = ComposerParts.label(text, size: 13, color: tone, weight: 400)
        if lineLimit != 1 { WholeWords.wrap(block, lines: lineLimit) }
        return block
    }

    private func stack(_ parts: [FrameworkElement]) -> StackPanel {
        let stack = StackPanel()
        for part in parts { stack.children.append(part) }
        return stack
    }

    private func line(_ mark: FrameworkElement, _ content: FrameworkElement) -> Grid {
        let row = Grid()
        row.columnSpacing = 6
        SidebarStyle.columns(row, [SidebarStyle.sign(16, size: 11), SidebarStyle.star])
        let cell = Border()
        cell.height = TextScale.shared.value.height(20, holding: 13, around: 0)
        cell.verticalAlignment = .top
        mark.horizontalAlignment = .center
        mark.verticalAlignment = .center
        cell.child = mark
        row.children.append(cell)
        content.verticalAlignment = .center
        try? Grid.setColumn(content, 1)
        row.children.append(content)
        return row
    }
}
