import Foundation
import UWP
import WinUI

@MainActor
final class DesignHomeColumn {
    let view = StackPanel()
    let running = StackPanel()
    var onAction: (NewTaskHomeAction) -> Void = { _ in }
    var onApprove: (DesignHomeReading.Card, Bool) -> Void = { _, _ in }
    var onMarkRead: ([UUID]) -> Void = { _ in }
    var onToggle: (Fold) -> Void = { _ in }
    var isQuiet = false

    enum Fold: Equatable {
        case news
        case family(UUID)
        case running
    }

    private let date = DesignHomeDateLine()
    private let event = Border()
    private let cards = DesignHomeRowList<DesignHomeReading.Card>(spacing: Double(DesignSpaceMetrics.s8))
    private let newsZone = StackPanel()
    private let news = DesignHomeRowList<DesignHomeReading.News>(spacing: 1)
    private let runningHead = Border()
    private let families = DesignHomeRowList<DeskReading.FamilyRow>(spacing: 1)
    private var markAll: Button?
    private var eventButton: Button?
    private var runningButton: Button?
    private var head: DesignHomeReading.Head?
    private var shownRunning: (words: String, isOpen: Bool)?
    private var unread: [UUID] = []
    private var isForgotten = false

    init() {
        view.spacing = Double(DesignSpaceMetrics.s8)
        let top = StackPanel()
        top.spacing = Double(DesignSpaceMetrics.s8)
        top.margin = DesignHomeParts.sides(0, 0, 0, 18)
        top.children.append(date.view)
        event.visibility = .collapsed
        top.children.append(event)
        view.children.append(top)
        try? AutomationProperties.setName(cards.view, L10n.string("Needs your attention (home)"))
        view.children.append(cards.view)
        newsZone.spacing = Double(DesignSpaceMetrics.s8)
        newsZone.margin = DesignHomeParts.sides(0, 20, 0, 0)
        newsZone.children.append(newsHeader())
        news.view.margin = DesignHomeParts.sides(-DesignHomeParts.rowInset, 0, -DesignHomeParts.rowInset, 0)
        newsZone.children.append(news.view)
        view.children.append(newsZone)
        running.spacing = 2
        running.children.append(runningHead)
        families.view.margin = news.view.margin
        running.children.append(families.view)
        DesignHomeArrows.follow(view) { [weak self] in self?.move($0) == true }
        DesignHomeArrows.follow(running) { [weak self] in self?.move($0) == true }
    }

    func fit(width: Double) { date.fit(width) }

    func forget() {
        cards.forget()
        news.forget()
        families.forget()
        date.measure()
        isForgotten = true
    }

    func show(_ reading: DesignHomeReading) {
        if reading.head.date != head?.date { date.show(reading.head.date, spoken: reading.head.spoken) }
        if reading.head.next != head?.next || isForgotten { showEvent(reading.head.next) }
        head = reading.head
        unread = reading.unread
        cards.show(reading.cards, key: \.key) { [weak self] in self?.card($0) ?? .init(row: $0, view: Grid(), lines: []) }
        news.show(reading.news, key: \.key) { [weak self] in self?.newsRow($0) ?? .init(row: $0, view: Grid(), lines: []) }
        newsZone.visibility = reading.news.isEmpty ? .collapsed : .visible
        showRunning(reading.running)
        isForgotten = false
    }

    var steps: DesignHomeSteps { DesignHomeSteps(lines: lines.map { $0.map(\.key) }) }

    var held: (key: String, line: Int, state: FocusState)? {
        for (index, line) in lines.enumerated() {
            if let row = line.first(where: { $0.button.focusState != .unfocused }) {
                return (row.key, index, row.button.focusState)
            }
        }
        return nil
    }

    func button(_ key: String?) -> Button? {
        guard let key else { return nil }
        return lines.joined().first { $0.key == key }?.button
    }

    private var lines: [[HomeRowFocus.Row]] {
        var lines: [[HomeRowFocus.Row]] = []
        if !isQuiet {
            if let eventButton { lines.append([.init(key: DesignHomeSteps.event, button: eventButton)]) }
            lines += cards.lines
            var news = news.lines
            if let markAll, !news.isEmpty { news[0].append(.init(key: DesignHomeSteps.markAll, button: markAll)) }
            lines += news
        }
        if let runningButton { lines.append([.init(key: DesignHomeReading.Running.key, button: runningButton)]) }
        return lines + families.lines
    }

    private func move(_ key: DesignHomeSteps.Key) -> Bool {
        guard let held, let next = button(steps.moved(key, from: held.key)) else { return false }
        return (try? next.focus(.keyboard)) == true
    }

    private func showEvent(_ next: DesignHomeReading.Head.Next?) {
        event.visibility = next == nil ? .collapsed : .visible
        guard let next else {
            eventButton = nil
            event.child = nil
            return
        }
        let button = DesignHomeParts.flat(height: 24, leading: 7, trailing: 7, radius: Double(DesignRadiusMetrics.control))
        button.horizontalAlignment = .left
        let size = Double(DesignTypeMetrics.body)
        func words(_ text: String, _ color: ThemeColor = WindowsTheme.text) -> TextBlock {
            ComposerParts.label(text, size: size, color: color)
        }
        button.content = DesignHomeParts.line(
            [ComposerParts.glyph(CalendarParts.Glyph.calendar, size: 13, color: WindowsTheme.text),
             ConversationStyle.steady(words(next.time))],
            title: words(next.title), after: next.more.map { words($0, WindowsTheme.secondaryText) }, spacing: 7)
        try? AutomationProperties.setName(button, next.name)
        try? ToolTipService.setToolTip(button, next.title)
        let event = next.event
        button.click.addHandler { [weak self] _, _ in self?.onAction(.openEvent(event)) }
        self.event.margin = DesignHomeParts.sides(-7, 0, -7, 0)
        self.event.child = button
        eventButton = button
    }

    private func card(_ card: DesignHomeReading.Card) -> DesignHomeRowList<DesignHomeReading.Card>.Drawn {
        let id = card.id, opens = card.isAnswering
        let button = Button()
        let fill = WindowsTheme.userBubbleFill.brush
        ComposerParts.styleFlat(button, rest: fill, pointerOver: fill, pressed: WindowsTheme.selectedFill.brush,
                                border: (opens ? WindowsTheme.strongSeparator : WindowsTheme.quietEdge).brush,
                                radius: Double(DesignRadiusMetrics.surface))
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch

        let words = StackPanel()
        words.spacing = 5
        words.verticalAlignment = .center
        let place = Grid()
        place.columnSpacing = 7
        SidebarStyle.columns(place, [SidebarStyle.auto, SidebarStyle.star])
        for icon in DesignHomeParts.icon(card.harness) { place.children.append(icon) }
        let name = DesignHomeParts.small(card.place)
        try? Grid.setColumn(name, 1)
        place.children.append(name)
        words.children.append(place)
        let ask = ComposerParts.label(card.ask, size: Double(DesignTypeMetrics.body), color: WindowsTheme.text, weight: 600)
        WholeWords.wrap(ask, lines: 2)
        words.children.append(ask)
        if let command = card.command {
            let code = DesignHomeParts.small(command)
            code.fontFamily = ConversationStyle.codeFont()
            words.children.append(code)
        }

        let actions = self.actions(of: card)
        let frame = DesignHomeCardFrame(button, words: words, actions: actions.map(\.button))
        try? AutomationProperties.setName(button, card.name)
        if opens { try? AutomationProperties.setItemStatus(button, L10n.string("Selected")) }
        try? ToolTipService.setToolTip(button, card.title)
        button.click.addHandler { [weak self] _, _ in self?.onAction(opens ? .openTask(id) : .reply(id)) }
        button.doubleTapped.addHandler { [weak self] _, _ in self?.onAction(.openTask(id)) }
        frame.view.contextFlyout = menu(for: id, reads: card.canMarkRead ? [id] : nil)
        return .init(row: card, view: frame.view, lines: [[.init(key: card.key, button: button)] + actions], frame: frame)
    }

    private func actions(of card: DesignHomeReading.Card) -> [HomeRowFocus.Row] {
        let id = card.id, opens = card.isAnswering
        func row(_ key: String, _ title: String, isPrimary: Bool = false, _ action: @escaping @MainActor () -> Void) -> HomeRowFocus.Row {
            .init(key: "\(key) \(id)", button: DesignHomeParts.action(title, of: card.title, isPrimary: isPrimary, action: action))
        }
        switch card.choice {
        case .approval:
            return [row("deny", L10n.string("Deny")) { [weak self] in self?.onApprove(card, false) },
                    row("allow", L10n.string("Allow once"), isPrimary: true) { [weak self] in self?.onApprove(card, true) }]
        case .answer:
            return [row("answer", L10n.string("Answer (home)")) { [weak self] in
                self?.onAction(opens ? .openTask(id) : .reply(id))
            }]
        case .open:
            return [row("open", L10n.string("Open")) { [weak self] in self?.onAction(.openTask(id)) }]
        }
    }

    private func menu(for id: UUID, reads: [UUID]?) -> MenuFlyout {
        var markRead: (@MainActor () -> Void)?
        if let reads { markRead = { [weak self] in self?.onMarkRead(reads) } }
        return DesignHomeParts.menu(open: { [weak self] in self?.onAction(.openTask(id)) }, markRead: markRead)
    }

    private func newsHeader() -> FrameworkElement {
        let header = Grid()
        SidebarStyle.columns(header, [SidebarStyle.star, SidebarStyle.auto])
        let title = DesignHomeParts.title(L10n.string("New replies (home)"))
        try? AutomationProperties.setHeadingLevel(title, .level2)
        header.children.append(title)
        let words = L10n.string("Mark all as read")
        let button = DesignHomeParts.flat(height: 26, leading: 9, trailing: 9, radius: 13)
        button.content = ComposerParts.label(words, size: Double(DesignTypeMetrics.control))
        button.horizontalAlignment = .right
        button.margin = DesignHomeParts.sides(0, 0, -9, 0)
        try? AutomationProperties.setName(button, words)
        button.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            PressOnce.act { self.onMarkRead(self.unread) }
        }
        try? Grid.setColumn(button, 1)
        header.children.append(button)
        markAll = button
        return header
    }

    private func newsRow(_ row: DesignHomeReading.News) -> DesignHomeRowList<DesignHomeReading.News>.Drawn {
        let button = switch row {
        case let .reply(reply): self.reply(reply)
        case let .family(family): self.family(family)
        case let .more(words, isOpen): more(words, isOpen: isOpen)
        }
        return .init(row: row, view: button, lines: [[.init(key: row.key, button: button)]])
    }

    private func newsButton(leading: Double = DesignHomeParts.rowInset, isFilled: Bool = false) -> Button {
        DesignHomeParts.flat(height: Double(DesignHomeMetrics.row), leading: leading,
                             radius: Double(DesignRadiusMetrics.row), isFilled: isFilled)
    }

    private func reply(_ row: DesignHomeReading.Reply) -> Button {
        let id = row.id, opens = row.isAnswering
        let button = newsButton(leading: DesignHomeParts.rowInset + (row.isIndented ? 23 : 0), isFilled: opens)
        button.content = DesignHomeParts.line(
            DesignHomeParts.icon(row.harness), title: DesignHomeParts.title(row.title),
            detail: ComposerParts.label(row.line, size: Double(DesignTypeMetrics.control), weight: 400),
            trailing: ConversationStyle.steady(DesignHomeParts.small(row.time)))
        try? AutomationProperties.setName(button, "\(row.title), \(row.line)")
        HomeRows.tell([opens ? L10n.string("Selected") : nil, row.harness.displayName, row.time], of: button)
        try? ToolTipService.setToolTip(button, row.title)
        button.click.addHandler { [weak self] _, _ in self?.onAction(opens ? .openTask(id) : .reply(id)) }
        button.doubleTapped.addHandler { [weak self] _, _ in self?.onAction(.openTask(id)) }
        button.contextFlyout = menu(for: id, reads: [id])
        return button
    }

    private func family(_ row: DesignHomeReading.Family) -> Button {
        let id = row.id
        let button = newsButton()
        button.content = DesignHomeParts.line(
            DesignHomeParts.icon(row.harness), title: DesignHomeParts.title(row.title),
            detail: ComposerParts.label(row.line, size: Double(DesignTypeMetrics.control), weight: 400),
            after: DesignHomeParts.chevron(isOpen: row.isOpen), trailing: ConversationStyle.steady(DesignHomeParts.small(row.time)))
        try? AutomationProperties.setName(button, "\(row.title), \(row.line)")
        HomeRows.tell([L10n.string(row.isOpen ? "Expanded" : "Collapsed"), row.harness.displayName, row.time], of: button)
        try? ToolTipService.setToolTip(button, row.title)
        button.click.addHandler { [weak self] _, _ in self?.onToggle(.family(id)) }
        button.contextFlyout = menu(for: id, reads: row.children)
        return button
    }

    private func more(_ words: String, isOpen: Bool) -> Button {
        let button = DesignHomeParts.flat(height: 26, leading: 9, trailing: 9, radius: 13)
        button.horizontalAlignment = .left
        button.margin = DesignHomeParts.sides(3, 0, 0, 0)
        button.content = ComposerParts.label(words, size: Double(DesignTypeMetrics.control))
        try? AutomationProperties.setName(button, words)
        HomeRows.tell([L10n.string(isOpen ? "Expanded" : "Collapsed")], of: button)
        button.click.addHandler { [weak self] _, _ in self?.onToggle(.news) }
        return button
    }

    private func showRunning(_ reading: DesignHomeReading.Running?) {
        running.visibility = reading == nil ? .collapsed : .visible
        running.horizontalAlignment = isQuiet && reading?.isOpen != true ? .center : .stretch
        running.margin = DesignHomeParts.sides(0, isQuiet ? 0 : 6, 0, 0)
        families.show(reading?.families ?? [], key: { "\($0.id)" }) { [weak self] in
            self?.runningRow($0) ?? .init(row: $0, view: Grid(), lines: [])
        }
        guard let reading else {
            runningButton = nil
            runningHead.child = nil
            shownRunning = nil
            return
        }
        guard isForgotten || shownRunning?.words != reading.words || shownRunning?.isOpen != reading.isOpen else { return }
        shownRunning = (reading.words, reading.isOpen)
        let button = DesignHomeParts.flat(height: Double(DesignHomeMetrics.row), leading: 10, trailing: 10,
                                          radius: Double(DesignHomeMetrics.row) / 2)
        button.horizontalAlignment = .left
        button.margin = DesignHomeParts.sides(-10, 0, -10, 0)
        button.content = ConversationStyle.row([
            Self.mark(.running), ComposerParts.label(reading.words, size: Double(DesignTypeMetrics.control), weight: 400),
            DesignHomeParts.chevron(isOpen: reading.isOpen),
        ], spacing: 9)
        try? AutomationProperties.setName(button, reading.words)
        HomeRows.tell([L10n.string(reading.isOpen ? "Expanded" : "Collapsed")], of: button)
        button.click.addHandler { [weak self] _, _ in self?.onToggle(.running) }
        runningHead.child = button
        runningButton = button
    }

    private static func mark(_ status: SidebarTaskStatus?) -> FrameworkElement {
        let mark = Grid()
        SidebarStyle.leastSquare(16, of: mark)
        mark.children.append(SidebarStatusMark.view(status ?? .running))
        return mark
    }

    private func runningRow(_ row: DeskReading.FamilyRow) -> DesignHomeRowList<DeskReading.FamilyRow>.Drawn {
        let id = row.id
        let button = DesignHomeParts.flat(height: 34, radius: Double(DesignRadiusMetrics.row))
        button.content = DesignHomeParts.line(
            [Self.mark(row.status)] + DesignHomeParts.icon(row.harness), title: DesignHomeParts.title(row.title, weight: 500),
            detail: DesignHomeParts.small(row.facts),
            trailing: row.elapsed.map { ConversationStyle.steady(DesignHomeParts.small($0)) })
        try? AutomationProperties.setName(button, "\(row.title), \(row.facts)")
        HomeRows.tell([row.harness.displayName, row.elapsed], of: button)
        try? ToolTipService.setToolTip(button, row.title)
        button.click.addHandler { [weak self] _, _ in self?.onAction(.openTask(id)) }
        let key = HomeRowFocus.Row(key: "run \(id)", button: button)
        guard !row.members.isEmpty else { return .init(row: row, view: button, lines: [[key]]) }
        let family = StackPanel()
        family.children.append(button)
        var lines = [[key]]
        for member in row.members {
            let button = self.member(member)
            family.children.append(button)
            lines.append([.init(key: "run \(member.id)", button: button)])
        }
        return .init(row: row, view: family, lines: lines)
    }

    private func member(_ member: DeskReading.FamilyRow.Member) -> Button {
        let id = member.id
        let button = DesignHomeParts.flat(height: 26, leading: 37, radius: Double(DesignRadiusMetrics.row))
        button.content = DesignHomeParts.line(
            [Self.mark(member.status)],
            title: ComposerParts.label(member.title, size: Double(DesignTypeMetrics.caption), color: WindowsTheme.text, weight: 400),
            trailing: DesignHomeParts.small(member.note ?? ""))
        try? AutomationProperties.setName(button, "\(member.title), \(member.status.accessibilityName)")
        try? ToolTipService.setToolTip(button, member.title)
        button.click.addHandler { [weak self] _, _ in self?.onAction(.openTask(id)) }
        return button
    }
}

@MainActor
private enum DesignHomeArrows {
    static func follow(_ part: WinUI.Panel, move: @escaping @MainActor (DesignHomeSteps.Key) -> Bool) {
        part.keyDown.addHandler { _, args in
            guard let args, !args.handled, !ComposerKeys.isControlDown, !ComposerKeys.isShiftDown, !ComposerKeys.isAltDown else { return }
            let key: DesignHomeSteps.Key? = switch args.key {
            case .up: .up
            case .down: .down
            case .left: .left
            case .right: .right
            default: nil
            }
            if let key { args.handled = move(key) }
        }
    }
}
