import Foundation
import UWP
import WinUI

@MainActor
final class CalendarEventPane {
    struct State: Equatable {
        var event: CalendarEvent
        var when: String
        var place: String?
        var account: CalendarAccount?
        var color: ThemeRGB
        var scale = WindowsTextScale()
    }

    struct Doors {
        var respond: @MainActor (CalendarEvent, CalendarResponse) async throws -> Void
        var askAgent: @MainActor (CalendarEvent, CalendarAccount) -> Void
        var openLink: @MainActor (URL) -> Void
        var close: @MainActor (_ isByKeys: Bool) -> Void
    }

    let view = Border()
    private let isDesign: Bool
    private let doors: Doors
    private let stripe = Border()
    private let content = ConnectorSetupParts.column(spacing: 14)
    private let scroller = ScrollViewer()
    private let service = Border()
    private let answers = StackPanel()
    private let busy = Border()
    private let problem = ConnectorSetupParts.problem()
    private var state: State?
    private var answering: Set<CalendarEventKey> = []
    private var failures: [CalendarEventKey: String] = [:]

    init(isDesign: Bool, doors: Doors) {
        self.isDesign = isDesign
        self.doors = doors
        view.width = CalendarParts.sideWidth
        view.background = (isDesign ? WindowsTheme.canvas : WindowsTheme.innerRail).brush
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 1, top: 0, right: 0, bottom: 0)
        stripe.height = 3
        content.margin = isDesign ? Thickness(left: 18, top: 14, right: 18, bottom: 20)
            : Thickness(left: 20, top: 17, right: 20, bottom: 12)
        if isDesign { for part in [stripe, service] { part.visibility = .collapsed } }
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.content = content
        service.padding = Thickness(left: 16, top: 0, right: 16, bottom: 16)
        let column = Grid()
        MailParts.rows(column, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        for (row, part) in ([stripe, scroller, service] as [FrameworkElement]).enumerated() {
            try? Grid.setRow(part, Int32(row))
            column.children.append(part)
        }
        view.child = column
        KeyboardRest.prepare(view)
    }

    func close() { doors.close(true) }

    func show(_ state: State) {
        guard state != self.state else { return }
        if state.event.id != self.state?.event.id {
            ConnectorSetupParts.show(failures[state.event.id], in: problem)
            _ = try? scroller.changeView(nil, 0, nil, true)
        }
        let held = KeptKeyboard(in: content)
        let isSame = state.event.id == self.state?.event.id && state.event.response == self.state?.event.response
        let leavesAnswers = !isSame && KeptKeyboard(in: answers) != nil
        self.state = state
        stripe.background = CalendarParts.brush(state.color, 0.9)
        content.children.clear()
        content.children.append(heading(state))
        if !isDesign { content.children.append(CalendarParts.rule()) }
        if state.event.response != nil, state.account?.provider.answersInvitations == true {
            let invitation = invitation(state.event)
            content.children.append(isDesign ? CalendarParts.card(invitation) : invitation)
        }
        let details = details(state.event)
        if details.children.size > 0 { content.children.append(isDesign ? CalendarParts.card(details) : details) }
        if !isDesign { content.children.append(CalendarParts.rule()) }
        if let account = state.account {
            content.children.append(plainButton(L10n.string("Hand to an agent…"), size: .regular) { [doors] in
                doors.askAgent(state.event, account)
            })
        }
        let open = state.account.flatMap { CalendarText.webLink(state.event, account: $0) }.map { link in
            isDesign ? quietLink(link.title, to: link.url)
                : self.link(link.title, name: link.title, glyph: CalendarParts.Glyph.outside, to: link.url)
        }
        if isDesign { open.map { content.children.append($0) } } else { service.child = open }
        try? AutomationProperties.setName(view, CalendarText.title(state.event))
        if leavesAnswers { KeyboardRest.take(in: view) } else { held?.restore(in: content) }
    }

    private func heading(_ state: State) -> StackPanel {
        let row = Grid()
        row.columnSpacing = 8
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        let title = ConversationStyle.prose(CalendarText.title(state.event), size: 18, semibold: true)
        title.maxLines = 4
        title.textTrimming = .characterEllipsis
        try? AutomationProperties.setHeadingLevel(title, .level2)
        row.children.append(title)
        let close = CalendarParts.toolButton(ConversationStyle.Glyph.cancel, name: L10n.string("Close"), size: 11,
                                             isDesign: isDesign) {}
        close.click.addHandler { [doors] sender, _ in doors.close(KeptKeyboard.pressed(sender)) }
        close.verticalAlignment = .top
        try? Grid.setColumn(close, 1)
        row.children.append(close)
        let stack = ConnectorSetupParts.column(spacing: 6, [
            row, ConversationStyle.prose(state.when, size: 13, tone: .secondary)
        ])
        if let place = state.place {
            let line = Grid()
            line.columnSpacing = isDesign ? 7 : 6
            SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star])
            line.children.append(mark(state.color))
            let words = ConversationStyle.prose(place, size: 13)
            words.maxLines = 2
            words.textTrimming = .characterEllipsis
            try? Grid.setColumn(words, 1)
            line.children.append(words)
            stack.children.append(line)
        }
        return stack
    }

    private func mark(_ color: ThemeRGB) -> Shape {
        let mark: Shape
        if isDesign {
            let bar = WinUI.Rectangle()
            bar.radiusX = 1.5
            bar.radiusY = 1.5
            bar.width = 3
            bar.height = 14
            mark = bar
        } else {
            mark = Ellipse()
            mark.width = 8
            mark.height = 8
        }
        mark.fill = CalendarParts.brush(color, 1)
        mark.verticalAlignment = .center
        return mark
    }

    private func invitation(_ event: CalendarEvent) -> StackPanel {
        answers.children.clear()
        answers.orientation = .horizontal
        answers.spacing = 8
        let offered: [CalendarResponse] = isDesign ? [.declined, .accepted] : [.accepted, .declined]
        for response in offered where event.response != response {
            let isAccepted = response == .accepted
            answers.children.append(answer(response, L10n.string(isAccepted ? "Accept invitation" : "Decline invitation"),
                                           isProminent: isAccepted && event.awaitsAnswer))
        }
        answers.children.append(busy)
        showAnswering()
        (problem.parent as? StackPanel)?.children.clear()
        return ConnectorSetupParts.column(spacing: isDesign ? 10 : 8, [
            ConversationStyle.prose(CalendarText.answer(event.response), size: 13), answers, problem
        ])
    }

    private func answer(_ response: CalendarResponse, _ title: String, isProminent: Bool) -> Button {
        let action: @MainActor () -> Void = { [weak self] in self?.send(response) }
        let button = isProminent ? mainButton(title, action: action) : plainButton(title, size: .small, action: action)
        KeptKeyboard.name(button, "answer \(response.rawValue)")
        return button
    }

    private func plainButton(_ title: String, size: WindowsDesignButtonSize, action: @escaping @MainActor () -> Void) -> Button {
        isDesign ? DesignParts.button(title, size: size, action: action)
            : regular(ConversationStyle.grayButton(title, action: action))
    }

    private func mainButton(_ title: String, action: @escaping @MainActor () -> Void) -> Button {
        isDesign ? DesignParts.button(title, as: .primary, size: .small, action: action)
            : regular(ConversationStyle.prominentButton(title, action: action))
    }

    private func regular(_ button: Button) -> Button {
        button.fontSize = 13
        button.minHeight = 28
        return button
    }

    private func quietLink(_ title: String, to url: URL) -> Button {
        let button = DesignParts.button(title, as: .quiet, size: .small) { [doors] in doors.openLink(url) }
        button.content = ConversationStyle.row([DesignParts.words(title, weight: 500),
                                                DesignParts.sign(CalendarParts.Glyph.outside, size: 10)],
                                               shortening: 0, spacing: 5)
        button.margin = Thickness(left: -button.padding.left, top: 0, right: 0, bottom: 0)
        try? ToolTipService.setToolTip(button, url.absoluteString)
        return button
    }

    private func send(_ response: CalendarResponse) {
        guard let event = state?.event, answering.insert(event.id).inserted else { return }
        failures[event.id] = nil
        ConnectorSetupParts.show(nil, in: problem)
        showAnswering()
        Task { [weak self, doors] in
            var failure: String?
            do { try await doors.respond(event, response) } catch { failure = error.localizedDescription }
            guard let self else { return }
            self.answering.remove(event.id)
            self.failures[event.id] = failure
            if self.state?.event.id == event.id { ConnectorSetupParts.show(failure, in: self.problem) }
            self.showAnswering()
        }
    }

    private func showAnswering() {
        let isBusy = state.map { answering.contains($0.event.id) } ?? false
        for child in answers.children { (child as? Button).map { PressUnderWay.show(isBusy, on: $0) } }
        busy.child = !isBusy ? nil : isDesign ? DesignProgressParts.spinner() : ConversationStyle.spinner(size: 16)
    }

    private func details(_ event: CalendarEvent) -> StackPanel {
        let stack = ConnectorSetupParts.column(spacing: isDesign ? 9 : 6)
        if let people = CalendarText.people(event) { stack.children.append(CalendarParts.line(CalendarParts.Glyph.people, people)) }
        if let url = event.conferenceURL {
            let name = CalendarText.conference(url)
            let open = link(name, name: name, glyph: nil, to: url)
            open.content = CalendarParts.line(CalendarParts.Glyph.video, name, selectable: false, isLink: isDesign)
            open.margin = Thickness(left: -2, top: 0, right: 0, bottom: 0)
            stack.children.append(open)
        }
        let location = isDesign ? event.location?.trimmingCharacters(in: .whitespacesAndNewlines) : event.location
        if let location, !isDesign || !location.isEmpty {
            stack.children.append(CalendarParts.line(CalendarParts.Glyph.place, location))
        }
        if let notes = event.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            stack.children.append(CalendarParts.line(CalendarParts.Glyph.notes, notes, limit: 6))
        }
        return stack
    }

    private func link(_ title: String, name: String, glyph: String?, to url: URL) -> Button {
        let words = SidebarStyle.label(title, size: isDesign ? 13 : SidebarStyle.labelFontSize)
        let content = ConversationStyle.row([words] + (glyph.map { [ComposerParts.glyph($0, size: 10)] } ?? []),
                                            shortening: 0, spacing: 5)
        let button = ConversationStyle.plainButton(content, name: name) { [doors] in doors.openLink(url) }
        try? ToolTipService.setToolTip(button, url.absoluteString)
        return button
    }
}
