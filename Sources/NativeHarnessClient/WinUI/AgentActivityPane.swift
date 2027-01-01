import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class AgentActivityPane {
    struct Doors {
        var close: @MainActor () -> Void
        var toggleDetails: @MainActor () -> Void
    }

    struct Notice: Equatable {
        enum Kind { case items, earlierTurns }

        let kind: Kind
        let failure: PersonalAgentFailure?
        var isWorking = false

        var words: String {
            L10n.string(kind == .items ? "Some steps of this task could not be loaded." : "Earlier turns could not be loaded.")
        }

        static func all(in history: PersonalAgentActivityHistory, after shown: [Notice] = []) -> [Notice] {
            guard history.phase == .loaded else { return [] }
            var notices: [Notice] = []
            if let first = history.turns.first(where: { history.itemFailures[$0.id] != nil })?.id {
                notices.append(Notice(kind: .items, failure: history.itemFailures[first],
                                      isWorking: history.itemFailures.keys.contains(where: history.loadingItems.contains)))
            }
            if let failure = history.earlierTurnsFailure {
                notices.append(Notice(kind: .earlierTurns, failure: failure))
            } else if history.isLoadingEarlierTurns, let failed = shown.first(where: { $0.kind == .earlierTurns }) {
                notices.append(Notice(kind: .earlierTurns, failure: failed.failure, isWorking: true))
            }
            return notices
        }
    }

    let view = Grid()
    let reading: PersonalAgentActivityReading
    private let center: PersonalAgentCenter
    private let agent: PersonalAgent
    private let doors: Doors
    private(set) lazy var toolbar = makeToolbar()
    private let back: Button
    private let refresh: Button
    private let details = AgentParts.detailsButton()
    private let notices = StackPanel()
    private let slot = Border()
    private let timeline = ConversationTimeline()
    private let cache = ConversationProjectionCache()
    private var shown: PersonalAgentActivityHistory?
    private var drawnNotices: [Notice] = []
    private var retryButtons: [Button] = []
    private var reads = 0

    init(_ reading: PersonalAgentActivityReading, of agent: PersonalAgent, in center: PersonalAgentCenter, doors: Doors) {
        self.reading = reading
        self.agent = agent
        self.center = center
        self.doors = doors
        back = AgentParts.headerButton(ConversationStyle.Glyph.chevronLeft, name: L10n.format("Back to %@", agent.name))
        refresh = AgentParts.headerButton(ComposerParts.Glyph.retry, name: L10n.string("Refresh task"))
        view.background = ComposerParts.clear
        MailParts.rows(view, [SidebarStyle.auto, SidebarStyle.star])
        notices.spacing = 8
        WindowsTheme.conversationColumn(notices, top: 8, bottom: 8)
        view.children.append(notices)
        try? Grid.setRow(slot, 1)
        view.children.append(slot)
        back.click.addHandler { [weak self] _, _ in self?.doors.close() }
        refresh.click.addHandler { [weak self] _, _ in
            if let self, !PressUnderWay.isUnderWay(self.refresh) { self.center.reloadActivity() }
        }
        details.click.addHandler { [weak self] _, _ in self?.doors.toggleDetails() }
        timeline.links.opensOnlyPages = true
        timeline.pinsMessage = false
        timeline.loadMoreItems = { [center] in center.loadActivityItems(of: $0) }
        for part in [view, toolbar] {
            part.keyDown.addHandler { [weak self] _, args in
                guard let self, let args, args.key == .escape, !args.handled else { return }
                args.handled = true
                self.doors.close()
            }
        }
        follow()
    }

    var isPaused: Bool {
        get { timeline.isPaused }
        set {
            guard newValue != timeline.isPaused else { return }
            timeline.isPaused = newValue
            if newValue { stop() } else { follow() }
        }
    }

    func stop() { reads += 1 }

    func showDetails(isOn: Bool) { AgentParts.mark(details, isOn: isOn) }

    func focus() { _ = try? refresh.focus(.programmatic) }

    var headingButtons: [FrameworkElement] { [back, refresh, details] }

    private var backTitle: String { L10n.format("Back to %@", agent.name) }

    private func makeToolbar() -> Grid {
        let title = ComposerParts.label(reading.activity.title, size: 13, color: WindowsTheme.text, weight: 600)
        let line = Grid()
        line.columnSpacing = 8
        line.horizontalAlignment = .left
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        var parts: [FrameworkElement] = [back, ComposerParts.glyph(AgentParts.glyph(reading.activity), size: 13), title]
        if let status = PersonalAgentDetailWords.status(reading.activity) {
            parts.append(ComposerParts.label(status, size: ConversationStyle.captionSize, weight: 400))
        }
        for (column, part) in parts.enumerated() {
            part.verticalAlignment = .center
            try? Grid.setColumn(part, Int32(column))
            line.children.append(part)
        }
        return AgentParts.heading(line, [refresh, details])
    }

    private func follow() {
        reads += 1
        let current = reads
        let next = withObservationTracking { reading.history } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, current == self.reads else { return }
                self.follow()
            }
        }
        draw(next)
    }

    private func draw(_ next: PersonalAgentActivityHistory) {
        guard next != shown else { return }
        shown = next
        let held = KeptKeyboard(in: slot.child as? StackPanel)
        PressUnderWay.show(next.phase == .loading, on: refresh)
        drawNotices(next)
        switch next.phase {
        case .loading:
            slot.child = Self.page([ConversationStyle.spinner(size: 16), Self.words(L10n.string("Loading task…"))], spacing: 10)
        case .missing: say(L10n.string("This task is no longer available."), glyph: ConversationStyle.Glyph.question)
        case let .failed(failure): say(failure.message, glyph: ConversationStyle.Glyph.warning, canRetry: true)
        case .loaded where next.isEmpty: say(L10n.string("This task has no turns yet."), glyph: ConversationStyle.Glyph.message)
        case .loaded:
            slot.child = timeline.view
            timeline.loadEarlier = next.hasEarlierTurns ? { [center] in center.loadEarlierActivityTurns() } : nil
            timeline.show(cache.codex(next.state, workspaceURL: URL(filePath: "/"), historySelection: nil),
                          conversationID: "dot:" + next.threadID)
        }
        if let held, !held.returns(to: slot.child as? StackPanel) { WindowKeyboard.give(to: refresh) }
    }

    private func drawNotices(_ next: PersonalAgentActivityHistory) {
        let old = drawnNotices, wanted = Notice.all(in: next, after: old)
        guard wanted != old else { return }
        drawnNotices = wanted
        let held = zip(old, retryButtons).first { $0.1.focusState != .unfocused }?.0.kind
        notices.children.clear()
        retryButtons = wanted.map { notice in
            let button = ConversationStyle.grayButton(L10n.string("Try again")) { [center] in
                switch notice.kind {
                case .items: center.retryActivityItems()
                case .earlierTurns: center.loadEarlierActivityTurns()
                }
            }
            let line = AgentParts.notice(notice.words, isWorking: notice.isWorking, buttons: [button])
            HoverHint.show(notice.failure?.message, on: button, over: line)
            notices.children.append(line)
            return button
        }
        ConnectorSetupParts.show(notices, when: !wanted.isEmpty)
        if let held, let index = wanted.firstIndex(where: { $0.kind == held }) {
            try? notices.updateLayout()
            WindowKeyboard.give(to: retryButtons[index])
        }
        for notice in wanted where !notice.isWorking && !old.contains(notice) { ScreenReader.say(notice.words, from: view) }
    }

    private func say(_ words: String, glyph: String, canRetry: Bool = false) {
        var buttons: [FrameworkElement] = []
        if canRetry {
            buttons.append(ConversationStyle.grayButton(L10n.string("Try again")) { [center] in center.reloadActivity() })
        }
        buttons.append(ConversationStyle.grayButton(backTitle) { [weak self] in self?.doors.close() })
        slot.child = Self.page([ConversationStyle.icon(glyph, size: 22, brush: WindowsTheme.tertiaryText.brush), Self.words(words),
                                ConnectorSetupParts.line(spacing: 12, buttons)], spacing: 12)
    }

    private static func words(_ words: String) -> TextBlock {
        let block = ConversationStyle.prose(words, size: ConversationStyle.calloutSize, tone: .secondary)
        block.textAlignment = .center
        block.maxWidth = 360
        return block
    }

    private static func page(_ parts: [FrameworkElement], spacing: Double) -> StackPanel {
        let page = ConnectorSetupParts.column(spacing: spacing, parts)
        page.margin = Thickness(left: 32, top: 32, right: 32, bottom: 32)
        page.horizontalAlignment = .center
        page.verticalAlignment = .center
        for part in parts { part.horizontalAlignment = .center }
        return page
    }
}
