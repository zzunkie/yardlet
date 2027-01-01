import Foundation
import UWP
import WinUI

@MainActor
final class RailInfoChanges {
    private struct Row {
        let pullRequest: TaskPullRequest
        let url: URL
    }

    private static let detailWidth: Double = 308
    private static let detailHeight: Double = 528

    let view = StackPanel()
    let parts: RailPullRequestGroup
    let ticks = RailTicks()
    private let redraw: @MainActor () -> Void
    private let files = Border()
    private let list = StackPanel()
    private let flyout = Flyout()
    private let detail = Border()
    private var buttons: [URL: Button] = [:]
    private var order: [URL] = []
    private var openURL: URL?
    private var changes: SessionRailContent.Changes?
    private var drawn: SessionRailContent.Changes?
    private var cards: RailCards?

    init(parts: RailPullRequestGroup, redraw: @escaping @MainActor () -> Void) {
        self.parts = parts
        self.redraw = redraw
        view.children.append(files)
        view.children.append(list)
        let scroller = ScrollViewer()
        scroller.width = Self.detailWidth
        scroller.maxHeight = Self.detailHeight
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.content = detail
        flyout.placement = .leftEdgeAlignedTop
        InterfaceFonts.shared.fill(flyout, with: scroller)
        flyout.closed.addHandler { [weak self] _, _ in self?.close() }
    }

    func leaveTask() {
        empty()
        try? flyout.hide()
        list.children.clear()
        buttons = [:]
        order = []
        files.child = nil
        (changes, cards) = (nil, nil)
    }

    func forget() { drawn = nil }

    func show(_ changes: SessionRailContent.Changes?, cards: RailCards) {
        files.child = changes?.summary.flatMap { files($0, open: cards.actions.openChanges) }
        let rows = changes.map { rows($0, cards) } ?? []
        let before = order.compactMap { buttons[$0] }
        for row in rows {
            let button = buttons[row.url] ?? make(row.url)
            buttons[row.url] = button
            Self.dress(button, TaskPullRequestBadge(row.pullRequest), row.pullRequest)
        }
        order = rows.map(\.url)
        list.keepChildren(order.compactMap { buttons[$0] }, shown: before)
        buttons = buttons.filter { order.contains($0.key) }
    }

    func follow(_ changes: SessionRailContent.Changes?, cards: RailCards) {
        self.changes = changes
        self.cards = cards
        guard let openURL else { return }
        guard order.contains(openURL), let changes else {
            try? flyout.hide()
            return
        }
        if drawn != RailPullRequestParts.drawn(changes) { fill() }
        parts.showLoading(changes, glyph: RailPullRequest.Glyph.refresh)
    }

    private func rows(_ changes: SessionRailContent.Changes, _ cards: RailCards) -> [Row] {
        var rows: [Row] = []
        if let current = changes.pullRequest, cards.actions.pullRequest != nil {
            rows.append(Row(pullRequest: changes.detail?.summary ?? current, url: current.url))
        }
        for other in changes.otherPullRequests where !rows.contains(where: { $0.url == other.pullRequest.url }) {
            guard other.settled != nil || cards.actions.otherPullRequest?(other.pullRequest) != nil else { continue }
            rows.append(Row(pullRequest: other.settled ?? other.state?.detail?.summary ?? other.pullRequest,
                            url: other.pullRequest.url))
        }
        return rows
    }

    private func files(_ summary: GitChangeSummary, open: (@MainActor () -> Void)?) -> FrameworkElement? {
        guard !summary.isEmpty else { return nil }
        let count = summary.fileCount == 1 ? L10n.string("1 file") : L10n.format("%lld files", Int64(summary.fileCount))
        let line = RailInfoFace.line(RailInfoFace.icon(RailCards.Glyph.changes), RailInfoFace.title(count), [
            SidePanelParts.counts(added: summary.additions, removed: summary.deletions, size: RailInfoFace.size)
        ])
        guard let open else { return RailInfoFace.still(line) }
        let title = L10n.string("Review changes")
        let button = RailInfoFace.button(line, name: title, help: title, action: open)
        try? AutomationProperties.setItemStatus(button, count)
        return button
    }

    private func make(_ url: URL) -> Button {
        let button = RailInfoFace.button(Border(), name: "") { [weak self] in self?.open(url) }
        KeptKeyboard.name(button, "pull request \(url.absoluteString)")
        return button
    }

    private static func dress(_ button: Button, _ badge: TaskPullRequestBadge, _ pullRequest: TaskPullRequest) {
        let state = status(of: pullRequest).map { [RailInfoFace.value($0.text, color: $0.color)] } ?? []
        button.content = RailInfoFace.line(RailInfoFace.icon(PullRequestTones.glyph(badge.glyph)),
                                           RailInfoFace.title(badge.title), state)
        try? AutomationProperties.setName(button, badge.accessibilityLabel)
        try? AutomationProperties.setItemStatus(button, badge.accessibilityValue)
        HoverHint.show(badge.help, on: button)
    }

    private static func status(of pullRequest: TaskPullRequest) -> (text: String, color: ThemeColor)? {
        let isOpen = pullRequest.state == .open || pullRequest.state == .draft
        if isOpen, let checks = pullRequest.checks {
            let color = switch checks {
            case .passing: WindowsTheme.ok
            case .failing: WindowsTheme.bad
            case .pending: WindowsTheme.secondaryText
            }
            return (TaskPullRequestBadge.label(checks), color)
        }
        return pullRequest.state.map { (TaskPullRequestBadge.label($0), WindowsTheme.secondaryText) }
    }

    private func open(_ url: URL) {
        guard let button = buttons[url] else { return }
        openURL = url
        fill()
        if let changes { parts.showLoading(changes, glyph: RailPullRequest.Glyph.refresh) }
        try? flyout.showAt(button)
        redraw()
    }

    private func close() {
        guard openURL != nil else { return }
        empty()
        redraw()
    }

    private func empty() {
        openURL = nil
        drawn = nil
        detail.child = nil
        ticks.clear()
        parts.forget()
    }

    private func fill() {
        guard let openURL, let changes, var cards else { return }
        let held = parts.leave()
        ticks.clear()
        cards.ticks = ticks
        cards.actions = leaving(cards.actions)
        if changes.pullRequest?.url == openURL {
            detail.child = cards.current(changes)
        } else {
            detail.child = changes.otherPullRequests.first { $0.pullRequest.url == openURL }.flatMap { cards.other($0) }
        }
        parts.restore(held)
        drawn = RailPullRequestParts.drawn(changes)
    }

    private func leaving(_ actions: RailActions) -> RailActions {
        let hide: @MainActor () -> Void = { [weak self] in _ = try? self?.flyout.hide() }
        let isOnHost = actions.isOnHost
        func closing(_ actions: RailPullRequestActions) -> RailPullRequestActions {
            var next = actions
            next.requestMerge = { hide(); actions.requestMerge($0) }
            next.draftFix = { hide(); actions.draftFix($0) }
            if isOnHost { next.setAutoFix = { hide(); actions.setAutoFix($0) } }
            return next
        }
        var next = actions
        next.openURL = { hide(); actions.openURL($0) }
        next.pullRequest = actions.pullRequest.map(closing)
        if let make = actions.otherPullRequest {
            next.otherPullRequest = { pullRequest in
                guard let made = make(pullRequest) else { return nil }
                return closing(made)
            }
        }
        return next
    }
}
