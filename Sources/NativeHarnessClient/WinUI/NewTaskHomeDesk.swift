import Foundation
import UWP
import WinUI

@MainActor
final class NewTaskHomeDesk {
    let main = StackPanel()
    let side = StackPanel()
    let finished = StackPanel()
    let day = Grid()
    var onAction: (NewTaskHomeAction) -> Void = { _ in }
    var onRedraw: () -> Void = {}

    private let pullRequests: TaskPullRequestMonitor?
    private let log: QAEventLog
    private let screenID = UUID()
    private let sections: [DeskZone: DeskSection] = [
        .waiting: DeskSection(), .running: DeskSection(), .finished: DeskSection(), .today: DeskSection(rowSpacing: 0),
    ]
    private let work = StackPanel()
    private let dayLines = StackPanel()
    private let axis = DeskAxisView()
    private let axisShadow = CardShadow(cornerRadius: WindowsTheme.panelCornerRadius, fill: WindowsTheme.elevated)
    private var places: [DeskZone: [String]] = [:]
    private var unfolded: Set<DeskReading.Fold> = []
    private var targets: [TaskPullRequestTarget] = []
    private var markRead: ([UUID]) -> Void = { _ in }
    private var placement: DeskReading.Placement?
    private var loggedSummary: String?
    private var made: [HomeRowFocus.Row] = []

    init(pullRequests: TaskPullRequestMonitor?, log: QAEventLog) {
        self.pullRequests = pullRequests
        self.log = log
        main.spacing = 18
        side.spacing = 20
        work.spacing = 14
        main.verticalAlignment = .top
        finished.verticalAlignment = .top
        MailParts.rows(day, [SidebarStyle.auto, SidebarStyle.star])
        day.children.append(dayLines)
        for part in [axisShadow.view, axis.view] as [FrameworkElement] {
            part.margin = Thickness(left: 0, top: 8, right: 0, bottom: 16)
            try? Grid.setRow(part, 1)
            day.children.append(part)
        }
        try? AutomationProperties.setName(day, L10n.string("Today"))
        axis.onChoose = { [weak self] choice in
            switch choice {
            case let .event(event): self?.onAction(.openEvent(event))
            case let .schedule(id): self?.onAction(.openSchedule(id))
            case .ran: self?.fold(.ran)
            }
        }
        TextScale.shared.follow(self) { [weak self] in
            guard let self else { return }
            for section in self.sections.values { section.forget() }
            self.onRedraw()
        }
    }

    func reset() {
        places = [:]
        unfolded = []
        loggedSummary = nil
        axis.reset()
    }

    func hide() {
        guard !targets.isEmpty else { return }
        targets = []
        pullRequests?.showHome([], screen: screenID)
    }

    func read(_ activity: NewTaskHomeActivity, folder: URL?, layout: DeskLayout, replyTaskID: UUID?,
              mail: [MailThreadSummary], calendar: DeskCalendar?) -> DeskReading {
        markRead = activity.onMarkRead
        let pullRequests = pullRequests
        var desk = activity.desk { pullRequests?.pullRequest(for: $0) }.keeping(places)
        if let calendar { desk.setEvents(calendar.events, now: activity.now) }
        return DeskReading(desk, of: activity, folder: folder, layout: layout, unfolded: unfolded, replyTaskID: replyTaskID,
                           mail: mail, calendar: calendar)
    }

    func show(_ reading: DeskReading) {
        places = Desk.places(places, listing: reading.listed)
        if reading.targets != targets {
            targets = reading.targets
            pullRequests?.showHome(reading.targets, screen: screenID)
        }
        if reading.summary != loggedSummary {
            loggedSummary = reading.summary
            log.write("home desk: \(reading.summary)")
        }
        let focus = HomeRowFocus(in: rows)
        for (zone, section) in sections {
            section.show(reading.sections[zone]) { [weak self] in self?.drawn($0) ?? .init(row: $0, view: Grid(), rows: []) }
        }
        work.visibility = reading.sections[.running] == nil && reading.sections[.finished] == nil ? .collapsed : .visible
        axis.show(reading.axis)
        place(reading.placement)
        focus?.restore(in: rows)
    }

    private var rows: [HomeRowFocus.Row] {
        [DeskZone.waiting, .running, .finished, .today].flatMap { sections[$0]?.focusable ?? [] }
    }

    private func drawn(_ row: DeskReading.Row) -> DeskSection.Drawn {
        made = []
        defer { made = [] }
        let view = make(row)
        return .init(row: row, view: view, rows: made)
    }

    private func button(_ key: String, vertical: Double = 0, isAnswering: Bool = false) -> Button {
        let button = HomeRows.button(vertical: vertical, isAnswering: isAnswering)
        made.append(.init(key: key, button: button))
        return button
    }

    private func place(_ placement: DeskReading.Placement) {
        guard placement != self.placement else { return }
        self.placement = placement
        for panel in [main, side, finished, work, dayLines] { panel.children.clear() }
        guard let waiting = sections[.waiting]?.view, let today = sections[.today]?.view,
              let running = sections[.running]?.view, let done = sections[.finished]?.view else { return }
        if placement != .zones {
            work.children.append(running)
            work.children.append(done)
        }
        switch placement {
        case .quiet:
            main.children.append(today)
        case .one:
            main.children.append(waiting)
            main.children.append(work)
            main.children.append(today)
        case .two:
            main.children.append(waiting)
            side.children.append(today)
            side.children.append(work)
        case .zones:
            main.children.append(waiting)
            finished.children.append(done)
            side.children.append(running)
            dayLines.children.append(today)
        }
    }

    private func make(_ row: DeskReading.Row) -> FrameworkElement {
        switch row {
        case .nothingWaiting: Self.nothingWaiting()
        case let .waiting(row): waitingRow(row)
        case let .family(row): familyRow(row)
        case let .finished(row): finishedRow(row)
        case let .run(row): runRow(row)
        case let .event(row): eventRow(row)
        case let .fold(fold, words): foldRow(fold, words)
        case let .mail(count, isFirst): Self.mailRow(count, isFirst: isFirst)
        case let .message(row): Self.messageRow(row)
        }
    }

    private static func nothingWaiting() -> FrameworkElement {
        let row = ConversationStyle.row([
            HomeRows.mark(HomeRows.smallGlyph(HomeRows.Glyph.checkmark)),
            ComposerParts.label(L10n.string("Nothing is waiting on you"), size: 13, weight: 400),
        ], spacing: HomeRows.markSpacing)
        SidebarStyle.least(32, of: row)
        row.margin = Thickness(left: HomeRows.padding, top: 0, right: HomeRows.padding, bottom: 0)
        return row
    }

    private static func color(_ tone: DeskWaitingTone) -> ThemeColor {
        switch tone {
        case .approval: SidebarStyle.green
        case .attention: SidebarStyle.orange
        case .failure: SidebarStyle.red
        case .report: WindowsTheme.accent
        }
    }

    private static func wordColor(_ tone: DeskWaitingTone) -> ThemeColor {
        switch tone {
        case .approval: HomeRows.Words.green
        case .attention: HomeRows.Words.orange
        case .failure: HomeRows.Words.red
        case .report: WindowsTheme.accentText
        }
    }

    private static func time(_ words: String) -> TextBlock {
        ConversationStyle.steady(ComposerParts.label(words, size: 12, weight: 400))
    }

    private static func icon(_ harness: HarnessKind) -> [FrameworkElement] {
        HarnessIcon.element(for: harness, size: 14).map { [$0] } ?? []
    }

    private func waitingRow(_ row: DeskReading.WaitingRow) -> FrameworkElement {
        let button = button("\(row.id)", vertical: 6, isAnswering: row.isAnswering)
        let content = Grid()
        content.columnSpacing = 9
        SidebarStyle.columns(content, [SidebarStyle.pixels(3), SidebarStyle.star, SidebarStyle.auto])
        let bar = Border()
        bar.background = Self.color(row.tone).brush
        bar.cornerRadius = ComposerParts.corners(1.5)
        bar.margin = Thickness(left: 0, top: 2, right: 0, bottom: 2)
        content.children.append(bar)

        let words = StackPanel()
        words.spacing = 3
        words.verticalAlignment = .center
        let mark = HomeRows.mark(row.status.map(SidebarStatusMark.view)
            ?? HomeRows.smallGlyph(HomeRows.Glyph.checksFailed, color: SidebarStyle.red))
        words.children.append(HomeRows.line(
            leading: [mark, ComposerParts.label(row.label, size: 12, color: Self.wordColor(row.tone), weight: 600)]
                + Self.icon(row.harness),
            title: ComposerParts.label(row.title, size: 13, color: WindowsTheme.text),
            place: ComposerParts.label(row.place, size: 12, weight: 400), trailing: Self.time(row.time)))
        if let detail = row.detail { words.children.append(Self.detail(detail, lines: row.detailLines)) }
        try? Grid.setColumn(words, 1)
        content.children.append(words)
        let chevron = HomeRows.chevron(replies: true, isAnswering: row.isAnswering)
        try? Grid.setColumn(chevron, 2)
        content.children.append(chevron)
        button.content = content
        try? AutomationProperties.setName(button, "\(row.label) \(row.title), \(row.place)")
        return answered(button, id: row.id, isAnswering: row.isAnswering, title: row.title,
                        facts: [row.harness.displayName, row.detail?.text, row.time], chevron: chevron,
                        canMarkRead: row.canMarkRead)
    }

    private static func detail(_ detail: DeskWaitingDetail, lines: Int) -> FrameworkElement {
        let text = ComposerParts.label(detail.text, size: 12, weight: 400)
        guard detail.isCommand else {
            WholeWords.wrap(text, lines: Int32(lines))
            text.margin = Thickness(left: HomeRows.detailInset, top: 0, right: 0, bottom: 0)
            return text
        }
        text.fontFamily = ConversationStyle.codeFont()
        text.foreground = WindowsTheme.text.brush
        let chip = Border()
        chip.background = WindowsTheme.subtleFill.brush
        chip.borderBrush = WindowsTheme.separator.brush
        chip.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        chip.cornerRadius = ComposerParts.corners(5)
        chip.padding = Thickness(left: 6, top: 2, right: 6, bottom: 2)
        chip.margin = Thickness(left: HomeRows.detailInset, top: 0, right: 0, bottom: 0)
        chip.horizontalAlignment = .left
        chip.child = text
        return chip
    }

    private func answered(_ button: Button, id: UUID, isAnswering: Bool, title: String, facts: [String?],
                          chevron: FrameworkElement, canMarkRead: Bool) -> FrameworkElement {
        HomeRows.tell([isAnswering ? L10n.string("Selected") : nil] + facts, of: button)
        try? ToolTipService.setToolTip(button, title)
        button.click.addHandler { [weak self] _, _ in self?.onAction(isAnswering ? .openTask(id) : .reply(id)) }
        button.doubleTapped.addHandler { [weak self] _, _ in self?.onAction(.openTask(id)) }
        guard canMarkRead else {
            HomeRows.reveal(chevron, in: button, isAnswering: isAnswering)
            return button
        }
        let dismissable = HomeRows.withDismiss(button, chevron: chevron, isAnswering: isAnswering,
                                               label: L10n.string("Mark task as read")) { [weak self] in
            self?.markRead([id])
        }
        made.append(.init(key: "dismiss \(id)", button: dismissable.dismiss))
        return dismissable.view
    }

    private func familyRow(_ row: DeskReading.FamilyRow) -> FrameworkElement {
        let button = button("\(row.id)", vertical: 4)
        let content = Grid()
        content.columnSpacing = HomeRows.markSpacing
        SidebarStyle.columns(content, [SidebarStyle.star, SidebarStyle.auto])
        let words = StackPanel()
        words.spacing = 1
        words.verticalAlignment = .center
        words.children.append(HomeRows.line(
            leading: [HomeRows.mark(row.status.map(SidebarStatusMark.view) ?? Self.hollowDot())] + Self.icon(row.harness),
            title: ComposerParts.label(row.title, size: 13, color: WindowsTheme.text), place: nil,
            trailing: Self.time(row.elapsed ?? "")))
        words.children.append(Self.secondLine(row.facts))
        content.children.append(words)
        let chevron = HomeRows.chevron()
        HomeRows.reveal(chevron, in: button)
        try? Grid.setColumn(chevron, 1)
        content.children.append(chevron)
        button.content = content
        try? AutomationProperties.setName(button, "\(row.title), \(row.facts)")
        HomeRows.tell([row.harness.displayName, row.elapsed], of: button)
        try? ToolTipService.setToolTip(button, row.title)
        let id = row.id
        button.click.addHandler { [weak self] _, _ in self?.onAction(.openTask(id)) }
        guard !row.members.isEmpty else { return button }

        let members = StackPanel()
        for member in row.members { members.children.append(memberRow(member)) }
        let guide = Border()
        guide.width = 1
        guide.horizontalAlignment = .left
        guide.background = WindowsTheme.separator.brush
        guide.margin = Thickness(left: 17, top: 0, right: 0, bottom: 12)
        guide.isHitTestVisible = false
        let below = Grid()
        below.children.append(members)
        below.children.append(guide)
        let family = StackPanel()
        family.children.append(button)
        family.children.append(below)
        return family
    }

    private func memberRow(_ member: DeskReading.FamilyRow.Member) -> FrameworkElement {
        let button = button("\(member.id)")
        SidebarStyle.least(24, of: button)
        button.padding = Thickness(left: 31, top: 0, right: HomeRows.padding, bottom: 0)
        let note = Self.time(member.note ?? "")
        note.maxWidth = 120
        button.content = HomeRows.line(
            leading: [HomeRows.mark(SidebarStatusMark.view(member.status))],
            title: ComposerParts.label(member.title, size: 12, color: WindowsTheme.text, weight: 400), place: nil, trailing: note)
        try? AutomationProperties.setName(button, "\(member.title), \(member.status.accessibilityName)")
        HomeRows.tell([member.note], of: button)
        try? ToolTipService.setToolTip(button, member.title)
        let id = member.id
        button.click.addHandler { [weak self] _, _ in self?.onAction(.openTask(id)) }
        return button
    }

    private static func hollowDot() -> FrameworkElement {
        let dot = Ellipse()
        dot.width = 7
        dot.height = 7
        dot.stroke = WindowsTheme.tertiaryText.brush
        dot.strokeThickness = 1
        dot.horizontalAlignment = .center
        dot.verticalAlignment = .center
        return dot
    }

    private static func secondLine(_ words: String) -> TextBlock {
        let text = ComposerParts.label(words, size: 12, weight: 400)
        text.margin = Thickness(left: HomeRows.detailInset, top: 0, right: 0, bottom: 0)
        return text
    }

    private func finishedRow(_ row: DeskReading.FinishedRow) -> FrameworkElement {
        let button = button("\(row.id)", vertical: 4, isAnswering: row.isAnswering)
        let content = Grid()
        content.columnSpacing = HomeRows.markSpacing
        SidebarStyle.columns(content, [SidebarStyle.star, SidebarStyle.auto])
        let words = StackPanel()
        words.spacing = 1
        words.verticalAlignment = .center
        words.children.append(HomeRows.line(
            leading: [HomeRows.mark(SidebarStatusMark.view(.unread))] + Self.icon(row.harness),
            title: ComposerParts.label(row.title, size: 13, color: WindowsTheme.text, weight: 600), place: nil,
            trailing: Self.time(row.time)))
        words.children.append(Self.secondLine(row.facts))
        content.children.append(words)
        let chevron = HomeRows.chevron(replies: true, isAnswering: row.isAnswering)
        try? Grid.setColumn(chevron, 1)
        content.children.append(chevron)
        button.content = content
        try? AutomationProperties.setName(button, "\(row.title), \(row.facts)")
        return answered(button, id: row.id, isAnswering: row.isAnswering, title: row.title,
                        facts: [row.harness.displayName, row.time], chevron: chevron, canMarkRead: true)
    }

    private func runRow(_ row: DeskReading.RunRow) -> FrameworkElement {
        let button = button(row.id)
        let note = ComposerParts.label(row.note, size: 12, color: row.failed ? SidebarStyle.red : WindowsTheme.secondaryText,
                                       weight: 400)
        button.content = HomeRows.line(
            leading: [Self.clockTime(row.time), HomeRows.mark(HomeRows.smallGlyph(ComposerParts.Glyph.clock))],
            title: ComposerParts.label(row.name, size: 13, color: row.isPast ? WindowsTheme.secondaryText : WindowsTheme.text,
                                       weight: 400),
            place: nil, trailing: note)
        try? AutomationProperties.setName(button, "\(row.spokenTime) \(row.name), \(row.note)")
        try? ToolTipService.setToolTip(button, row.name)
        let schedule = row.schedule
        button.click.addHandler { [weak self] _, _ in self?.onAction(.openSchedule(schedule)) }
        return button
    }

    private func eventRow(_ row: DeskReading.EventRow) -> FrameworkElement {
        let button = button(DeskTodayItem.eventID(row.event.id))
        let bar = Border()
        bar.width = 3
        bar.cornerRadius = ComposerParts.corners(1.5)
        bar.horizontalAlignment = .center
        bar.background = CalendarParts.brush(row.color, row.isPast ? 0.45 : 1)
        button.content = HomeRows.line(
            leading: [Self.clockTime(row.time), HomeRows.mark(bar)],
            title: ComposerParts.label(row.title, size: 13, color: row.isPast ? WindowsTheme.secondaryText : WindowsTheme.text,
                                       weight: 400),
            place: nil, trailing: Self.time(row.note))
        let name = "\(row.spokenTime) \(row.title)"
        try? AutomationProperties.setName(button, row.note.isEmpty ? name : "\(name), \(row.note)")
        try? ToolTipService.setToolTip(button, row.title)
        let event = row.event
        button.click.addHandler { [weak self] _, _ in self?.onAction(.openEvent(event)) }
        return button
    }

    private static func clockTime(_ words: String) -> TextBlock {
        let time = ConversationStyle.steady(ComposerParts.label(words, size: 12, weight: 400))
        time.width = SidebarStyle.words(44, size: 12).value
        return time
    }

    private static func mailRow(_ count: Int, isFirst: Bool) -> FrameworkElement {
        let title = L10n.string("Unread mail")
        let row = ConversationStyle.row([
            HomeRows.mark(HomeRows.smallGlyph(MailParts.Glyph.mail)), ComposerParts.label(title, size: 13, color: WindowsTheme.text),
            ConversationStyle.steady(ComposerParts.label("\(count)", size: 13, weight: 400))
        ], spacing: 6)
        SidebarStyle.least(28, of: row)
        row.margin = Thickness(left: HomeRows.padding, top: isFirst ? 0 : 8, right: HomeRows.padding, bottom: 0)
        try? AutomationProperties.setName(row, "\(title), \(count)")
        return row
    }

    private static func messageRow(_ message: DeskReading.MessageRow) -> FrameworkElement {
        let name = message.sender.name ?? message.sender.address
        let row = Grid()
        row.columnSpacing = HomeRows.markSpacing
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star])
        let mark = MailParts.sender(message.sender, size: 18)
        mark.verticalAlignment = .center
        let sender = ComposerParts.label(name, size: 12, color: WindowsTheme.text, weight: 600)
        sender.maxWidth = 220
        for (column, part) in ([mark, sender, ComposerParts.label(message.subject, size: 12, weight: 400)] as [FrameworkElement])
            .enumerated() {
            try? Grid.setColumn(part, Int32(column))
            row.children.append(part)
        }
        SidebarStyle.least(26, of: row)
        row.margin = Thickness(left: 22, top: 0, right: HomeRows.padding, bottom: 0)
        try? AutomationProperties.setName(row, "\(name), \(message.subject)")
        return row
    }

    private func foldRow(_ fold: DeskReading.Fold, _ words: String) -> FrameworkElement {
        let button = button("fold \(fold)")
        let label = ComposerParts.label(words, size: fold == .recurring ? 13 : 12, weight: 400)
        switch fold {
        case .finished:
            label.margin = Thickness(left: HomeRows.detailInset, top: 0, right: 0, bottom: 0)
            button.content = label
        case .ran, .recurring:
            let glyph = fold == .ran ? ComposerParts.Glyph.clock : HomeRows.Glyph.recurring
            button.content = ConversationStyle.row(
                [Self.clockTime(""), HomeRows.mark(HomeRows.smallGlyph(glyph)), label], spacing: HomeRows.markSpacing)
        }
        try? AutomationProperties.setName(button, words)
        button.click.addHandler { [weak self] _, _ in self?.fold(fold) }
        return button
    }

    private func fold(_ fold: DeskReading.Fold) {
        unfolded.formSymmetricDifference([fold])
        onRedraw()
    }
}

@MainActor
private final class DeskSection {
    let view = StackPanel()
    private let title = StackPanel()
    private let rows = StackPanel()
    private var shown: DeskReading.Section?
    private var views: [String: Drawn] = [:]
    private var isForgotten = false

    struct Drawn {
        var row: DeskReading.Row
        var view: FrameworkElement
        var rows: [HomeRowFocus.Row]
    }

    var focusable: [HomeRowFocus.Row] { shown?.rows.flatMap { views[$0.id]?.rows ?? [] } ?? [] }

    init(rowSpacing: Double = 2) {
        title.orientation = .horizontal
        title.spacing = 7
        title.margin = Thickness(left: HomeRows.padding, top: 0, right: HomeRows.padding, bottom: 5 + rowSpacing)
        rows.spacing = rowSpacing
        view.children.append(title)
        view.children.append(rows)
        view.visibility = .collapsed
    }

    func forget() {
        views = [:]
        isForgotten = true
    }

    func show(_ section: DeskReading.Section?, make: (DeskReading.Row) -> Drawn) {
        guard section != shown || isForgotten else { return }
        isForgotten = false
        let old = shown
        shown = section
        view.visibility = section == nil ? .collapsed : .visible
        if section?.title != old?.title || section?.count != old?.count || section?.dot != old?.dot { showTitle(section) }
        var listed = Set<String>()
        let wanted = (section?.rows ?? []).filter { listed.insert($0.id).inserted }
        var kept: [String: Drawn] = [:]
        var changed: [Int] = []
        for (index, row) in wanted.enumerated() {
            if let view = views[row.id], view.row == row {
                kept[row.id] = view
            } else {
                kept[row.id] = make(row)
                changed.append(index)
            }
        }
        views = kept
        if wanted.map(\.id) == old?.rows.map(\.id) {
            for index in changed {
                if let view = kept[wanted[index].id]?.view { rows.children.setAt(UInt32(index), view) }
            }
        } else {
            rows.children.clear()
            for row in wanted { if let view = kept[row.id]?.view { rows.children.append(view) } }
        }
    }

    private func showTitle(_ section: DeskReading.Section?) {
        title.children.clear()
        guard let section else { return }
        let dot = Ellipse()
        dot.width = 7
        dot.height = 7
        dot.verticalAlignment = .center
        switch section.dot {
        case .orange: dot.fill = SidebarStyle.orange.brush
        case .accent: dot.fill = WindowsTheme.accent.brush
        case nil: dot.fill = ComposerParts.clear
        }
        title.children.append(dot)
        let words = ComposerParts.label(section.title, size: 14, color: WindowsTheme.text, weight: 600)
        try? AutomationProperties.setHeadingLevel(words, .level2)
        title.children.append(words)
        if let count = section.count { title.children.append(ConversationStyle.steady(ComposerParts.label(count, size: 12))) }
    }
}
