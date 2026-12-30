import SwiftUI

struct ConversationRequestCard: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let request: ConversationRequest
    let actions: ConversationActions
    var answeredByComposerKeys = true
    var waitingBehind = 0

    @State private var input: ConversationRequestFormInput
    @AppStorage(SendShortcut.preferenceKey) private var sendShortcut = SendShortcut.return
    @State private var questionIndex: Int
    @State private var sent: ConversationRequestFormInput?

    init(request: ConversationRequest, actions: ConversationActions, answeredByComposerKeys: Bool = true,
         waitingBehind: Int = 0, input: ConversationRequestFormInput = .init(), questionIndex: Int = 0) {
        self.request = request
        self.actions = actions
        self.answeredByComposerKeys = answeredByComposerKeys
        self.waitingBehind = waitingBehind
        var start = input
        if request.state == .pending, let form = request.form { start.preselect(form.questionSteps) }
        _input = State(initialValue: start)
        _questionIndex = State(initialValue: questionIndex)
        _sent = State(initialValue: nil)
    }

    var body: some View {
        if request.state == .pending {
            if NewDesign.isOn {
                DesignRequestCard(request: request, actions: actions, answeredByComposerKeys: answeredByComposerKeys,
                                  waitingBehind: waitingBehind, floats: false, input: input)
            } else {
                pendingCard
            }
        } else if NewDesign.isOn, request.form == nil, request.closure != nil {
            DesignRequestClosedLine(request: request)
        } else {
            answered
        }
    }

    private var pendingCard: some View {
        let responses = offeredResponses
        let usesDescriptionAsHeadline = request.descriptionHeadline != nil
        return VStack(alignment: .leading, spacing: ConversationRequestSurface.blockSpacing) {
            if let headline = request.descriptionHeadline {
                Text(headline)
                    .font(.parity(.control, weight: .semibold, scale: interfaceScale))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !usesDescriptionAsHeadline, let detail = request.detail,
               request.preview?.repeats(detail) != true {
                Text(detail)
                    .font(.parity(.control, scale: interfaceScale))
                    .foregroundStyle(.secondaryText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let preview = request.preview {
                PermissionRequestPreviewView(preview: preview, showsDescription: !usesDescriptionAsHeadline)
            } else if let command = request.command {
                CodexBoundedOutput(text: command, folds: false, onRequestPanel: true)
            }
            if showsProviderContext, let context = request.codexContext {
                providerContext(context)
            }

            switch request.form {
            case let .choices(questions):
                questionForm(ConversationRequestForm.choices(questions).questionSteps, responses: responses)
            case let .planReview(plan):
                planBody(plan, onPanel: true)
                if answersForm(responses) {
                    TextField(designPrompt: L10n.string("Tell Claude what to change"), text: $input.reason, axis: .vertical)
                        .lineLimit(1...4)
                        .wrapsBetweenWords()
                        .conversationRequestField()
                        .accessibilityLabel(L10n.string("Tell Claude what to change"))
                }
            case let .freeText(questions):
                questionForm(ConversationRequestForm.freeText(questions).questionSteps, responses: responses)
            case let .mcpForm(form):
                CodexMCPElicitationFormView(form: form, input: $input.fields, isAnswerable: answersForm(responses))
            case nil:
                EmptyView()
            }

            if !drawsAnswersInForm(responses) {
                if responses.isEmpty {
                    Text(request.unanswerableReason ?? L10n.string("This Codex request needs a structured response."))
                        .font(.parity(.caption, scale: interfaceScale))
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    responseButtons(responses)
                }
            }
        }
        .modifier(ConversationRequestSurface(header: AnyView(header)))
    }

    @ViewBuilder
    private var answered: some View {
        switch request.form {
        case .choices, .freeText:
            ConversationAnsweredBlock { outcomeLine } content: {
                questionForm(request.form?.questionSteps ?? [], responses: [])
            }
        case let .planReview(plan):
            VStack(alignment: .leading, spacing: ParitySpace.s8) {
                outcomeLine
                planBody(plan, onPanel: false)
            }
        case let .mcpForm(form):
            ConversationAnsweredBlock { outcomeLine } content: {
                CodexMCPElicitationFormView(form: form, input: $input.fields, isAnswerable: false)
            }
        case nil:
            outcomeLine
        }
    }

    private var outcomeLine: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s4) {
            ConversationOutcomeLabel(symbol: outcomeSymbol, state: stateTitle, title: request.title,
                                     detail: request.outcomeDetail)
            stateNote
        }
        .help(request.method ?? "")
    }

    private var offeredResponses: [ConversationRequestResponse] {
        guard request.state == .pending else { return [] }
        return request.offeredResponses(canChooseOption: actions.chooseOption != nil, canAnswer: actions.answer != nil)
    }

    private func answersForm(_ responses: [ConversationRequestResponse]) -> Bool {
        responses.contains { $0.route == .structured }
    }

    private func drawsAnswersInForm(_ responses: [ConversationRequestResponse]) -> Bool {
        guard answersForm(responses) else { return false }
        switch request.form {
        case .choices, .freeText: return true
        case .planReview, .mcpForm, nil: return false
        }
    }

    @ViewBuilder
    private var header: some View {
        if let steps = request.form?.questionSteps, !steps.isEmpty {
            ConversationQuestionBand(title: request.title, steps: steps, index: $questionIndex,
                                     waitingBehind: waitingBehind)
                .help(request.method ?? "")
        } else {
            HStack(alignment: .firstTextBaseline, spacing: ParitySpace.s8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    ConversationRequestBandTitle(symbol: waitingSymbol, title: request.title)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                ConversationRequestsBehindLabel(count: waitingBehind)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(request.method ?? "")
        }
    }

    private var waitingSymbol: String {
        switch request.form {
        case .choices, .freeText: "questionmark.bubble"
        case .planReview: "list.bullet.clipboard"
        case .mcpForm: "square.and.pencil"
        case nil: "hand.raised"
        }
    }

    private var stateTitle: String { request.stateTitle }

    private var outcomeSymbol: String {
        switch request.state {
        case .pending: "hourglass"
        case .allowed, .answered: "checkmark.circle"
        case .denied, .rejected: "xmark.circle"
        case .expired: "clock"
        }
    }

    @ViewBuilder
    private var stateNote: some View {
        switch request.state {
        case let .expired(message?) where !message.isEmpty:
            Text(message)
                .font(.parity(.caption, scale: interfaceScale))
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        case let .rejected(message) where !message.isEmpty:
            Text(message)
                .font(.parity(.caption, scale: interfaceScale))
                .foregroundStyle(.secondaryText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        default:
            EmptyView()
        }
    }

    private var showsProviderContext: Bool {
        if case .freeText = request.form { return false }
        return true
    }

    @ViewBuilder
    private func providerContext(_ context: CodexRequestContextProjection) -> some View {
        let fields = context.fields.filter { $0.id != "command" || request.command == nil }
        ForEach(context.messages, id: \.self) { message in
            Text(message)
                .font(.parity(.control, scale: interfaceScale))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        ForEach(fields) { field in
            VStack(alignment: .leading, spacing: ParitySpace.s4) {
                if let title = field.titleKey {
                    Text(L10n.string(title))
                        .font(.parity(.caption, scale: interfaceScale))
                        .foregroundStyle(.secondaryText)
                }
                CodexBoundedOutput(text: field.text, folds: false, onRequestPanel: true)
            }
        }
        if context.isEmpty, request.command == nil, let method = request.method {
            Text(method)
                .font(.system(size: ParityType.caption.size * interfaceScale, design: .monospaced)).fontDesign(nil)
                .foregroundStyle(.secondaryText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func questionForm(_ steps: [ConversationQuestionStep], responses: [ConversationRequestResponse]) -> some View {
        if request.state == .pending {
            let isAnswerable = answersForm(responses)
            ConversationQuestionStepsView(
                steps: steps, input: $input, index: $questionIndex, isAnswerable: isAnswerable,
                submit: submitForm
            ) {
                ForEach(Array(responses.enumerated()), id: \.offset) { _, response in
                    responseButton(response)
                }
            }
        } else {
            ConversationQuestionSummary(
                steps: steps,
                answers: request.recordedAnswers ?? sent.map { $0.answers(for: steps) }
            )
        }
    }

    private func submitForm() {
        let responses = offeredResponses
        guard let response = responses.first(where: { $0.route == .structured && $0.role == .primary })
            ?? responses.first(where: { $0.route == .structured }) else { return }
        send(response)
    }

    private func planBody(_ plan: String, onPanel: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: ParityRadius.row)
        return TranscriptMarkdownText(text: plan)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, ParitySpace.s16)
            .padding(.vertical, ParitySpace.s12)
            .background(onPanel ? ParityTheme.elevated : ParityTheme.subtleFill, in: shape)
            .overlay { if onPanel { shape.strokeBorder(ParityTheme.separator) } }
            .accessibilityLabel(L10n.string("Proposed plan"))
    }

    private func responseButtons(_ responses: [ConversationRequestResponse]) -> some View {
        let controls = ConversationRequestResponses.controls(responses)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: ParitySpace.s8) {
                Spacer(minLength: 0)
                ForEach(Array(controls.enumerated()), id: \.offset) { _, control in
                    answerControl(control)
                }
            }
            VStack(alignment: .trailing, spacing: ParitySpace.s8) {
                ForEach(Array(controls.enumerated()), id: \.offset) { _, control in
                    answerControl(control)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func answerControl(_ control: ConversationRequestResponses.AnswerControl) -> some View {
        switch control {
        case let .answer(response): responseButton(response)
        case let .widerAllows(wider): widerAllowsButton(wider)
        }
    }

    @ViewBuilder
    private func widerAllowsButton(_ wider: [ConversationRequestResponse]) -> some View {
        let first = wider[0]
        let name = ConversationAllowScope(first)?.name ?? first.title
        Menu {
            ForEach(Array(wider.enumerated()), id: \.offset) { _, response in
                let scope = ConversationAllowScope(response)
                Button { send(response) } label: {
                    Text(scope?.name ?? response.title)
                    if let scope { Text(scope.scope) }
                }
                .disabled(request.route(for: response, input: input) == nil)
            }
        } label: {
            Text(name)
        } primaryAction: {
            send(first)
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .fixedSize()
        .parityPointer()
        .disabled(wider.allSatisfy { request.route(for: $0, input: input) == nil })
        .accessibilityLabel(name)
        .accessibilityHint(L10n.string("More allow options"))
        .help(first.title)
    }

    private func send(_ response: ConversationRequestResponse) {
        guard let route = request.route(for: response, input: input) else { return }
        if response.route == .structured, request.form?.questionSteps.isEmpty == false { sent = input }
        actions.respond(request.id, route)
    }

    @ViewBuilder
    private func responseButton(_ response: ConversationRequestResponse) -> some View {
        let route = request.route(for: response, input: input)
        let role: ButtonRole? = response.role == .destructive ? .destructive : nil
        let send = { self.send(response) }
        let keys = keys(for: response)
        let help = ShortcutHelp.text(response.title, keys)
        let label = HStack(spacing: ParitySpace.s8) {
            Text(response.title)
            if let key = keys.first { ConversationKeyCap(shortcut: key) }
        }
        if response.role == .primary {
            Button(role: role, action: send) { label }
                .parityPrimaryActionButton()
                .parityPointer()
                .disabled(route == nil)
                .accessibilityLabel(response.title)
                .help(help)
        } else {
            Button(role: role, action: send) { label }
                .buttonStyle(.bordered)
                .parityPointer()
                .disabled(route == nil)
                .accessibilityLabel(response.title)
                .help(help)
        }
    }

    private func keys(for response: ConversationRequestResponse) -> [KeyboardShortcut] {
        guard actions.answersFromComposer, answeredByComposerKeys,
              let pending = NotificationApprovalProjection.pendingRequest(for: request) else { return [] }
        if response.route == pending.allowOnce { return ComposerApprovalKey.allow(sendShortcut) }
        if response.route == pending.deny { return ComposerApprovalKey.deny }
        return []
    }
}

struct ConversationRequestSurface: ViewModifier {
    var header: AnyView? = nil

    static let inset = ParitySpace.s16
    static let blockSpacing = ParitySpace.s12
    static let bandContentHeight: CGFloat = 20
    static let optionInset = ParitySpace.s12

    @ViewBuilder
    func body(content: Content) -> some View {
        if NewDesign.isOn {
            VStack(alignment: .leading, spacing: Self.blockSpacing) {
                header
                content
            }
            .padding(Self.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ParityTheme.card, in: RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous))
            .focusEffectDisabled()
        } else {
            legacy(content)
        }
    }

    private func legacy(_ content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: ParityRadius.surface)
        return VStack(alignment: .leading, spacing: 0) {
            if let header {
                header
                    .frame(minHeight: Self.bandContentHeight)
                    .padding(.horizontal, Self.inset)
                    .padding(.vertical, ParitySpace.s8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ParityTheme.subtleFill)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(ParityTheme.separator).frame(height: 1)
                    }
            }
            content
                .padding(Self.inset)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background { ConversationRequestPanel() }
        .clipShape(shape)
        .focusEffectDisabled()
    }
}

struct ConversationRequestPanel: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ParityRadius.surface)
        shape.fill(ParityTheme.elevated)
            .overlay { shape.fill(ParityTheme.requestPanelFill) }
            .overlay { shape.strokeBorder(ParityTheme.strongSeparator) }
    }
}

struct ConversationRequestsBehindLabel: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let count: Int

    var body: some View {
        if count > 0 {
            Text(L10n.format("%lld more waiting", Int64(count)))
                .font(.parity(.caption, scale: interfaceScale).monospacedDigit())
                .foregroundStyle(.secondaryText)
                .lineLimit(1)
                .fixedSize()
        }
    }
}

struct ConversationKeyCap: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let shortcut: KeyboardShortcut

    var body: some View {
        Text(verbatim: shortcut.key == .escape && shortcut.modifiers.isEmpty ? "Esc" : shortcut.displayText)
            .font(.parity(.caption, weight: .medium, scale: interfaceScale))
            .fixedSize()
            .padding(.horizontal, ParitySpace.s4)
            .frame(minWidth: 16 * interfaceScale, minHeight: 16 * interfaceScale)
            .overlay { RoundedRectangle(cornerRadius: 4).stroke(.foreground.opacity(0.3)) }
            .opacity(0.85)
            .accessibilityHidden(true)
    }
}

struct ConversationOutcomeLabel: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let symbol: String
    let state: String
    let title: String
    var detail: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol)
                .accessibilityHidden(true)
            Text(state)
            Text(verbatim: "·").foregroundStyle(.tertiaryText).accessibilityHidden(true)
            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
            if let detail {
                Text(detail)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .font(.parity(.control, scale: interfaceScale))
        .foregroundStyle(.secondaryText)
    }
}

struct ConversationAnsweredBlock<Header: View, Content: View>: View {
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s12) {
            header()
            content()
        }
        .padding(.horizontal, ParitySpace.s16)
        .padding(.vertical, ParitySpace.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.subtleFill, in: RoundedRectangle(cornerRadius: ParityRadius.surface))
        .accessibilityElement(children: .contain)
    }
}

extension View {
    func conversationRequestField() -> some View {
        modifier(ConversationRequestFieldStyle())
    }
}

private struct ConversationRequestFieldStyle: ViewModifier {
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: ParityRadius.row)
        content
            .textFieldStyle(.plain)
            .font(.parity(.control, scale: interfaceScale))
            .padding(.horizontal, ParitySpace.s12)
            .padding(.vertical, ParitySpace.s8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ParityTheme.input, in: shape)
            .overlay { shape.strokeBorder(ParityTheme.strongSeparator) }
            .focusEffectDisabled()
    }
}
