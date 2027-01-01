import Foundation
import UWP
import WinUI

struct RequestCardDoors {
    var look = RequestLook.plain
    var planLook = RequestLook.plain
    var floats = true
    var takesReason = false
    var modes: ConversationPlanProceed?
    var proceed: (@MainActor (ConversationRequest, String) -> Void)?
}

@MainActor
final class RequestCard {
    let view = Border()
    let content = StackPanel()
    private(set) var texts: FindableTexts? {
        didSet { texts?.menu?.selection = selection }
    }
    weak var selection: ConversationTextSelection? {
        didSet { texts?.menu?.selection = selection }
    }
    private(set) var request: ConversationRequest
    var respond: ((ConversationRequest, ConversationRequestResponse) -> Void)?
    var confirm: (@MainActor (ConversationRequest, ConversationRequestResponse) async -> Bool)?
    var isTaken: (@MainActor (ConversationRequest) async -> Bool)?
    var note: String?
    private var composerKeys: SendShortcut?
    let doors: RequestCardDoors
    var isExplaining = false
    var denial: Control?
    var planPreview: PlanPreview?
    let workspaceURL: URL?
    let links: ConversationLinks
    var input = ConversationRequestFormInput()
    private var untouched = ConversationRequestFormInput()
    var questionIndex = 0
    private var sent: ConversationRequestFormInput?
    private var customChosen: Set<String> = []
    private var host: StackPanel?
    var refreshers: [() -> Void] = []
    let typing = RequestTyping()
    var mcpFields: MCPFormFields?
    var fields: [Control] = []
    let keys = QuestionKeys()
    var behind: TextBlock?
    private var answering: Task<Void, Never>?
    private var drawnScale = TextScale.shared.value
    private static let longestAnswer = Duration.seconds(4)
    var waitingBehind = 0 {
        didSet { if waitingBehind != oldValue { showBehind() } }
    }

    init(request: ConversationRequest, respond: ((ConversationRequest, ConversationRequestResponse) -> Void)?,
         note: String?, workspaceURL: URL? = nil, links: ConversationLinks = ConversationLinks(),
         composerKeys: SendShortcut? = nil, doors: RequestCardDoors = RequestCardDoors()) {
        self.request = request
        self.doors = doors
        self.respond = respond
        self.note = note
        self.workspaceURL = workspaceURL
        self.links = links
        self.composerKeys = composerKeys
        if request.state == .pending, let form = request.form { input.preselect(form.questionSteps) }
        untouched = input
        view.child = content
        KeyboardRest.prepare(view)
        draw()
    }

    func update(_ request: ConversationRequest, respond: ((ConversationRequest, ConversationRequestResponse) -> Void)?,
                note: String?, composerKeys: SendShortcut? = nil) {
        let canRespondChanged = (self.respond == nil) != (respond == nil)
        self.respond = respond
        guard request != self.request || note != self.note || canRespondChanged
                || composerKeys != self.composerKeys || drawnScale != TextScale.shared.value else { return }
        let isSame = request.id == self.request.id, typed = isSame ? heldFocus : nil
        let held = isSame && typed == nil ? KeptKeyboard(in: content) : nil
        self.composerKeys = composerKeys
        self.request = request
        self.note = note
        draw()
        giveBack(typed)
        guard let held else { return }
        if held.returns(to: content) {
            view.leaveOutQuickPress()
        } else if request.state == .pending {
            KeyboardRest.take(in: view)
        }
    }

    private func giveBack(_ held: HeldFocus?) {
        guard let held else { return }
        try? view.updateLayout()
        held.restore()
    }

    func place(in panel: StackPanel) {
        host = ConversationCardPlacement.place(view, in: panel, from: host)
    }

    func claimed(by panel: StackPanel) -> UIElement {
        host = ConversationCardPlacement.claim(view, for: panel, from: host)
        return view
    }

    var heldFocus: HeldFocus? { HeldFocus(fields) { [weak self] in self?.fields ?? [] } }

    var openAnswer: OpenAnswers.Draft? {
        guard request.state == .pending else { return nil }
        typing.take()
        mcpFields?.takeTyped()
        guard input != untouched || questionIndex > 0 || !customChosen.isEmpty else { return nil }
        return .init(input: input, index: questionIndex, customChosen: customChosen)
    }

    func takeBack(_ draft: OpenAnswers.Draft) {
        input = draft.input
        questionIndex = draft.index
        customChosen = draft.customChosen
        isExplaining = shownLook.isDesign && !draft.input.reason.isEmpty
        draw()
    }

    var responses: [ConversationRequestResponse] {
        respond != nil && request.state == .pending ? request.responses : []
    }

    var shownLook: RequestLook {
        if case .planReview = request.form { return doors.planLook }
        return doors.look
    }

    var answersForm: Bool { responses.contains { $0.route == .structured } }

    func draw() {
        drawnScale = TextScale.shared.value
        content.children.clear()
        texts = nil
        refreshers = []
        typing.finish()
        fields = []
        keys.reset()
        mcpFields?.takeTyped()
        mcpFields = nil
        takesAnswers()
        let pending = request.state == .pending
        guard pending else {
            drawAnswered()
            return
        }
        if shownLook.isDesign {
            drawDesign()
            refresh()
            return
        }

        content.spacing = 0
        RequestParts.dress(view, as: .waiting)
        content.children.append(headerBand())
        let body = StackPanel()
        body.spacing = 12
        body.margin = Thickness(left: 16, top: 16, right: 16, bottom: 16)
        content.children.append(body)

        if let headline = request.descriptionHeadline {
            body.children.append(Self.text(headline, size: ConversationStyle.calloutSize, semibold: true))
        }
        if request.descriptionHeadline == nil, let detail = request.detail, !detail.isEmpty,
           request.preview?.repeats(detail) != true {
            body.children.append(Self.text(detail, size: ConversationStyle.calloutSize, muted: true))
        }
        if let preview = request.preview {
            body.children.append(previewView(preview))
        } else if let command = request.command {
            body.children.append(RequestParts.code(command))
        }
        if !isFreeText, let context = request.codexContext { providerContext(context, in: body) }

        var drawsAnswers = false
        switch request.form {
        case let .choices(questions):
            drawsAnswers = questionForm(ConversationRequestForm.choices(questions).questionSteps, in: body)
        case let .freeText(questions):
            drawsAnswers = questionForm(ConversationRequestForm.freeText(questions).questionSteps, in: body)
        case let .planReview(plan):
            planReview(plan, in: body)
        case let .mcpForm(form):
            mcpForm(form, in: body)
        case nil:
            break
        }

        if !drawsAnswers {
            if !responses.isEmpty {
                body.children.append(answerRow(responses))
            } else if respond == nil {
                if let note { body.children.append(Self.text(note, size: ConversationStyle.captionSize, muted: true)) }
            } else {
                body.children.append(Self.text(request.unanswerableReason
                    ?? L10n.string("This Codex request needs a structured response."),
                    size: ConversationStyle.captionSize, muted: true))
            }
        }
        refresh()
    }

    private var isFreeText: Bool {
        if case .freeText = request.form { return true }
        return false
    }

    var waitingSymbol: String {
        switch request.form {
        case .choices, .freeText: ConversationStyle.Glyph.question
        case .planReview: ConversationStyle.Glyph.list
        case .mcpForm: ConversationStyle.Glyph.edit
        case nil: ConversationStyle.Glyph.shield
        }
    }

    func showBehind() {
        behind?.text = L10n.format("%lld more waiting", Int64(waitingBehind))
        behind?.visibility = waitingBehind > 0 ? .visible : .collapsed
    }

    private func headerBand() -> Border {
        let headerContent: FrameworkElement
        let behind = ConversationStyle.text("", size: ConversationStyle.captionSize, tone: .secondary, selectable: false,
                                            wraps: false)
        behind.verticalAlignment = .center
        self.behind = behind
        showBehind()
        if let steps = request.form?.questionSteps, !steps.isEmpty {
            headerContent = Self.questionBand(title: request.title, steps: steps, index: questionIndex,
                                              behind: behind) { [weak self] next, isByKeys in
                self?.move(to: next)
                if isByKeys { self?.focusQuestion() }
            }
        } else {
            let title = Self.bandTitle(symbol: waitingSymbol, title: request.title)
            let column = ColumnDefinition()
            column.width = GridLength(value: 0, gridUnitType: .auto)
            title.columnDefinitions.append(column)
            try? Grid.setColumn(behind, 2)
            title.children.append(behind)
            headerContent = title
        }
        return Self.panelHeaderBand(headerContent, tooltip: request.method)
    }

    private func drawAnswered() {
        if shownLook.isDesign, drawClosed() { return }
        let outcome = StackPanel()
        outcome.spacing = 4
        let symbol: String = switch request.state {
        case .allowed, .answered: ConversationStyle.Glyph.check
        case .denied, .rejected: ConversationStyle.Glyph.cancel
        case .pending, .expired: ConversationStyle.Glyph.clock
        }
        let detail = request.outcomeDetail ?? ""
        let subject = [request.title, detail].filter { !$0.isEmpty }.joined(separator: " ")
        let line = RequestParts.outcomeLine(symbol, "\(request.stateTitle) · \(subject)")
        if let method = request.method, !method.isEmpty { try? ToolTipService.setToolTip(line, method) }
        outcome.children.append(line)
        switch request.state {
        case let .expired(message?), let .rejected(message):
            if !message.isEmpty { outcome.children.append(Self.text(message, size: ConversationStyle.captionSize, muted: true)) }
        default:
            break
        }
        content.children.append(outcome)
        content.spacing = 12
        RequestParts.dress(view, as: .answered, radius: shownLook.answeredRadius)
        switch request.form {
        case .choices, .freeText:
            let steps = request.form?.questionSteps ?? []
            let answers = request.recordedAnswers ?? sent.map { $0.answers(for: steps) }
            texts = RequestParts.texts()
            content.children.append(RequestParts.questionSummary(steps, answers: answers, links: links, texts: texts))
        case let .mcpForm(form):
            mcpForm(form, in: content)
        case let .planReview(plan):
            content.spacing = 8
            RequestParts.dress(view, as: .plain)
            planReview(plan, in: content)
        case nil:
            RequestParts.dress(view, as: .plain)
        }
    }

    func previewView(_ preview: PermissionRequestPreview) -> UIElement {
        switch preview {
        case let .edits(path, edits, omittedEditCount):
            let diff = PermissionRequestPreviewProjection.diff(edits: edits, omittedEditCount: omittedEditCount)
            let counts = FileChangeView.counts(.init(additions: diff.additions, deletions: diff.deletions),
                                               size: ConversationStyle.captionSize)
            return diffBox(path: path, diff: diff, emptyText: L10n.string("No changes"), summary: counts)
        case let .write(path, content):
            let diff = PermissionRequestPreviewProjection.content(content)
            let lines = Self.text(L10n.counted(diff.additions + content.omittedLineCount, "%lld line", "%lld lines"),
                                  size: ConversationStyle.captionSize, muted: true)
            lines.verticalAlignment = .center
            ConversationStyle.steadyDigits(lines)
            return diffBox(path: path, diff: diff, emptyText: L10n.string("Empty file"), summary: lines)
        case let .command(command, description):
            let stack = StackPanel()
            stack.spacing = 8
            if request.descriptionHeadline == nil, let description {
                stack.children.append(Self.text(description, size: ConversationStyle.calloutSize, muted: true))
            }
            stack.children.append(codeBox(command.text))
            if command.omittedLineCount > 0 {
                stack.children.append(Self.text(L10n.format("%lld more lines", Int64(command.omittedLineCount)),
                                                size: ConversationStyle.captionSize, muted: true))
            }
            return stack
        }
    }

    func codeBox(_ words: String) -> UIElement {
        shownLook.isDesign ? RequestDesignParts.well(words) : RequestParts.code(words)
    }

    private func diffBox(path: String, diff: PermissionRequestPreviewProjection.Diff, emptyText: String,
                         summary: UIElement) -> UIElement {
        let hasChanges = diff.additions + diff.deletions > 0
        var content: [UIElement] = [hasChanges ? FileChangeView.lines(diff.lines) : Self.notice(emptyText)]
        if hasChanges, diff.hiddenLineCount > 0 {
            content += [Self.rule(), Self.notice(L10n.format("%lld more lines", Int64(diff.hiddenLineCount)))]
        }
        if diff.omittedEditCount > 0 {
            content += [Self.rule(), Self.notice(L10n.format("%lld more edits", Int64(diff.omittedEditCount)))]
        }
        let box = FileChangeView.box(title: CodexFileChangeDiff.displayPath(path, workspaceURL: workspaceURL),
                                     summary: [summary], content: content)
        (box as? Border)?.background = WindowsTheme.elevated.brush
        return box
    }

    func providerContext(_ context: CodexRequestContextProjection, in panel: StackPanel, leavingOut left: String? = nil) {
        for message in context.messages {
            panel.children.append(Self.text(message, size: ConversationStyle.calloutSize))
        }
        for field in context.fields where field.id != left && (field.id != "command" || request.command == nil) {
            let stack = StackPanel()
            stack.spacing = 4
            if let title = field.titleKey {
                stack.children.append(Self.text(L10n.string(title), size: ConversationStyle.captionSize, muted: true))
            }
            stack.children.append(codeBox(field.text))
            panel.children.append(stack)
        }
        if !shownLook.isDesign, context.isEmpty, request.command == nil, let method = request.method {
            let line = Self.text(method, size: ConversationStyle.captionSize, muted: true)
            line.fontFamily = ConversationStyle.codeFont()
            panel.children.append(line)
        }
    }

    func refresh() {
        for refresher in refreshers { refresher() }
    }

    func questionForm(_ steps: [ConversationQuestionStep], in panel: StackPanel) -> Bool {
        let stepper = ConversationQuestionStepper(steps: steps, index: questionIndex)
        guard let step = stepper.current else { return false }
        let isAnswerable = answersForm
        let look = shownLook
        let form = StackPanel()
        form.spacing = 8
        panel.children.append(form)
        if !look.isDesign, let text = step.text, !text.isEmpty {
            form.children.append(Self.text(text, size: ConversationStyle.bodySize, semibold: true))
        }
        if !look.isDesign, step.allowsMultipleSelections {
            form.children.append(ConversationStyle.prose(L10n.string("Choose one or more"), size: ConversationStyle.captionSize,
                                                         tone: .secondary))
        }
        if step.isFreeTextOnly {
            let field = answerField(step, placeholder: L10n.string("Answer"), steps: steps, isAnswerable: isAnswerable)
            RequestParts.styleField(field, look: look)
            try? AutomationProperties.setName(field, step.text ?? L10n.string("Answer"))
            form.children.append(field)
        } else {
            let options = StackPanel()
            options.spacing = look.optionSpacing
            for option in step.options { options.children.append(optionControl(step, option, isAnswerable: isAnswerable)) }
            if step.allowsCustomAnswer {
                options.children.append(customAnswerRow(step, steps: steps, isAnswerable: isAnswerable))
            }
            form.children.append(step.showsPreviews ? withPreview(options, step: step) : options)
        }
        guard isAnswerable else { return false }
        form.children.append(stepButtons(step, stepper: stepper, steps: steps))
        keys.listen(on: form, isStepped: stepper.isStepped, move: { [weak self] in self?.moveByKeys($0, among: steps) },
                    goOn: { [weak self] in self?.goOnByKeys(from: step, steps: steps) })
        return true
    }

    static func panelHeaderBand(_ content: FrameworkElement, tooltip: String? = nil) -> Border {
        content.minHeight = 20
        let band = Border()
        band.background = WindowsTheme.subtleFill.brush
        band.borderBrush = WindowsTheme.separator.brush
        band.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        let topRadius = max(0, WindowsTheme.panelCornerRadius - 1)
        band.cornerRadius = CornerRadius(topLeft: topRadius, topRight: topRadius, bottomRight: 0, bottomLeft: 0)
        band.padding = Thickness(left: 16, top: 8, right: 16, bottom: 8)
        band.child = content
        if let tooltip, !tooltip.isEmpty { try? ToolTipService.setToolTip(band, tooltip) }
        return band
    }

    static func bandTitle(symbol: String, title: String, wraps: Bool = true) -> Grid {
        let row = Grid()
        row.columnSpacing = 6
        for width in [GridLength(value: 0, gridUnitType: .auto), GridLength(value: 1, gridUnitType: .star)] {
            let column = ColumnDefinition()
            column.width = width
            row.columnDefinitions.append(column)
        }
        row.children.append(ConversationStyle.icon(symbol, size: 13, brush: WindowsTheme.accent.brush))
        let label = wraps ? ConversationStyle.prose(title, size: ConversationStyle.calloutSize, semibold: true)
            : ConversationStyle.text(title, size: ConversationStyle.calloutSize, semibold: true, wraps: false)
        label.verticalAlignment = .center
        try? AutomationProperties.setHeadingLevel(label, .level3)
        try? Grid.setColumn(label, 1)
        row.children.append(label)
        return row
    }

    static func questionBand(title: String, steps: [ConversationQuestionStep], index: Int, behind: TextBlock? = nil,
                             onMove: @escaping @MainActor (_ index: Int, _ isByKeys: Bool) -> Void) -> Grid {
        let stepper = ConversationQuestionStepper(steps: steps, index: index)
        let row = Grid()
        row.columnSpacing = 8
        row.minHeight = 20
        for width in [GridLength(value: 1, gridUnitType: .star), GridLength(value: 0, gridUnitType: .auto),
                      GridLength(value: 0, gridUnitType: .auto)] {
            let column = ColumnDefinition()
            column.width = width
            row.columnDefinitions.append(column)
        }
        if let behind {
            try? Grid.setColumn(behind, 1)
            row.children.append(behind)
        }
        let leading = Grid()
        leading.columnSpacing = 6
        leading.verticalAlignment = .center
        let hasHeader = stepper.current?.header?.isEmpty == false
        let leadingWidths: [GridLength] = hasHeader
            ? [GridLength(value: 0, gridUnitType: .auto), GridLength(value: 0, gridUnitType: .auto),
               GridLength(value: 1, gridUnitType: .star)]
            : [GridLength(value: 0, gridUnitType: .auto), GridLength(value: 1, gridUnitType: .star)]
        for width in leadingWidths {
            let column = ColumnDefinition()
            column.width = width
            leading.columnDefinitions.append(column)
        }
        leading.children.append(ConversationStyle.icon(ConversationStyle.Glyph.question, size: 13,
                                                       brush: WindowsTheme.accent.brush))
        let titleLabel = ConversationStyle.text(title, size: ConversationStyle.calloutSize, semibold: true, wraps: false)
        titleLabel.verticalAlignment = .center
        try? AutomationProperties.setHeadingLevel(titleLabel, .level3)
        try? Grid.setColumn(titleLabel, 1)
        leading.children.append(titleLabel)
        if let header = stepper.current?.header, !header.isEmpty {
            let dot = ConversationStyle.text("·", size: ConversationStyle.calloutSize, tone: .tertiary,
                                             selectable: false, wraps: false)
            dot.verticalAlignment = .center
            let headerLabel = ConversationStyle.text(header, size: ConversationStyle.calloutSize, tone: .secondary,
                                                     wraps: false)
            headerLabel.verticalAlignment = .center
            let place = ConversationStyle.row([dot, headerLabel], shortening: 1)
            try? Grid.setColumn(place, 2)
            leading.children.append(place)
            HomeRows.shareRoom(of: leading, name: titleLabel, column: 1)
        }
        row.children.append(leading)
        if stepper.isStepped {
            let place = ConversationStyle.text(
                L10n.format("Question %lld of %lld", Int64(stepper.index + 1), Int64(stepper.steps.count)),
                size: ConversationStyle.captionSize, tone: .secondary, selectable: false, wraps: false
            )
            place.verticalAlignment = .center
            ConversationStyle.steadyDigits(place)
            let pager = ConversationStyle.row([
                pagerButton(ConversationStyle.Glyph.chevronLeft, label: L10n.string("Previous question"),
                            isEnabled: stepper.hasPrevious) { onMove(stepper.index - 1, $0) },
                place,
                pagerButton(ConversationStyle.Glyph.chevronRight, label: L10n.string("Next question"),
                            isEnabled: !stepper.isLast) { onMove(stepper.index + 1, $0) }
            ], spacing: 2)
            pager.verticalAlignment = .center
            try? Grid.setColumn(pager, 2)
            row.children.append(pager)
        }
        return row
    }

    private static func pagerButton(_ glyph: String, label: String, isEnabled: Bool,
                                    action: @escaping @MainActor (_ isByKeys: Bool) -> Void) -> Button {
        let mark = ConversationStyle.icon(glyph, size: 10, brush: WindowsTheme.secondaryText.brush)
        mark.horizontalAlignment = .center
        let frame = Border()
        SidebarStyle.leastSquare(20, of: frame)
        frame.child = mark
        let button = ConversationStyle.plainButton(frame, name: label) {}
        button.click.addHandler { sender, _ in action(KeptKeyboard.pressed(sender)) }
        suppressFocusVisual(button)
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.isEnabled = isEnabled
        if !isEnabled { mark.opacity = 0.35 }
        try? ToolTipService.setToolTip(button, label)
        return button
    }

    private func withPreview(_ options: StackPanel, step: ConversationQuestionStep) -> UIElement {
        let preview = QuestionPreview(options: options, links: links)
        refreshers.append { [unowned self] in
            let answer = self.input.answer(for: step), picked = answer?.options.first
            preview.show(step.preview(for: answer), under: step.options.firstIndex { $0.label == picked })
        }
        return preview.view
    }

    private func optionControl(_ step: ConversationQuestionStep, _ option: PermissionQuestionOption,
                               isAnswerable: Bool) -> UIElement {
        let label = RequestParts.optionLabel(option)
        let isPicked = { [unowned self] in self.input.answer(for: step)?.options.contains(option.label) == true }
        let pick: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.input.toggle(option.label, for: step)
            self.customChosen.remove(step.id)
            self.refresh()
        }
        let look = shownLook
        let row = optionRow(isAnswerable: isAnswerable, hasDetail: option.description?.isEmpty == false, isPicked: isPicked)
        refreshers.append { label.title.fontWeight = UWP.FontWeight(weight: look.optionWeight(isPicked: isPicked())) }
        if step.allowsMultipleSelections {
            let box = CheckBox()
            Self.suppressFocusVisual(box)
            box.content = label.view
            box.isEnabled = isAnswerable
            box.minWidth = 0
            box.horizontalAlignment = .stretch
            try? AutomationProperties.setName(box, option.label)
            try? AutomationProperties.setHelpText(box, option.description ?? "")
            box.click.addHandler { _, _ in pick() }
            refreshers.append { box.isChecked = isPicked() }
            row.child = isAnswerable ? keys.row(box, pick: pick) : box
            return row
        }
        let radio = RadioButton()
        Self.suppressFocusVisual(radio)
        radio.content = label.view
        radio.groupName = groupName(step.id)
        radio.isEnabled = isAnswerable
        radio.minWidth = 0
        radio.horizontalAlignment = .stretch
        try? AutomationProperties.setName(radio, option.label)
        try? AutomationProperties.setHelpText(radio, option.description ?? "")
        radio.click.addHandler { _, _ in pick() }
        refreshers.append { radio.isChecked = isPicked() }
        row.child = isAnswerable ? keys.row(radio, pick: pick) : radio
        return row
    }

    private func customAnswerRow(_ step: ConversationQuestionStep, steps: [ConversationQuestionStep],
                                 isAnswerable: Bool) -> UIElement {
        let field = answerField(step, placeholder: L10n.string("Type your own answer"), steps: steps,
                                isAnswerable: isAnswerable)
        try? AutomationProperties.setName(field, L10n.string("Other"))
        let isChosen = { [unowned self] in
            self.input.isCustomAnswerChosen(for: step)
                || (self.customChosen.contains(step.id) && self.input.answer(for: step) == nil)
        }
        let choose: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.input.chooseCustomAnswer(for: step)
            self.customChosen.insert(step.id)
            self.refresh()
            _ = try? field.focus(.programmatic)
        }
        let mark: Control
        if step.allowsMultipleSelections {
            let box = CheckBox()
            box.isEnabled = isAnswerable
            box.click.addHandler { _, _ in choose() }
            refreshers.append { box.isChecked = isChosen() }
            mark = box
        } else {
            let radio = RadioButton()
            radio.groupName = groupName(step.id)
            radio.isEnabled = isAnswerable
            radio.click.addHandler { _, _ in choose() }
            refreshers.append { radio.isChecked = isChosen() }
            mark = radio
        }
        try? AutomationProperties.setName(mark, L10n.string("Other"))
        mark.minWidth = 0
        Self.suppressFocusVisual(mark)
        let grid = RequestParts.fieldRow(mark, field)
        if isAnswerable { keys.place(mark, in: grid, pick: choose) }
        let row = optionRow(isAnswerable: isAnswerable, isPicked: isChosen)
        if shownLook.isDesign { grid.verticalAlignment = .center }
        row.child = grid
        return row
    }

    private func answerField(_ step: ConversationQuestionStep, placeholder: String, steps: [ConversationQuestionStep],
                             isAnswerable: Bool) -> Control {
        let goOn: @MainActor () -> Void = { [weak self] in
            guard let self, self.keys.takesEnter else { return }
            Task { @MainActor in self.goOnByKeys(from: step, steps: steps) }
        }
        if step.isSecret {
            let field = PasswordBox()
            Self.suppressFocusVisual(field)
            field.placeholderText = placeholder
            field.password = input.text[step.id] ?? ""
            field.isEnabled = isAnswerable
            typing.follow({ field.password }) { [weak self] in self?.answer(step, with: $0) }
            field.passwordChanged.addHandler { [weak self] _, _ in self?.typing.take() }
            field.keyDown.addHandler { _, args in
                guard let args, args.key == .enter else { return }
                args.handled = true
                goOn()
            }
            fields.append(field)
            return field
        }
        let field = TextBox()
        Self.suppressFocusVisual(field)
        field.placeholderText = placeholder
        field.isEnabled = isAnswerable
        RequestParts.takeLines(in: field, showing: input.text[step.id] ?? "", enter: goOn)
        typing.follow({ FeedbackDialog.lines(field.text) }) { [weak self] in self?.answer(step, with: $0) }
        field.textChanged.addHandler { [weak self] _, _ in self?.typing.take() }
        DroppedWords.take(on: field)
        fields.append(field)
        return field
    }

    private func stepButtons(_ step: ConversationQuestionStep, stepper: ConversationQuestionStepper,
                             steps: [ConversationQuestionStep]) -> UIElement {
        let look = shownLook
        var buttons: [FrameworkElement] = []
        var items: [RequestAnswerRow.Item] = []
        if look.isDesign, stepper.hasPrevious {
            items.append(.init(RequestDesignParts.quietButton(L10n.string("Back")) { [weak self] in
                self?.typing.take()
                self?.moveByKeys(-1, among: steps)
            }))
        }
        if step.canSkip {
            let skip = RequestParts.button(L10n.string("Skip"), isPrimary: false, look: look) { [weak self] in
                guard let self else { return }
                self.typing.take()
                self.input.skip(step)
                self.goOnByKeys(from: step, steps: steps)
            }
            Self.suppressFocusVisual(skip)
            buttons.append(skip)
            items.append(.init(skip))
        }
        if stepper.isLast {
            guard !look.isDesign else {
                items += responses.map { .init(designAnswer($0)) }
                return RequestDesignParts.footer(stepper, step: step, items)
            }
            buttons += responses.map { answerButton($0) }
        } else {
            let next = RequestParts.button(L10n.string("Next"), isPrimary: true, look: look) { [weak self] in
                self?.goOnByKeys(from: step, steps: steps)
            }
            Self.suppressFocusVisual(next)
            let waiting = WaitingButton(next)
            refreshers.append { [unowned self] in
                waiting.show(isReady: self.input.isSettled(step), reason: stepper.blocker(self.input))
            }
            buttons.append(waiting.view)
            items.append(.init(waiting, of: next))
        }
        return look.isDesign ? RequestDesignParts.footer(stepper, step: step, items) : Self.buttonRow(buttons)
    }

    private func move(to index: Int) {
        questionIndex = index
        draw()
    }

    private func answer(_ step: ConversationQuestionStep, with words: String) {
        input.setCustomAnswer(words, for: step)
        if !words.isEmpty { customChosen.remove(step.id) }
        refresh()
    }

    private func goOn(from step: ConversationQuestionStep, steps: [ConversationQuestionStep]) {
        typing.take()
        guard answersForm, input.isSettled(step) else { return }
        let stepper = ConversationQuestionStepper(steps: steps, index: questionIndex)
        if !stepper.isLast {
            move(to: stepper.index + 1)
        } else if let waiting = stepper.firstUnsettled(input) {
            move(to: waiting)
        } else if let submit = responses.first(where: { $0.route == .structured && $0.role == .primary })
                    ?? responses.first(where: { $0.route == .structured }) {
            send(submit)
        }
    }

    private func goOnByKeys(from step: ConversationQuestionStep, steps: [ConversationQuestionStep]) {
        let index = questionIndex
        goOn(from: step, steps: steps)
        if questionIndex != index { focusQuestion() }
    }

    private func moveByKeys(_ offset: Int, among steps: [ConversationQuestionStep]) {
        let index = ConversationQuestionStepper(steps: steps, index: questionIndex + offset).index
        guard index != questionIndex else { return }
        move(to: index)
        focusQuestion()
    }

    private func focusQuestion() {
        try? view.updateLayout()
        keys.focusFirst(or: fields.first)
    }

    private func planReview(_ plan: String, in panel: StackPanel) {
        let isPending = request.state == .pending
        if !isPending { texts = RequestParts.texts() }
        let box = RequestParts.box(MarkdownView.element(plan, texts: texts, links: links), isOnPanel: isPending, side: 16)
        try? AutomationProperties.setName(box, L10n.string("Proposed plan"))
        panel.children.append(box)
        guard answersForm else { return }
        panel.children.append(reasonField(L10n.string("Tell Claude what to change")))
    }

    func reasonField(_ title: String, enter: (@MainActor () -> Void)? = nil) -> TextBox {
        let reason = TextBox()
        Self.suppressFocusVisual(reason)
        RequestParts.styleField(reason, look: shownLook)
        reason.placeholderText = title
        RequestParts.takeLines(in: reason, showing: input.reason, enter: enter)
        try? AutomationProperties.setName(reason, title)
        typing.follow({ FeedbackDialog.lines(reason.text) }) { [weak self] in
            self?.input.reason = $0
            if self?.shownLook.isDesign == true { self?.refresh() }
        }
        reason.textChanged.addHandler { [weak self] _, _ in self?.typing.take() }
        DroppedWords.take(on: reason)
        fields.append(reason)
        return reason
    }

    func mcpForm(_ form: CodexMCPElicitationForm, in panel: StackPanel) {
        let form = MCPFormFields(
            form, group: request.id, isAnswerable: answersForm, read: { [weak self] in self?.input.fields ?? [:] },
            write: { [weak self] id, value in
                self?.input.fields[id] = value
                self?.refresh()
            })
        refreshers.append { form.refresh() }
        mcpFields = form
        fields += form.controls
        panel.children.append(form.view)
    }

    private func answerRow(_ responses: [ConversationRequestResponse]) -> UIElement {
        let controls = ConversationRequestResponses.controls(responses).map { control -> FrameworkElement in
            switch control {
            case let .answer(response): answerButton(response)
            case let .widerAllows(wider): widerAllowsButton(wider)
            }
        }
        return Self.buttonRow(controls)
    }

    private func widerAllowsButton(_ wider: [ConversationRequestResponse]) -> SplitButton {
        let first = wider[0]
        let button = SplitButton()
        Self.suppressFocusVisual(button)
        let title = ConversationAllowScope(first)?.name ?? first.title
        button.content = title
        ConversationStyle.paintGray(button, prefix: "SplitButton")
        RequestParts.size(button)
        button.click.addHandler { [weak self] _, _ in PressOnce.act { self?.send(first) } }
        try? AutomationProperties.setName(button, title)
        HoverHint.show(first.title, on: button, after: L10n.string("More allow options"))
        let menu = DesignMenus.menu(of: .requestCards)
        for response in wider {
            let scope = ConversationAllowScope(response)
            let text = scope.map { $0.name + "\n" + $0.scope } ?? response.title
            let item = ComposerParts.menuItem(text) { [weak self] in self?.send(response) }
            try? ToolTipService.setToolTip(item, response.title)
            refreshers.append { [unowned self] in
                item.isEnabled = self.request.route(for: response, input: self.input) != nil
            }
            menu.items.append(item)
        }
        button.flyout = menu
        refreshers.append { [unowned self] in
            button.isEnabled = wider.contains { self.request.route(for: $0, input: self.input) != nil }
        }
        return button
    }

    private func answerButton(_ response: ConversationRequestResponse) -> Button {
        let send: @MainActor () -> Void = { [weak self] in self?.send(response) }
        let button = RequestParts.button(response.title, key: composerKey(for: response), isPrimary: response.role == .primary,
                                         action: send)
        Self.suppressFocusVisual(button)
        refreshers.append { [unowned self] in button.isEnabled = self.request.route(for: response, input: self.input) != nil }
        return button
    }

    func composerKey(for response: ConversationRequestResponse) -> String? {
        guard let composerKeys,
              let pending = NotificationApprovalProjection.pendingRequest(for: request) else { return nil }
        if response.route == pending.allowOnce { return ComposerReturnKey.allowSymbol(composerKeys) }
        if response.route == pending.deny { return "Esc" }
        return nil
    }

    func send(_ response: ConversationRequestResponse, mode: String? = nil) {
        typing.take()
        mcpFields?.takeTyped()
        guard answering == nil, respond != nil, let route = request.route(for: response, input: input) else { return }
        let recordsForm = response.route == .structured && request.form?.questionSteps.isEmpty == false
        var answer = response
        answer.route = route
        guard let confirm else { return carryOut(answer, recordsForm: recordsForm, mode: mode) }
        let request = request
        Task { @MainActor [weak self] in
            guard await confirm(request, answer), let self, self.request.id == request.id else { return }
            self.carryOut(answer, recordsForm: recordsForm, mode: mode)
        }
    }

    private func carryOut(_ answer: ConversationRequestResponse, recordsForm: Bool, mode: String?) {
        guard answering == nil, let respond else { return }
        if recordsForm { sent = input }
        view.isHitTestVisible = false
        content.opacity = 0.6
        answering = Task { @MainActor [weak self, request, isTaken] in
            if let isTaken, await !isTaken(request) {
                if !Task.isCancelled { self?.takesAnswers() }
                return
            }
            try? await Task.sleep(for: Self.longestAnswer)
            if !Task.isCancelled { self?.takesAnswers() }
        }
        if let mode, let proceed = doors.proceed { proceed(request, mode) } else { respond(request, answer) }
    }

    private func takesAnswers() {
        answering?.cancel()
        answering = nil
        view.isHitTestVisible = true
        content.opacity = 1
    }

    static func suppressFocusVisual(_ control: Control) {
        control.useSystemFocusVisuals = !(control is TextBox || control is PasswordBox)
    }

    private func groupName(_ id: String) -> String { "\(request.id)\n\(id)" }

    static func text(_ string: String, size: Double = ConversationStyle.bodySize, semibold: Bool = false,
                     muted: Bool = false) -> TextBlock {
        ConversationStyle.prose(string, size: size, tone: muted ? .secondary : .primary, semibold: semibold)
    }

    static func wrapLabel(_ control: ContentControl, _ title: String) {
        control.content = ConversationStyle.prose(title, size: ConversationStyle.calloutSize, selectable: false)
        control.minWidth = 0
        control.horizontalAlignment = .stretch
        try? AutomationProperties.setName(control, title)
    }

    private func optionRow(isAnswerable: Bool, hasDetail: Bool = false, isPicked: @escaping () -> Bool) -> Border {
        Self.makeOptionRow(isAnswerable: isAnswerable, look: shownLook, hasDetail: hasDetail, isPicked: isPicked,
                           refreshers: &refreshers)
    }

    static func makeOptionRow(isAnswerable: Bool, look: RequestLook = .plain, hasDetail: Bool = false,
                              isPicked: @escaping () -> Bool, refreshers: inout [() -> Void]) -> Border {
        let row = Border()
        row.cornerRadius = ConversationStyle.corners(look.optionRadius)
        if look.isDesign { row.minHeight = look.leastOption(hasDetail: hasDetail) }
        row.padding = Thickness(left: 12, top: 0, right: 12, bottom: 0)
        var hovered = false
        var picked = false
        func paint(_ target: Border) {
            let idle = hovered && isAnswerable ? WindowsTheme.hoverFill : ConversationStyle.clear
            target.background = (picked ? WindowsTheme.selectedFill : idle).brush
        }
        row.pointerEntered.addHandler { sender, _ in
            guard let row = sender as? Border else { return }
            hovered = true
            paint(row)
        }
        row.pointerExited.addHandler { sender, _ in
            guard let row = sender as? Border else { return }
            hovered = false
            paint(row)
        }
        refreshers.append {
            picked = isPicked()
            paint(row)
        }
        return row
    }

    private static func notice(_ text: String) -> UIElement {
        let block = ConversationStyle.prose(text, size: ConversationStyle.captionSize, tone: .secondary)
        block.margin = Thickness(left: 10, top: 8, right: 10, bottom: 8)
        return block
    }

    private static func rule() -> Border {
        let rule = Border()
        rule.height = 1
        rule.background = WindowsTheme.separator.brush
        return rule
    }

    static func buttonRow(_ buttons: [FrameworkElement]) -> Grid {
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = 8
        row.horizontalAlignment = .right
        for button in buttons {
            button.horizontalAlignment = .right
            row.children.append(button)
        }
        let holder = Grid()
        holder.children.append(row)
        let stacked = Stacked()
        holder.sizeChanged.addHandler { sender, _ in
            guard let width = (sender as? FrameworkElement)?.actualWidth else { return }
            let needed = buttons.reduce(0) { $0 + $1.actualWidth } + 8 * Double(max(0, buttons.count - 1))
            guard (needed > width) != stacked.value else { return }
            stacked.value = needed > width
            row.orientation = stacked.value ? .vertical : .horizontal
        }
        return holder
    }

    private final class Stacked {
        var value = false
    }
}

@MainActor
final class RequestTyping {
    private var takes: [@MainActor () -> Void] = []

    func follow(_ read: @escaping @MainActor () -> String, _ write: @escaping @MainActor (String) -> Void) {
        var known = read()
        takes.append {
            let words = read()
            guard words != known else { return }
            known = words
            write(words)
        }
    }

    func take() {
        for take in takes { take() }
    }

    func finish() {
        take()
        takes = []
    }
}

@MainActor
final class CodexQuestionCard {
    let view = Border()
    private let content = StackPanel()
    private(set) var texts: FindableTexts? {
        didSet { texts?.menu?.selection = selection }
    }
    weak var selection: ConversationTextSelection? {
        didSet { texts?.menu?.selection = selection }
    }
    private let cardID = UUID().uuidString
    private let look: RequestLook
    private var questions: CodexQuestions
    private var answers: [String: ConversationQuestionAnswer]?
    private var onAnswer: (@MainActor (String) -> Void)?
    var wait: String? { didSet { if wait != oldValue { refresh() } } }
    private var input = ConversationRequestFormInput()
    private var untouched = ConversationRequestFormInput()
    private var questionIndex = 0
    private var sent: ConversationRequestFormInput?
    private var sentReply: String?
    private var customChosen: Set<String> = []
    private var host: StackPanel?
    private var refreshers: [() -> Void] = []
    private let typing = RequestTyping()
    private var fields: [Control] = []
    private let keys = QuestionKeys()

    init(questions: CodexQuestions, answers: [String: ConversationQuestionAnswer]? = nil,
         onAnswer: (@MainActor (String) -> Void)? = nil, look: RequestLook = .plain) {
        self.questions = questions
        self.look = look
        self.answers = answers
        self.onAnswer = onAnswer
        if answers == nil { input = questions.startingInput }
        untouched = input
        view.child = content
        KeyboardRest.prepare(view)
        draw()
    }

    func update(questions: CodexQuestions, answers: [String: ConversationQuestionAnswer]?,
                onAnswer: (@MainActor (String) -> Void)?) {
        let canAnswerChanged = (self.onAnswer == nil) != (onAnswer == nil)
        self.onAnswer = onAnswer
        guard questions != self.questions || answers != self.answers || canAnswerChanged else { return }
        let typed = heldFocus, shown = shownQuestion, isNew = questions != self.questions
        let held = typed == nil ? KeptKeyboard(in: content) : nil
        if isNew {
            let start = answers == nil ? questions.startingInput : ConversationRequestFormInput()
            let draft = answers == nil && !asked.isEmpty ? openAnswer?.carried(to: questions.askedIDs, from: start) : nil
            self.questions = questions
            sent = nil
            questionIndex = draft?.index ?? 0
            customChosen = draft?.customChosen ?? []
            input = draft?.input ?? start
            untouched = start
        }
        self.answers = answers
        draw()
        let isSame = !isNew || (shown != nil && shown == shownQuestion)
        giveBack(isSame ? typed : nil)
        guard let held, answers == nil else { return }
        if isSame, held.returns(to: content) { view.leaveOutQuickPress() } else { KeyboardRest.take(in: view) }
    }

    var asked: [String] { questions.askedIDs }

    private var shownQuestion: String? { asked.indices.contains(questionIndex) ? asked[questionIndex] : nil }

    private func giveBack(_ held: HeldFocus?) {
        guard let held else { return }
        try? view.updateLayout()
        held.restore()
    }

    func place(in panel: StackPanel) {
        host = ConversationCardPlacement.place(view, in: panel, from: host)
    }

    func claimed(by panel: StackPanel) -> UIElement {
        host = ConversationCardPlacement.claim(view, for: panel, from: host)
        return view
    }

    var heldFocus: HeldFocus? { HeldFocus(fields) { [weak self] in self?.fields ?? [] } }

    func reopen(for unsent: Set<String>) {
        guard sent != nil, let sentReply, unsent.contains(sentReply) else { return }
        (sent, self.sentReply) = (nil, nil)
        draw()
    }

    var isSent: Bool { sent != nil }

    var holdsKeyboard: Bool { sent == nil && KeptKeyboard(in: view) != nil }

    var openAnswer: OpenAnswers.Draft? {
        guard answers == nil, sent == nil else { return nil }
        typing.take()
        guard input != untouched || questionIndex > 0 || !customChosen.isEmpty else { return nil }
        return .init(input: input, index: questionIndex, customChosen: customChosen, asked: asked)
    }

    func takeBack(_ draft: OpenAnswers.Draft) {
        guard let draft = draft.asked == asked ? draft : draft.carried(to: asked, from: untouched) else { return }
        input = draft.input
        questionIndex = draft.index
        customChosen = draft.customChosen
        draw()
    }

    private var steps: [ConversationQuestionStep] { questions.steps }

    private func draw() {
        content.children.clear()
        texts = nil
        refreshers = []
        typing.finish()
        fields = []
        keys.reset()
        let steps = self.steps
        let isSkipped = answers == nil && questions.areSkipped
        view.visibility = isSkipped ? .collapsed : .visible
        if isSkipped { return }
        if let answered = answers ?? sent.map({ $0.answers(for: steps) }) {
            content.spacing = 12
            RequestParts.dress(view, as: .answered, radius: look.answeredRadius)
            content.children.append(RequestParts.outcomeLine(ConversationStyle.Glyph.check,
                                                             "\(L10n.string("Answered")) · \(questions.title)"))
            texts = RequestParts.texts()
            content.children.append(RequestParts.questionSummary(steps, answers: answered, texts: texts))
            return
        }

        let stepper = ConversationQuestionStepper(steps: steps, index: questionIndex)
        guard let step = stepper.current else { return }
        let isAnswerable = onAnswer != nil
        let body = look.isDesign ? designBody(of: step) : plainBody(steps)
        let form = StackPanel()
        form.spacing = 8
        body.children.append(form)
        if !look.isDesign, let text = step.text, !text.isEmpty {
            form.children.append(RequestCard.text(text, size: ConversationStyle.bodySize, semibold: true))
        }
        if let hint = step.hint, !hint.isEmpty {
            form.children.append(ConversationStyle.prose(hint, size: ConversationStyle.captionSize, tone: .secondary))
        }
        if step.isFreeTextOnly {
            let field = answerField(step, placeholder: L10n.string("Answer"), steps: steps, isAnswerable: isAnswerable)
            RequestParts.styleField(field, look: look)
            try? AutomationProperties.setName(field, step.text ?? L10n.string("Answer"))
            form.children.append(field)
        } else {
            let options = StackPanel()
            options.spacing = look.optionSpacing
            for option in step.options { options.children.append(optionControl(step, option, isAnswerable: isAnswerable)) }
            if step.allowsCustomAnswer {
                options.children.append(customAnswerRow(step, steps: steps, isAnswerable: isAnswerable))
            }
            form.children.append(options)
        }
        if isAnswerable {
            form.children.append(stepButtons(step, stepper: stepper, steps: steps))
            keys.listen(on: form, isStepped: stepper.isStepped, move: { [weak self] in self?.moveByKeys($0, among: steps) },
                        goOn: { [weak self] in self?.goOnByKeys(from: step, steps: steps) })
        }
        refresh()
    }

    private func designBody(of step: ConversationQuestionStep) -> StackPanel {
        content.spacing = look.gap
        RequestDesignParts.dress(view, isFloating: false)
        let title = step.text.flatMap { $0.isEmpty ? nil : $0 } ?? questions.title
        content.children.append(RequestDesignParts.header(ConversationStyle.Glyph.question, title, isWhole: true))
        return content
    }

    private func plainBody(_ steps: [ConversationQuestionStep]) -> StackPanel {
        content.spacing = 0
        RequestParts.dress(view, as: .waiting)

        let band = RequestCard.questionBand(title: questions.title, steps: steps,
                                            index: questionIndex) { [weak self] next, isByKeys in
            self?.move(to: next)
            if isByKeys { self?.focusQuestion() }
        }
        content.children.append(RequestCard.panelHeaderBand(band))

        let body = StackPanel()
        body.spacing = 12
        body.margin = Thickness(left: 16, top: 16, right: 16, bottom: 16)
        content.children.append(body)
        return body
    }

    private func optionControl(_ step: ConversationQuestionStep, _ option: PermissionQuestionOption,
                               isAnswerable: Bool) -> UIElement {
        let isRecommended = option.label == step.recommendedOption
        let label = RequestParts.optionLabel(option, isRecommended: isRecommended)
        let isPicked = { [unowned self] in self.input.answer(for: step)?.options.contains(option.label) == true }
        let row = RequestCard.makeOptionRow(isAnswerable: isAnswerable, look: look,
                                            hasDetail: option.description?.isEmpty == false, isPicked: isPicked,
                                            refreshers: &refreshers)
        refreshers.append { [look] in label.title.fontWeight = UWP.FontWeight(weight: look.optionWeight(isPicked: isPicked())) }
        let radio = RadioButton()
        RequestCard.suppressFocusVisual(radio)
        radio.content = label.view
        radio.groupName = "\(cardID)\n\(step.id)"
        radio.isEnabled = isAnswerable
        radio.minWidth = 0
        radio.horizontalAlignment = .stretch
        try? AutomationProperties.setName(radio, isRecommended ? option.label + ", " + L10n.string("Recommended") : option.label)
        try? AutomationProperties.setHelpText(radio, option.description ?? "")
        let pick: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.input.toggle(option.label, for: step)
            self.customChosen.remove(step.id)
            self.refresh()
        }
        radio.click.addHandler { _, _ in pick() }
        refreshers.append { radio.isChecked = isPicked() }
        row.child = isAnswerable ? keys.row(radio, pick: pick) : radio
        return row
    }

    private func customAnswerRow(_ step: ConversationQuestionStep, steps: [ConversationQuestionStep],
                                 isAnswerable: Bool) -> UIElement {
        let field = answerField(step, placeholder: L10n.string("Type your own answer"), steps: steps,
                                isAnswerable: isAnswerable)
        try? AutomationProperties.setName(field, L10n.string("Other"))
        let isChosen = { [unowned self] in
            self.input.isCustomAnswerChosen(for: step)
                || (self.customChosen.contains(step.id) && self.input.answer(for: step) == nil)
        }
        let radio = RadioButton()
        RequestCard.suppressFocusVisual(radio)
        radio.groupName = "\(cardID)\n\(step.id)"
        radio.isEnabled = isAnswerable
        radio.minWidth = 0
        try? AutomationProperties.setName(radio, L10n.string("Other"))
        let choose: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.input.chooseCustomAnswer(for: step)
            self.customChosen.insert(step.id)
            self.refresh()
            _ = try? field.focus(.programmatic)
        }
        radio.click.addHandler { _, _ in choose() }
        refreshers.append { radio.isChecked = isChosen() }
        let grid = RequestParts.fieldRow(radio, field)
        if isAnswerable { keys.place(radio, in: grid, pick: choose) }
        let row = RequestCard.makeOptionRow(isAnswerable: isAnswerable, look: look, isPicked: isChosen, refreshers: &refreshers)
        if look.isDesign { grid.verticalAlignment = .center }
        row.child = grid
        return row
    }

    private func answerField(_ step: ConversationQuestionStep, placeholder: String, steps: [ConversationQuestionStep],
                             isAnswerable: Bool) -> Control {
        let field = TextBox()
        RequestCard.suppressFocusVisual(field)
        field.placeholderText = placeholder
        field.isEnabled = isAnswerable
        RequestParts.takeLines(in: field, showing: input.text[step.id] ?? "") { [weak self] in
            guard let self, self.keys.takesEnter else { return }
            Task { @MainActor in self.goOnByKeys(from: step, steps: steps) }
        }
        typing.follow({ FeedbackDialog.lines(field.text) }) { [weak self] in self?.answer(step, with: $0) }
        field.textChanged.addHandler { [weak self] _, _ in self?.typing.take() }
        DroppedWords.take(on: field)
        fields.append(field)
        return field
    }

    private func stepButtons(_ step: ConversationQuestionStep, stepper: ConversationQuestionStepper,
                             steps: [ConversationQuestionStep]) -> UIElement {
        var buttons: [FrameworkElement] = []
        var items: [RequestAnswerRow.Item] = []
        if look.isDesign, stepper.hasPrevious {
            items.append(.init(RequestDesignParts.quietButton(L10n.string("Back")) { [weak self] in
                self?.typing.take()
                self?.moveByKeys(-1, among: steps)
            }))
        }
        if step.canSkip {
            let skip = RequestParts.button(L10n.string("Skip"), isPrimary: false, look: look) { [weak self] in
                guard let self else { return }
                self.typing.take()
                self.input.skip(step)
                self.goOnByKeys(from: step, steps: steps)
            }
            RequestCard.suppressFocusVisual(skip)
            buttons.append(skip)
            items.append(.init(skip))
        }
        if stepper.isLast {
            let send = RequestParts.button(L10n.string("Send"), key: look.isDesign ? SendShortcut.return.sendSymbol : nil,
                                           isPrimary: true, look: look) { [weak self] in self?.submit() }
            RequestCard.suppressFocusVisual(send)
            let waiting = WaitingButton(send)
            refreshers.append { [unowned self] in
                waiting.show(isReady: self.onAnswer != nil && self.wait == nil && steps.allSatisfy(self.input.isSettled),
                             reason: self.wait ?? stepper.blocker(self.input))
            }
            buttons.append(waiting.view)
            items.append(.init(waiting, of: send))
        } else {
            let next = RequestParts.button(L10n.string("Next"), isPrimary: true, look: look) { [weak self] in
                self?.goOnByKeys(from: step, steps: steps)
            }
            RequestCard.suppressFocusVisual(next)
            let waiting = WaitingButton(next)
            refreshers.append { [unowned self] in
                waiting.show(isReady: self.input.isSettled(step), reason: stepper.blocker(self.input))
            }
            buttons.append(waiting.view)
            items.append(.init(waiting, of: next))
        }
        return look.isDesign ? RequestDesignParts.footer(stepper, step: step, items) : RequestCard.buttonRow(buttons)
    }

    private func move(to index: Int) {
        questionIndex = index
        draw()
    }

    private func answer(_ step: ConversationQuestionStep, with words: String) {
        input.setCustomAnswer(words, for: step)
        if !words.isEmpty { customChosen.remove(step.id) }
        refresh()
    }

    private func goOn(from step: ConversationQuestionStep, steps: [ConversationQuestionStep]) {
        typing.take()
        guard onAnswer != nil, input.isSettled(step) else { return }
        let stepper = ConversationQuestionStepper(steps: steps, index: questionIndex)
        if !stepper.isLast {
            move(to: stepper.index + 1)
        } else if let waiting = stepper.firstUnsettled(input) {
            move(to: waiting)
        } else {
            submit()
        }
    }

    private func goOnByKeys(from step: ConversationQuestionStep, steps: [ConversationQuestionStep]) {
        let index = questionIndex
        goOn(from: step, steps: steps)
        if questionIndex != index { focusQuestion() }
    }

    private func moveByKeys(_ offset: Int, among steps: [ConversationQuestionStep]) {
        let index = ConversationQuestionStepper(steps: steps, index: questionIndex + offset).index
        guard index != questionIndex else { return }
        move(to: index)
        focusQuestion()
    }

    private func focusQuestion() {
        try? view.updateLayout()
        keys.focusFirst(or: fields.first)
    }

    private func submit() {
        typing.take()
        guard wait == nil else { return refresh() }
        guard let onAnswer, steps.allSatisfy(input.isSettled) else { return }
        let reply = questions.reply(input)
        if reply == nil { questions.skip() } else { (sent, sentReply) = (input, reply) }
        draw()
        if let reply { onAnswer(reply) }
    }

    private func refresh() {
        for refresher in refreshers { refresher() }
    }
}
