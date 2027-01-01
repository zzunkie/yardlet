import Foundation
import Observation
import UWP
import WinUI

@MainActor
struct ConversationScheduleDoors {
    let center: ScheduledTaskCenter
    let open: @MainActor (UUID) -> Void
}

@MainActor
final class ConversationResultRow {
    let view = Grid()
    private let title = ConversationStyle.text("", size: ConversationStyle.calloutSize, wraps: false)
    private let detail = ConversationStyle.text("", size: ConversationStyle.captionSize, tone: .secondary, wraps: false)
    private let button = HyperlinkButton()
    private let frame = Border()

    init(glyph: String, open: @escaping @MainActor () -> Void) {
        title.fontWeight = UWP.FontWeight(weight: 500)
        let words = StackPanel()
        words.spacing = 2
        words.verticalAlignment = .center
        words.children.append(title)
        words.children.append(detail)
        let label = ConversationStyle.text(L10n.string("Open"), size: ConversationStyle.captionSize, selectable: false,
                                           wraps: false)
        label.foreground = WindowsTheme.accentText.brush
        button.content = label
        button.padding = Thickness(left: 4, top: 2, right: 4, bottom: 2)
        button.verticalAlignment = .center
        button.click.addHandler { _, _ in open() }
        let mark = ConversationStyle.icon(glyph, size: 14)
        mark.minWidth = 18
        let row = Grid()
        row.columnSpacing = 10
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        try? Grid.setColumn(words, 1)
        try? Grid.setColumn(button, 2)
        row.children.append(mark)
        row.children.append(words)
        row.children.append(button)
        frame.borderBrush = WindowsTheme.strongSeparator.brush
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        frame.cornerRadius = ConversationStyle.corners(WindowsTheme.panelCornerRadius)
        frame.padding = Thickness(left: 14, top: 10, right: 14, bottom: 10)
        frame.child = row
        let column = ColumnDefinition()
        column.width = SidebarStyle.star
        column.maxWidth = 480
        view.columnDefinitions.append(column)
        view.margin = Thickness(left: 0, top: 6, right: 0, bottom: 6)
        view.children.append(frame)
    }

    func show(name: String, title: String, detail: String, opens: String?, isGone: Bool = false) {
        self.title.text = title
        self.title.foreground = ConversationStyle.brush(isGone ? .secondary : .primary)
        self.detail.text = detail
        button.visibility = opens == nil ? .collapsed : .visible
        if let opens {
            try? AutomationProperties.setName(button, opens)
            try? ToolTipService.setToolTip(button, opens)
        }
        try? AutomationProperties.setName(frame, name)
    }

    static func setting(_ change: ConversationSettingChange, links: ConversationLinks) -> UIElement {
        let destination = YardletSettingCatalog.setting(change.settingID)?.destination
        let row = ConversationResultRow(glyph: ConversationStyle.Glyph.gear) {
            if let destination { links.openSettings?(destination) }
        }
        row.show(name: L10n.format("Changed setting: %@", change.title), title: change.title,
                 detail: L10n.format("%@ → %@", change.from, change.to),
                 opens: destination == nil || links.openSettings == nil ? nil : L10n.format("Open %@ in Settings", change.title))
        return row.view
    }
}

@MainActor
final class ScheduleCreatedRow {
    struct Reading: Equatable {
        var name: String
        var detail: String
        var isGone = false
        var opens = false

        @MainActor init(_ creation: ConversationScheduleCreation, center: ScheduledTaskCenter?) {
            name = creation.name
            guard let center else {
                detail = L10n.string("Scheduled task")
                return
            }
            guard let schedule = center.schedule(id: creation.scheduleID) else {
                detail = L10n.string("Deleted")
                isGone = true
                return
            }
            name = schedule.name
            opens = true
            let now = center.displayNow
            let status = ScheduleText.status(schedule, nextRun: center.nextRun(of: schedule),
                                             isStarting: center.startingIDs.contains(schedule.id), now: now)
            if case .once = schedule.trigger {
                detail = L10n.string("Once") + " · " + status
            } else {
                detail = ScheduleText.summary(schedule.trigger, now: now) + " · " + status
            }
        }
    }

    var view: UIElement { row.view }
    private let row: ConversationResultRow
    private let creation: ConversationScheduleCreation
    private let center: ScheduledTaskCenter?
    private var shown: Reading?
    private var generation = 0

    init(_ creation: ConversationScheduleCreation, doors: ConversationScheduleDoors?) {
        self.creation = creation
        center = doors?.center
        row = ConversationResultRow(glyph: ConversationStyle.Glyph.clock) { doors?.open(creation.scheduleID) }
        show(Reading(creation, center: center))
        guard center != nil else { return }
        row.view.loaded.addHandler { [weak self] _, _ in self?.follow() }
        row.view.onLeavingPage { [weak self] in self?.generation += 1 }
    }

    private func follow() {
        generation += 1
        let current = generation
        let reading = withObservationTracking {
            Reading(creation, center: center)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        show(reading)
    }

    private func show(_ reading: Reading) {
        guard reading != shown else { return }
        shown = reading
        row.show(name: L10n.format("Scheduled task %@", reading.name), title: reading.name, detail: reading.detail,
                 opens: reading.opens ? L10n.format("Open %@ in Scheduled tasks", reading.name) : nil, isGone: reading.isGone)
    }
}

@MainActor
final class ProposedPlanCard {
    let view = Border()
    let texts: FindableTexts
    private let title = ConversationStyle.text("", size: ConversationStyle.captionSize, tone: .secondary, semibold: true,
                                               selectable: false, wraps: false)
    private let head = Grid()
    private let stack = StackPanel()
    private let markdown: GrowingMarkdown
    private let copied: Copied
    private var isWriting: Bool?
    private var spinner: FrameworkElement?
    private var copy: Button?

    init(_ text: String, id: String, isWriting: Bool, dialect: TranscriptMarkdownDialect, links: ConversationLinks,
         answers: ConversationDisclosureChoices) {
        let copied = Copied(text)
        self.copied = copied
        texts = FindableTexts()
        texts.menu = MessageTextMenu { copied.text }
        markdown = GrowingMarkdown(id: id, choices: answers, dialect: dialect, texts: texts, links: links)
        head.columnSpacing = 7
        SidebarStyle.columns(head, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star])
        title.verticalAlignment = .center
        try? Grid.setColumn(title, 1)
        head.children.append(ConversationStyle.icon(ConversationStyle.Glyph.list, size: 12))
        head.children.append(title)
        stack.spacing = 10
        stack.children.append(head)
        view.background = WindowsTheme.elevated.brush
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        view.cornerRadius = ConversationStyle.corners(ConversationStyle.cardCornerRadius)
        view.padding = Thickness(left: 14, top: 14, right: 14, bottom: 14)
        view.child = stack
        show(text, isWriting: isWriting)
    }

    func show(_ text: String, isWriting: Bool) {
        if text != copied.text || isWriting != self.isWriting {
            copied.text = text
            self.isWriting = isWriting
            markdown.show(text, isStreaming: isWriting)
        }
        let words = L10n.string(isWriting ? "Writing plan" : "Plan")
        if title.text != words {
            title.text = words
            try? AutomationProperties.setName(view, words)
        }
        let hasText = !text.allSatisfy(\.isWhitespace)
        if hasText != (stack.children.size > 1) {
            if hasText { stack.children.append(markdown.view) } else { stack.children.removeAtEnd() }
        }
        showProgress(isWriting)
        showCopy(!isWriting)
    }

    private func showProgress(_ shows: Bool) {
        guard shows != (spinner != nil) else { return }
        if shows {
            let ring: FrameworkElement = DesignProgressParts.working(ConversationStyle.look.isDesign, size: 11)
            try? Grid.setColumn(ring, 2)
            head.children.append(ring)
            spinner = ring
        } else {
            remove(spinner)
            spinner = nil
        }
    }

    private func showCopy(_ shows: Bool) {
        guard shows != (copy != nil) else { return }
        if shows {
            let copied = copied
            let button = ConversationStyle.copyButton(L10n.string("Copy plan")) { copied.text }
            button.horizontalAlignment = .right
            try? Grid.setColumn(button, 3)
            head.children.append(button)
            copy = button
        } else {
            remove(copy)
            copy = nil
        }
    }

    private func remove(_ element: FrameworkElement?) {
        var index: UInt32 = 0
        if let element, head.children.indexOf(element, &index) { head.children.removeAt(index) }
    }

    private final class Copied {
        var text: String

        init(_ text: String) { self.text = text }
    }
}

@MainActor
final class ProviderNoticeLines {
    let view = StackPanel()
    private var shown: Reading?
    private var expiry: Task<Void, Never>?

    struct Reading: Equatable {
        var reconnecting = false
        var resumed = false
        var warning: HarnessRateLimit?

        init(_ notices: TaskProviderNotices?, now: Date = Date()) {
            guard let notices else { return }
            reconnecting = notices.reconnecting
            resumed = notices.resumedAfterRestart
            warning = notices.limitWarning.flatMap { ($0.resetsAt ?? .distantFuture) > now ? $0 : nil }
        }

        var isEmpty: Bool { !reconnecting && !resumed && warning == nil }
    }

    init() {
        view.spacing = 4
        view.visibility = .collapsed
    }

    func show(_ notices: TaskProviderNotices?) {
        let reading = Reading(notices)
        guard reading != shown else { return }
        shown = reading
        view.children.clear()
        if reading.reconnecting { add("\u{F384}", L10n.string("Reconnecting")) }
        if reading.resumed {
            add("\u{E72C}", L10n.string("Yardlet restarted while this task was working, so it picked up where it left off."),
                lines: 2)
        }
        if let warning = reading.warning {
            add(ConversationStyle.Glyph.gauge, ProviderNoticeText.limitWarning(warning),
                brush: ConversationStyle.orange.solid.brush)
        }
        view.visibility = reading.isEmpty ? .collapsed : .visible
        expiry?.cancel()
        expiry = reading.warning?.resetsAt.map { reset in
            Task { @MainActor [weak self] in
                await UsageLimitAutoContinue.wait(until: reset)
                if !Task.isCancelled { self?.show(notices) }
            }
        }
    }

    private func add(_ glyph: String, _ text: String, lines: Int32 = 1, brush: SolidColorBrush? = nil) {
        let row = Grid()
        row.columnSpacing = 6
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star])
        let mark = ConversationStyle.icon(glyph, size: 12)
        let words = lines > 1 ? ConversationStyle.prose(text, size: ConversationStyle.captionSize, tone: .secondary)
            : ConversationStyle.text(text, size: ConversationStyle.captionSize, tone: .secondary, wraps: false)
        words.maxLines = lines
        words.textTrimming = .characterEllipsis
        if let brush {
            mark.foreground = brush
            words.foreground = brush
        }
        try? Grid.setColumn(words, 1)
        row.children.append(mark)
        row.children.append(words)
        view.children.append(row)
    }
}
