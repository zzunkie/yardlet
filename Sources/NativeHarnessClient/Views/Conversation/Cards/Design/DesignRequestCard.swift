import SwiftUI

struct DesignRequestCard: View {
    let request: ConversationRequest
    let actions: ConversationActions
    var answeredByComposerKeys = true
    var waitingBehind = 0
    var floats = true

    @State private var input: ConversationRequestFormInput
    @State private var questionIndex = 0
    @State private var isExplainingDenial = false
    @AppStorage(SendShortcut.preferenceKey) private var sendShortcut = SendShortcut.return
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    init(request: ConversationRequest, actions: ConversationActions, answeredByComposerKeys: Bool = true,
         waitingBehind: Int = 0, floats: Bool = true, input: ConversationRequestFormInput = .init()) {
        self.request = request
        self.actions = actions
        self.answeredByComposerKeys = answeredByComposerKeys
        self.waitingBehind = waitingBehind
        self.floats = floats
        var start = input
        if let form = request.form { start.preselect(form.questionSteps) }
        _input = State(initialValue: start)
    }

    private var responses: [ConversationRequestResponse] {
        request.offeredResponses(canChooseOption: actions.chooseOption != nil, canAnswer: actions.answer != nil)
    }

    private var steps: [ConversationQuestionStep] { request.form?.questionSteps ?? [] }

    var body: some View {
        if case let .planReview(plan) = request.form {
            DesignPlanCard(plan: plan, proceed: actions.proceedPlan == nil ? nil : actions.planProceed,
                           waitingBehind: waitingBehind, floats: floats, onProceed: proceed,
                           onRequestChanges: actions.answer == nil ? nil : { reason in
                               actions.respond(request.id, reason.isEmpty ? .decision(.deny) : .answer(.denial(reason: reason)))
                           })
        } else {
            DesignRequestPanel(symbol: symbol, title: title, waiting: waitingBehind, floats: floats) { content }
                .help(request.method ?? "")
        }
    }

    private func proceed(_ mode: ConversationPlanProceed.Mode?) {
        if let mode, let proceedPlan = actions.proceedPlan {
            proceedPlan(request.id, mode.value)
        } else if let approve = responses.first(where: { $0.role == .primary }) {
            send(approve)
        }
    }

    private var symbol: String {
        switch request.form {
        case .choices, .freeText: "questionmark.bubble"
        case .planReview: "list.bullet.clipboard"
        case .mcpForm: "square.and.pencil"
        case nil:
            switch request.preview {
            case .edits?, .write?: "pencil.line"
            default: "checkmark.shield"
            }
        }
    }

    private var title: String {
        if !steps.isEmpty {
            let stepper = ConversationQuestionStepper(steps: steps, index: questionIndex)
            if let text = stepper.current?.text, !text.isEmpty { return text }
        }
        return request.descriptionHeadline ?? request.title
    }

    @ViewBuilder
    private var content: some View {
        let responses = responses
        if request.descriptionHeadline == nil, let detail = request.detail, request.preview?.repeats(detail) != true,
           steps.isEmpty {
            Text(detail)
                .font(.parity(.control, scale: interfaceScale))
                .foregroundStyle(ParityTheme.text2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        if case let .command(command, _)? = request.preview {
            DesignRequestWell(text: command.text)
        } else if let preview = request.preview {
            PermissionRequestPreviewView(preview: preview, showsDescription: request.descriptionHeadline == nil)
        } else if let command = request.command {
            DesignRequestWell(text: command)
        }
        if steps.isEmpty, let context = request.codexContext { providerContext(context) }
        switch request.form {
        case .choices, .freeText:
            ConversationQuestionStepsView(steps: steps, input: $input, index: $questionIndex,
                                          isAnswerable: answersForm(responses), submit: submitForm) {
                ForEach(Array(responses.enumerated()), id: \.offset) { _, response in
                    let isAnswer = response.route == .structured
                    Button { send(response) } label: {
                        if isAnswer { DesignKeyLabel(L10n.string("Answer"), key: "↩") } else { Text(response.title) }
                    }
                    .designButton(isAnswer ? .primary : .secondary)
                    .disabled(request.route(for: response, input: input) == nil)
                }
            }
            .environment(\.designQuestionInHeader, true)
        case let .mcpForm(form):
            CodexMCPElicitationFormView(form: form, input: $input.fields, isAnswerable: answersForm(responses))
            answers(responses)
        case .planReview, nil:
            if isExplainingDenial { denialReason } else if responses.isEmpty {
                Text(request.unanswerableReason ?? L10n.string("This Codex request needs a structured response."))
                    .font(.parity(.caption, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text2)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                answers(responses)
            }
        }
    }

    private func answers(_ responses: [ConversationRequestResponse]) -> some View {
        DesignRequestAnswers(
            controls: ConversationRequestControls(responses),
            location: request.workingDirectory.map(Self.abbreviated),
            takesReason: actions.takesDenialReasons && request.isPlainProviderPermission && actions.answer != nil,
            isOffered: { request.route(for: $0, input: input) != nil },
            key: key(for:), send: send, explain: { isExplainingDenial = true })
    }

    private var denialReason: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s8) {
            TextField(designPrompt: L10n.string("Tell Claude why"), text: $input.reason, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.plain)
                .font(.parity(.control, scale: interfaceScale))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(ParityTheme.well, in: RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous))
                .accessibilityLabel(L10n.string("Tell Claude why"))
            HStack(spacing: ParitySpace.s8) {
                Spacer(minLength: 0)
                Button(L10n.string("Cancel")) { isExplainingDenial = false }
                    .designButton(.quiet)
                Button(L10n.string("Deny")) {
                    let reason = input.reason.trimmingCharacters(in: .whitespacesAndNewlines)
                    actions.respond(request.id, reason.isEmpty ? .decision(.deny) : .answer(.denial(reason: reason)))
                }
                .designButton(.primary)
            }
        }
    }

    @ViewBuilder
    private func providerContext(_ context: CodexRequestContextProjection) -> some View {
        let shown = context.fields.filter { $0.id != "cwd" && ($0.id != "command" || request.command == nil) }
        ForEach(context.messages, id: \.self) { message in
            Text(message)
                .font(.parity(.control, scale: interfaceScale))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        ForEach(shown) { field in
            VStack(alignment: .leading, spacing: ParitySpace.s4) {
                if let title = field.titleKey {
                    Text(L10n.string(title))
                        .font(.parity(.caption, scale: interfaceScale))
                        .foregroundStyle(ParityTheme.text2)
                }
                DesignRequestWell(text: field.text)
            }
        }
    }

    private func answersForm(_ responses: [ConversationRequestResponse]) -> Bool {
        responses.contains { $0.route == .structured }
    }

    private func submitForm() {
        guard let response = responses.first(where: { $0.route == .structured && $0.role == .primary })
            ?? responses.first(where: { $0.route == .structured }) else { return }
        send(response)
    }

    private func send(_ response: ConversationRequestResponse) {
        guard let route = request.route(for: response, input: input) else { return }
        actions.respond(request.id, route)
    }

    private func key(for response: ConversationRequestResponse) -> String? {
        guard actions.answersFromComposer, answeredByComposerKeys,
              let pending = NotificationApprovalProjection.pendingRequest(for: request) else { return nil }
        if response.route == pending.allowOnce {
            return ComposerApprovalKey.allow(sendShortcut).first.map(Self.keyText)
        }
        if response.route == pending.deny { return ComposerApprovalKey.deny.first.map(Self.keyText) }
        return nil
    }

    private static func keyText(_ shortcut: KeyboardShortcut) -> String {
        if shortcut.key == .escape, shortcut.modifiers.isEmpty { return "esc" }
        if shortcut.key == .return, shortcut.modifiers.isEmpty { return "↩" }
        return shortcut.displayText
    }

    static func abbreviated(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }
}
