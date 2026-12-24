import Observation
import UWP
import WinUI

@MainActor
enum AgentReplyParts {
    enum Glyph {
        static let reply = "\u{E97A}"
        static let thread = "\u{E8F2}"
    }

    static func quote(_ quote: PersonalAgentReplyQuote, action: @escaping @MainActor () -> Void) -> Button {
        let bar = Border()
        bar.width = 2
        bar.cornerRadius = ConversationStyle.corners(1)
        bar.background = WindowsTheme.strongSeparator.brush
        let words = ConversationStyle.text(quote.line, size: ConversationStyle.captionSize, tone: .secondary, selectable: false,
                                           wraps: false)
        if quote == .deleted { words.fontStyle = .italic }
        let mark = ConversationStyle.icon(Glyph.reply, size: 10, brush: WindowsTheme.tertiaryText.brush)
        let line = Grid()
        line.columnSpacing = 6
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star])
        for (column, part) in ([bar, mark, words] as [FrameworkElement]).enumerated() {
            try? Grid.setColumn(part, Int32(column))
            line.children.append(part)
        }
        let button = Button()
        ComposerParts.styleFlat(button)
        button.padding = Thickness(left: 6, top: 4, right: 8, bottom: 4)
        button.maxWidth = ConversationStyle.sentBubbleMaximumWidth
        button.content = line
        button.click.addHandler { _, _ in action() }
        try? AutomationProperties.setName(button, L10n.string("Reply to") + ", " + quote.line)
        try? ToolTipService.setToolTip(button, L10n.string("View replies"))
        return button
    }

    static func indicator(_ count: Int?, action: @escaping @MainActor () -> Void) -> Button {
        let title = PersonalAgentReplyWords.title(count)
        let words = ConversationStyle.text(title, size: ConversationStyle.captionSize, tone: .secondary, selectable: false,
                                           wraps: false)
        words.fontWeight = UWP.FontWeight(weight: 500)
        let mark = ConversationStyle.icon(Glyph.thread, size: 11, brush: WindowsTheme.accent.brush)
        let button = pill([mark, words], fill: WindowsTheme.subtleFill, height: 24)
        button.click.addHandler { _, _ in action() }
        try? AutomationProperties.setName(button, title)
        return button
    }

    static func pill(_ parts: [UIElement], fill: ThemeColor, height: Double) -> Button {
        let button = Button()
        ComposerParts.styleFlat(button, rest: fill.brush, border: WindowsTheme.separator.brush, radius: height / 2)
        button.height = height
        button.padding = Thickness(left: 9, top: 0, right: 9, bottom: 0)
        button.content = ConversationStyle.row(parts, spacing: 5)
        return button
    }
}

@MainActor
final class AgentReplyPanel {
    private struct Reading: Equatable {
        enum Earlier: Equatable { case none, ready, loading, failed(String) }

        var root: String
        var rows: [AgentMessage]
        var earlier = Earlier.none
        var failure: String?
    }

    private static let shortest: Double = 140
    private static let roomAbove: Double = 72

    let view = Grid()
    private let center: PersonalAgentCenter
    private let list: AgentMessageList
    private let log: QAEventLog
    private let failure = Border()
    private let earlier = StackPanel()
    private let empty = ConversationStyle.text(L10n.string("No replies loaded"), size: ConversationStyle.calloutSize,
                                               tone: .secondary, selectable: false)
    private let stack = StackPanel()
    private let scroll: EndFollowingScroll
    private let newest: Button
    private var shown: Reading?
    private var seenLast: String?
    private var readAhead = PersonalAgentReplyReadAhead()
    private var reads = 0

    var isOpen: Bool { shown != nil }

    init(_ center: PersonalAgentCenter, doors: AgentMessageList.Doors, log: QAEventLog) {
        self.center = center
        self.log = log
        list = AgentMessageList(center, doors: doors)
        scroll = EndFollowingScroll(stack)
        newest = AgentReplyParts.pill([
            ConversationStyle.icon(ComposerParts.Glyph.arrowDown, size: 10),
            ConversationStyle.text(L10n.string("New replies"), size: ConversationStyle.captionSize, selectable: false,
                                   wraps: false)
        ], fill: WindowsTheme.elevated, height: 26)
        layOut()
    }

    func follow() {
        reads += 1
        let current = reads
        let next = withObservationTracking { read() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, current == self.reads else { return }
                self.follow()
            }
        }
        draw(next)
    }

    func stop() { reads += 1 }

    func fit(under height: Double) { scroll.view.maxHeight = max(Self.shortest, height - Self.roomAbove) }

    private func layOut() {
        view.visibility = .collapsed
        view.verticalAlignment = .bottom
        view.children.append(CardShadow(cornerRadius: WindowsTheme.composerCornerRadius, fill: WindowsTheme.elevated).view)
        let card = Border()
        card.background = WindowsTheme.elevated.brush
        card.borderBrush = WindowsTheme.separator.brush
        card.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        card.cornerRadius = ConversationStyle.corners(WindowsTheme.composerCornerRadius)
        let rows = Grid()
        MailParts.rows(rows, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto])
        card.child = rows
        view.children.append(card)
        try? AutomationProperties.setName(view, L10n.string("Replies"))

        rows.children.append(heading())
        failure.margin = Thickness(left: 14, top: 8, right: 14, bottom: 0)
        try? Grid.setRow(failure, 1)
        rows.children.append(failure)

        stack.padding = Thickness(left: 14, top: 12, right: 14, bottom: 12)
        earlier.orientation = .horizontal
        earlier.spacing = 8
        earlier.height = 28
        earlier.horizontalAlignment = .center
        earlier.margin = Thickness(left: 0, top: 0, right: 0, bottom: 8)
        empty.horizontalAlignment = .center
        empty.margin = Thickness(left: 0, top: 12, right: 0, bottom: 12)
        for part in [earlier, list.view, empty] as [UIElement] { stack.children.append(part) }
        scroll.earliest = { [weak self] in
            guard let shown = self?.shown, shown.earlier == .ready else { return nil }
            return shown.rows.first?.message.id ?? shown.root
        }
        scroll.loadEarlier = { [weak self] in self?.readAheadIfNeeded() }
        scroll.followingChanged = { [weak self] in self?.showNewest() }
        fit(under: 0)
        try? Grid.setRow(scroll.view, 2)
        rows.children.append(scroll.view)
        newest.horizontalAlignment = .center
        newest.verticalAlignment = .bottom
        newest.margin = Thickness(left: 0, top: 0, right: 0, bottom: 6)
        newest.click.addHandler { [weak self] _, _ in self?.scroll.showEnd() }
        try? AutomationProperties.setName(newest, L10n.string("New replies"))
        try? ToolTipService.setToolTip(newest, L10n.string("Scroll to new replies"))
        try? Grid.setRow(newest, 2)
        rows.children.append(newest)
        for part in [failure, earlier, empty, newest] as [UIElement] { ConnectorSetupParts.show(part, when: false) }
    }

    private func heading() -> Border {
        let line = Grid()
        line.columnSpacing = 6
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let title = ComposerParts.label(L10n.string("Replies"), size: 13, color: WindowsTheme.text, weight: 600)
        let cancel = ConversationStyle.Glyph.cancel
        let close = MailParts.iconButton(cancel, name: L10n.string("Close replies"), size: 11) { [center] in center.closeReplies() }
        let mark = ConversationStyle.icon(AgentReplyParts.Glyph.thread, size: 12)
        for (column, part) in ([mark, title, close] as [FrameworkElement]).enumerated() {
            part.verticalAlignment = .center
            try? Grid.setColumn(part, Int32(column))
            line.children.append(part)
        }
        let frame = Border()
        frame.height = 40
        frame.padding = Thickness(left: 14, top: 0, right: 8, bottom: 0)
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        frame.child = line
        return frame
    }

    private var thread: PersonalAgentReplyThread? {
        guard let replies = center.conversation?.replies, let root = replies.focus?.rootID else { return nil }
        return replies.threads[root]
    }

    private func read() -> Reading? {
        guard let agent = center.selected, let conversation = center.conversation, let thread else { return nil }
        let rows = list.read(thread.messages, in: conversation, from: agent, isInThread: true)
        var next = Reading(root: thread.rootID, rows: rows)
        if thread.isLoadingOlder {
            next.earlier = .loading
        } else if let failure = thread.olderFailure {
            next.earlier = .failed(failure.message)
        } else if thread.cursor != .end {
            next.earlier = .ready
        }
        next.failure = thread.latestFailure?.message
        return next
    }

    private func draw(_ next: Reading?) {
        guard next != shown else { return }
        let old = shown
        shown = next
        guard let next else {
            view.visibility = .collapsed
            list.show([])
            return log.write("agent replies: closed")
        }
        if old?.root != next.root {
            scroll.reset()
            seenLast = nil
            readAhead = PersonalAgentReplyReadAhead()
        }
        if old?.failure != next.failure {
            failure.child = next.failure.map { detail in
                let notice = AgentParts.notice(L10n.string("Replies could not be refreshed."), buttons: [
                    SidePanelParts.segment(L10n.string("Try again"), isOn: false) { [center] in
                        Task { await center.refreshFocusedReplies() }
                    }
                ])
                try? ToolTipService.setToolTip(notice, detail)
                return notice
            }
            ConnectorSetupParts.show(failure, when: next.failure != nil)
        }
        if old?.earlier != next.earlier { drawEarlier(next.earlier) }
        ConnectorSetupParts.show(empty, when: next.rows.isEmpty && next.earlier == .none)
        view.visibility = .visible
        let ids = next.rows.map(\.message.id)
        scroll.change(from: old?.root == next.root ? old?.rows.map(\.message.id) ?? [] : [], to: ids) { list.show(next.rows) }
        showNewest()
        if old?.root != next.root || old?.rows.count != next.rows.count { log.write("agent replies: \(ids.count)") }
        if scroll.view.scrollableHeight <= 1 { readAheadIfNeeded() }
    }

    private func drawEarlier(_ state: Reading.Earlier) {
        earlier.children.clear()
        ConnectorSetupParts.show(earlier, when: state != .none)
        func words(_ text: String) -> TextBlock {
            ComposerParts.label(text, size: ConversationStyle.captionSize, weight: 400)
        }
        func read(_ title: String) -> Button {
            SidePanelParts.segment(L10n.string(title), isOn: false) { [center] in Task { await center.loadOlderReplies() } }
        }
        switch state {
        case .none: return
        case .ready: earlier.children.append(read("Load earlier replies"))
        case .loading:
            earlier.children.append(ConversationStyle.spinner(size: 12))
            earlier.children.append(words(L10n.string("Loading earlier replies…")))
        case let .failed(detail):
            let note = words(L10n.string("Earlier replies could not be loaded."))
            try? ToolTipService.setToolTip(note, detail)
            earlier.children.append(note)
            earlier.children.append(read("Try again"))
        }
    }

    private func readAheadIfNeeded() {
        guard let thread, readAhead.shouldRead(thread) else { return }
        Task { [center] in await center.loadOlderReplies() }
    }

    private func showNewest() {
        let last = shown?.rows.last?.message.id
        if scroll.isFollowing { seenLast = last }
        ConnectorSetupParts.show(newest, when: !scroll.isFollowing && seenLast != nil && last != seenLast)
    }
}
