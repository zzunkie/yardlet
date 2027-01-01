import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class AgentRequestCard {
    struct Doors {
        var respond: @MainActor (PersonalAgentInputRequest, DotsInputResult) -> Void
        var check: @MainActor (PersonalAgentInputRequest) -> Void
        var openLink: @MainActor (URL) -> Bool
    }

    private struct Reading: Equatable {
        var phase: PersonalAgentInputRequest.Phase
        var changes: [PersonalAgentApprovalPolicy.Change]
        var persist: [DotsApproval.Persist]
        var attempt: PersonalAgentInputRequest.Attempt?
        var isChecking: Bool
    }

    private enum Glyph {
        static let lock = "\u{E72E}"
    }

    let view = Border()
    let item: PersonalAgentInputRequest
    private let look = RequestLook.current
    private let doors: Doors
    private let page: URL?
    private let content = StackPanel()
    private lazy var place = KeyboardPlace(content)
    private let linkProblem = ConnectorSetupParts.problem()
    private var host: StackPanel?
    private var reading: Reading?
    private var form: MCPFormFields?
    private var buttons: [(id: String, button: Button)] = []
    private var check: Button?
    private var timeLeft: TextBlock?
    private var ticking: Task<Void, Never>?
    private var showsParameters = false
    private var answered: String?
    private var typing: HeldFocus?
    private var isClosed = false
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            if isPaused { ticking?.cancel() } else { showTimeLeft() }
        }
    }

    private var words: PersonalAgentRequestWords { PersonalAgentRequestWords(item) }

    init(_ item: PersonalAgentInputRequest, page: URL?, doors: Doors) {
        self.item = item
        self.page = page
        self.doors = doors
        content.spacing = 12
        dress()
        view.child = place.view
        follow()
        followInput()
    }

    private func dress() {
        guard !look.isDesign else { return RequestDesignParts.dress(view, isFloating: false) }
        view.background = WindowsTheme.requestPanelFill.brush
        view.borderBrush = WindowsTheme.strongSeparator.brush
        view.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        view.cornerRadius = ConversationStyle.corners(WindowsTheme.panelCornerRadius)
        view.padding = Thickness(left: 16, top: 16, right: 16, bottom: 16)
    }

    private func plainButton(_ title: String, action: @escaping @MainActor () -> Void) -> Button {
        look.isDesign ? DesignParts.button(title, size: .small, action: action) : ConversationStyle.grayButton(title, action: action)
    }

    private func spinner(size: Double) -> FrameworkElement {
        look.isDesign ? DesignProgressParts.spinner() : ConversationStyle.spinner(size: size)
    }

    func claimed(by panel: StackPanel) -> FrameworkElement {
        if let host, host !== panel { place.move(holding: controls) }
        host = ConversationCardPlacement.claim(view, for: panel, from: host)
        return view
    }

    func close() {
        isClosed = true
        ticking?.cancel()
    }

    private func follow() {
        guard !isClosed else { return }
        let next = withObservationTracking {
            let phase = item.phase, showsCheck = phase == .unavailable || phase == .unconfirmed
            return Reading(phase: phase, changes: item.changes, persist: item.offeredPersist, attempt: item.attempt,
                           isChecking: showsCheck && item.isChecking)
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        guard next != reading else { return }
        reading = next
        draw(next)
    }

    private func followInput() {
        guard !isClosed else { return }
        withObservationTracking {
            _ = item.formInput
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.refresh()
                self?.followInput()
            }
        }
    }

    private var controls: [WinUI.Control] {
        var controls: [WinUI.Control] = form?.controls ?? []
        controls += buttons.map(\.button)
        if let check { controls.append(check) }
        return controls
    }

    private func draw(_ next: Reading) {
        let hadKeyboard = place.hasKeyboard || HeldFocus(controls) != nil
        let wanted = buttons.first { $0.button.focusState != .unfocused }?.id ?? answered
        typing = HeldFocus(form?.controls ?? []) { [weak self] in self?.form?.controls ?? [] } ?? (hadKeyboard ? typing : nil)
        if hadKeyboard { place.hold() }
        fill(next)
        guard hadKeyboard, next.phase == .answerable else { return }
        try? view.updateLayout()
        let field = typing
        typing = nil
        guard field?.restore() != true, let again = buttons.first(where: { $0.id == wanted }) else { return }
        WindowKeyboard.give(to: again.button)
    }

    private func fill(_ next: Reading) {
        content.children.clear()
        buttons = []
        check = nil
        form?.takeTyped()
        form = nil
        timeLeft = nil
        ticking?.cancel()
        drawHeader()
        switch item.request.kind {
        case let .approval(approval): drawApproval(approval, next)
        case let .form(form, _): drawForm(form, next)
        case let .unsupported(request): drawElsewhere(request)
        }
        if case .unsupported = item.request.kind { return refresh() }
        drawFooter(next)
        refresh()
    }

    private func add(_ element: FrameworkElement) { content.children.append(element) }

    private func drawHeader() {
        let words = words
        try? AutomationProperties.setName(place.view, words.state)
        let state = ConversationStyle.prose(words.state, size: ConversationStyle.captionSize, tone: .secondary, selectable: false)
        let head = StackPanel()
        head.spacing = 2
        head.children.append(line(state, glyph: Self.glyph(words.mark), color: WindowsTheme.secondaryText))
        head.children.append(ConversationStyle.prose(words.title, size: ConversationStyle.calloutSize, semibold: true))
        add(head)
    }

    private static func glyph(_ mark: PersonalAgentRequestWords.Mark) -> String {
        switch mark {
        case .done: ConversationStyle.Glyph.check
        case .refused: ConversationStyle.Glyph.cancel
        case .expired: ConversationStyle.Glyph.clock
        case .unknown, .question: ConversationStyle.Glyph.question
        case .elsewhere: MailParts.Glyph.outside
        case .approval: ConversationStyle.Glyph.shield
        }
    }

    private func drawApproval(_ approval: DotsApproval, _ next: Reading) {
        let isWaiting = words.isWaiting
        if approval.family == .tool, !approval.message.isEmpty {
            add(ConversationStyle.prose(approval.message, size: ConversationStyle.calloutSize))
        }
        if let subtitle = approval.presentation.subtitle, !subtitle.isEmpty { add(note(subtitle)) }
        if let origin = approval.origin { add(detail(L10n.string("Site"), origin)) }
        if !approval.details.isEmpty {
            let rows = StackPanel()
            rows.spacing = 6
            for row in approval.details { rows.children.append(detail(row.name, row.value)) }
            add(block(rows, fill: WindowsTheme.subtleFill))
        }
        if isWaiting, !next.changes.isEmpty { add(changes(next.changes)) }
        if approval.presentation.isHighRisk, isWaiting {
            add(caution(L10n.string("Check the details before allowing this."), glyph: ComposerParts.Glyph.warning,
                        color: ComposerParts.orange))
        }
        if let limit = words.limit(of: approval) {
            add(limit.locksIt ? caution(limit.words, glyph: Glyph.lock) : note(limit.words))
        }
        if let parameters = approval.parameters { add(allParameters(parameters)) }
    }

    private func drawForm(_ form: CodexMCPElicitationForm, _ next: Reading) {
        if case .closed = next.phase { return }
        let fields = MCPFormFields(
            form, group: item.messageID, isAnswerable: next.phase == .answerable,
            read: { [item] in item.formInput },
            write: { [item] id, value in item.formInput[id] = value })
        self.form = fields
        add(fields.view)
        guard item.isSecureForm else { return }
        add(caution(L10n.string("What you type here stays only in memory. Yardlet clears it when you send, cancel or leave this conversation."),
                    glyph: Glyph.lock))
    }

    private func drawElsewhere(_ request: DotsUnsupportedRequest) {
        if let detail = request.detail, !detail.isEmpty {
            add(ConversationStyle.prose(detail, size: ConversationStyle.calloutSize))
        }
        if request.reason == .link, let link = PersonalAgentHandoff.url(request.link) {
            add(note(L10n.string("This request continues on a web page. Open it in your browser, finish there, then come back.")))
            add(detail(L10n.string("Site"), link.host() ?? link.absoluteString))
            let open = plainButton(L10n.string("Open in Browser")) { [doors, linkProblem] in
                let words = L10n.format("Could not open %@.", link.host() ?? link.absoluteString)
                ConnectorSetupParts.show(doors.openLink(link) ? nil : words, in: linkProblem)
            }
            open.horizontalAlignment = .left
            add(open)
            add(linkProblem)
        } else if request.reason == .link, request.link != nil {
            add(note(L10n.string("This request opens a link that isn't a secure https address, so Yardlet doesn't open it.")))
        } else {
            add(note(PersonalAgentRequestWords.reason(request.reason)))
        }
        guard let page else { return }
        let open = ConnectorSetupParts.link(L10n.string("Open This Dot on the Web")) { [doors] in _ = doors.openLink(page) }
        open.fontSize = ConversationStyle.captionSize
        open.horizontalAlignment = .left
        add(open)
    }

    private func drawFooter(_ next: Reading) {
        if let deadline = item.deadline, next.phase == .answerable {
            let words = ConversationStyle.prose(PersonalAgentRequestWords.timeLeft(until: deadline, now: Date()),
                                                size: ConversationStyle.captionSize, tone: .secondary, selectable: false)
            timeLeft = words
            add(line(words, glyph: ConversationStyle.Glyph.clock, color: WindowsTheme.secondaryText))
            countDown(to: deadline)
        } else if next.phase == .closed(.lapsed) {
            add(note(words.missed))
        }
        switch next.phase {
        case .answerable, .sending:
            if let attempt = next.attempt {
                let problem = ConversationStyle.prose(PersonalAgentRequestWords.problem(attempt),
                                                      size: ConversationStyle.captionSize)
                problem.foreground = ConversationStyle.red.solid.brush
                add(problem)
            }
            drawAnswers(isSending: next.phase == .sending)
        case .loading:
            add(ConversationStyle.line(spinner(size: 12), note(L10n.string("Checking this request…"))))
        case .unavailable: add(status(L10n.string("This request can't be answered right now."), next))
        case .unconfirmed: add(status(L10n.string("Couldn't confirm this request's status."), next))
        case .closed: break
        }
    }

    private func drawAnswers(isSending: Bool) {
        guard !look.isDesign else { return drawDesignAnswers(isSending: isSending) }
        var row: [FrameworkElement] = isSending ? [ConversationStyle.spinner(size: 14)] : []
        for answer in words.answers {
            let id = answer.id
            let send: @MainActor () -> Void = { [weak self] in self?.send(id) }
            let button = answer.isPrimary ? ConversationStyle.primaryButton(answer.title, action: send)
                : ConversationStyle.grayButton(answer.title, action: send)
            button.fontSize = ConversationStyle.calloutSize
            button.padding = Thickness(left: 8, top: 2, right: 8, bottom: 3)
            buttons.append((id, button))
            row.append(button)
        }
        add(RequestCard.buttonRow(row))
    }

    private func drawDesignAnswers(isSending: Bool) {
        let items = words.answers.map { answer -> RequestAnswerRow.Item in
            let id = answer.id
            let button = DesignParts.button(answer.title, as: answer.isPrimary ? .primary : .plain, size: .small) { [weak self] in
                self?.send(id)
            }
            buttons.append((id, button))
            return .init(button)
        }
        add(RequestAnswerRow.make(leading: isSending ? spinner(size: 14) : nil, items, lastIsMain: false))
    }

    private func send(_ id: String) {
        guard item.phase == .answerable, PressOnce.takes() else { return }
        form?.takeTyped()
        guard let result = words.answers.first(where: { $0.id == id })?.result else { return }
        answered = id
        doors.respond(item, result)
    }

    private func refresh() {
        form?.refresh()
        let answers = Dictionary(words.answers.map { ($0.id, $0.result != nil) }, uniquingKeysWith: { first, _ in first })
        for (id, button) in buttons { button.isEnabled = item.phase == .answerable && answers[id] == true }
    }

    private func showTimeLeft() {
        guard !isClosed, let timeLeft, let deadline = item.deadline else { return }
        WholeWords.show(PersonalAgentRequestWords.timeLeft(until: deadline, now: Date()), in: timeLeft)
        countDown(to: deadline)
    }

    private func countDown(to deadline: Date) {
        ticking?.cancel()
        guard !isPaused else { return }
        ticking = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let timeLeft = self?.timeLeft else { return }
                WholeWords.show(PersonalAgentRequestWords.timeLeft(until: deadline, now: Date()), in: timeLeft)
            }
        }
    }

    private func status(_ text: String, _ next: Reading) -> Grid {
        let check = plainButton(L10n.string("Check status")) { [weak self] in
            guard let self else { return }
            self.doors.check(self.item)
        }
        check.isEnabled = !next.isChecking
        self.check = check
        let row = Grid()
        row.columnSpacing = 8
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        let words = note(text)
        words.verticalAlignment = .center
        row.children.append(words)
        let end = ConversationStyle.row(next.isChecking ? [spinner(size: 12), check] : [check])
        try? Grid.setColumn(end, 1)
        row.children.append(end)
        return row
    }

    private func note(_ text: String) -> TextBlock {
        ConversationStyle.prose(text, size: ConversationStyle.captionSize, tone: .secondary)
    }

    private func caution(_ text: String, glyph: String, color: ThemeColor = WindowsTheme.secondaryText,
                         semibold: Bool = false) -> Grid {
        let words = ConversationStyle.prose(text, size: ConversationStyle.captionSize, semibold: semibold)
        words.foreground = color.brush
        return line(words, glyph: glyph, color: color)
    }

    private func line(_ words: TextBlock, glyph: String, color: ThemeColor) -> Grid {
        let line = Grid()
        line.columnSpacing = 6
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star])
        let mark = ComposerParts.glyph(glyph, size: 12, color: color)
        mark.verticalAlignment = .top
        mark.margin = Thickness(left: 0, top: 2, right: 0, bottom: 0)
        line.children.append(mark)
        try? Grid.setColumn(words, 1)
        line.children.append(words)
        return line
    }

    private func detail(_ name: String, _ value: String) -> StackPanel {
        let row = StackPanel()
        row.spacing = 2
        row.children.append(ConversationStyle.prose(name, size: 11, tone: .tertiary, semibold: true, selectable: false))
        let text = ConversationStyle.text(value, size: ConversationStyle.smallCodeSize)
        text.fontFamily = ConversationStyle.codeFont()
        text.maxLines = 6
        WholeWords.offerCopy(on: text)
        text.textTrimming = .characterEllipsis
        row.children.append(text)
        return row
    }

    private func block(_ content: FrameworkElement, fill: ThemeColor) -> Border {
        let frame = Border()
        frame.background = fill.brush
        frame.cornerRadius = ConversationStyle.corners(8)
        frame.padding = Thickness(left: 10, top: 10, right: 10, bottom: 10)
        frame.child = content
        return frame
    }

    private func changes(_ changes: [PersonalAgentApprovalPolicy.Change]) -> Border {
        let rows = StackPanel()
        rows.spacing = 6
        rows.children.append(caution(L10n.string("Changed since you last allowed this"), glyph: ComposerParts.Glyph.warning,
                                     color: ComposerParts.orange, semibold: true))
        for change in changes {
            let row = StackPanel()
            row.spacing = 2
            row.children.append(ConversationStyle.prose(change.name, size: 11, tone: .tertiary, semibold: true, selectable: false))
            row.children.append(values(of: change))
            rows.children.append(row)
        }
        let frame = block(rows, fill: ConversationStyle.orange.opacity(0.08))
        frame.borderBrush = ConversationStyle.orange.opacity(0.35).brush
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        return frame
    }

    private func values(of change: PersonalAgentApprovalPolicy.Change) -> TextBlock {
        let line = ConversationStyle.text("", size: ConversationStyle.smallCodeSize)
        line.fontFamily = ConversationStyle.codeFont()
        func add(_ words: String, _ color: ThemeColor, semibold: Bool = false, isStruck: Bool = false) {
            let run = Run()
            run.text = words
            run.foreground = color.brush
            if semibold { run.fontWeight = UWP.FontWeight(weight: 600) }
            if isStruck { run.textDecorations = .strikethrough }
            line.inlines.append(run)
        }
        add(change.before ?? L10n.string("None"), WindowsTheme.secondaryText, isStruck: change.before != nil)
        add(" → ", WindowsTheme.secondaryText)
        add(change.after ?? L10n.string("Removed"), WindowsTheme.text, semibold: true)
        if let difference = change.difference { add("  " + difference, ComposerParts.orange, semibold: true) }
        return line
    }

    private func allParameters(_ parameters: JSONValue) -> StackPanel {
        let text = ConversationStyle.text(DotsJSONText.pretty(parameters), size: ConversationStyle.smallCodeSize)
        text.fontFamily = ConversationStyle.codeFont()
        WholeWords.offerCopy(on: text)
        let scroller = ScrollViewer()
        scroller.maxHeight = 180
        scroller.verticalScrollBarVisibility = .auto
        scroller.content = text
        ConnectorSetupParts.show(scroller, when: showsParameters)
        let title = L10n.string("Full parameters")
        let toggle = ConversationStyle.disclosure(
            ConversationStyle.prose(title, size: ConversationStyle.captionSize, tone: .secondary, selectable: false),
            name: title, isOpen: showsParameters) { [weak self] isOpen in
                self?.showsParameters = isOpen
                ConnectorSetupParts.show(scroller, when: isOpen)
            }
        return ConnectorSetupParts.column(spacing: 6, [toggle, scroller])
    }
}
