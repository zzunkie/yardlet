import SwiftUI

struct CodexPlanCard: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let plan: CodexPlanState

    init(plan: CodexPlanState) {
        self.plan = plan
    }

    init(plan: ConversationPlan) {
        self.plan = CodexPlanState(explanation: plan.explanation, steps: plan.steps.map { step in
            let status: CodexPlanStepStatus = switch step.status {
            case .pending: .pending
            case .inProgress: .inProgress
            case .completed: .completed
            case let .unknown(value): .unknown(value)
            }
            return CodexPlanStep(id: step.id, text: step.text, status: status)
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(L10n.string("Plan"), systemImage: "list.bullet.rectangle")
                .font(.system(size: 11 * interfaceScale, weight: .semibold))
                .foregroundStyle(.secondaryText)
            if let explanation = plan.explanation, !explanation.isEmpty {
                Text(explanation)
                    .font(.system(size: 12 * interfaceScale))
                    .foregroundStyle(.secondaryText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(plan.steps) { step in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: planSymbol(step.status))
                        .font(.system(size: 11 * interfaceScale, weight: .semibold))
                        .foregroundStyle(planTint(step.status))
                        .frame(width: 14)
                        .centeredOnCapHeight(ofTextSize: 12 * interfaceScale)
                    Text(step.text)
                        .font(.system(size: 12 * interfaceScale))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.elevated, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(ParityTheme.separator) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Plan"))
        .accessibilityValue(
            plan.steps.map { step in
                switch step.status {
                case .completed: L10n.string("Completed")
                case .inProgress: L10n.string("In progress")
                case .pending, .unknown: L10n.string("Pending")
                }
            }
            .joined(separator: ", ")
        )
    }

    private func planSymbol(_ status: CodexPlanStepStatus) -> String {
        switch status {
        case .pending, .unknown: "circle"
        case .inProgress: "circle.dotted"
        case .completed: "checkmark.circle.fill"
        }
    }

    private func planTint(_ status: CodexPlanStepStatus) -> Color {
        switch status {
        case .pending, .unknown: ParityTheme.text2.opacity(0.55)
        case .inProgress: ParityTheme.accent
        case .completed: .successTint
        }
    }
}

struct CodexProposedPlanCard: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let text: String
    let isWriting: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Label(
                    isWriting ? L10n.string("Writing plan") : L10n.string("Plan"),
                    systemImage: "list.bullet.clipboard"
                )
                .font(.system(size: 11.5 * interfaceScale, weight: .semibold))
                .foregroundStyle(.secondaryText)
                if isWriting {
                    ProgressView().controlSize(.mini)
                }
                Spacer(minLength: 0)
                if !isWriting {
                    TranscriptCopyButton(title: L10n.string("Copy plan")) { text }
                }
            }
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                TranscriptMarkdownText(text: text, characterLimit: 5_000)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.elevated, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(ParityTheme.separator) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isWriting ? L10n.string("Writing plan") : L10n.string("Plan"))
    }
}

struct CodexQuestionOptions: View {
    let questions: [CodexAsyncQuestion]
    var answers: [String: ConversationQuestionAnswer]? = nil
    var onAnswer: ((String) -> Void)? = nil

    @State private var input: ConversationRequestFormInput
    @State private var index = 0
    @State private var sent: ConversationRequestFormInput?
    @State private var sentReply: String?

    init(questions: [CodexAsyncQuestion], answers: [String: ConversationQuestionAnswer]? = nil,
         onAnswer: ((String) -> Void)? = nil, input: ConversationRequestFormInput = .init()) {
        self.questions = questions
        self.answers = answers
        self.onAnswer = onAnswer
        var start = input
        start.preselect(questions.map(ConversationQuestionStep.init))
        _input = State(initialValue: start)
    }

    private var steps: [ConversationQuestionStep] { questions.map(ConversationQuestionStep.init) }

    var body: some View {
        let steps = steps
        Group {
            if answers == nil, CodexQuestionSkips.shared.unskipped(questions).isEmpty {
                EmptyView()
            } else if let answered = answers ?? sent.map({ $0.answers(for: steps) }) {
                ConversationAnsweredBlock {
                    ConversationOutcomeLabel(symbol: "checkmark.circle", state: L10n.string("Answered"),
                                             title: L10n.string("Questions"))
                } content: {
                    ConversationQuestionSummary(steps: steps, answers: answered)
                }
            } else {
                ConversationQuestionStepsView(
                    steps: steps, input: $input, index: $index, isAnswerable: onAnswer != nil,
                    submit: send
                ) {
                    Button(L10n.string("Send")) { send() }
                        .parityPrimaryActionButton()
                        .parityPointer()
                        .disabled(!canSend)
                        .help(ConversationQuestionStepper(steps: steps, index: index).blocker(input) ?? "")
                        .accessibilityLabel(L10n.string("Send"))
                }
                .modifier(ConversationRequestSurface(header: AnyView(
                    ConversationQuestionBand(title: L10n.string("Questions"), steps: steps, index: $index))))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .onChange(of: isUnsent) {
            if isUnsent { (sent, sentReply) = (nil, nil) }
        }
        .onChange(of: questions.map(\.itemID)) { asked, ids in follow(from: asked, to: ids) }
    }

    private func follow(from asked: [String], to ids: [String]) {
        var start = ConversationRequestFormInput()
        start.preselect(steps)
        let next = sent == nil ? input.carried(from: asked, to: ids, start: start) : nil
        let shown = asked.indices.contains(index) ? ids.firstIndex(of: asked[index]) : nil
        index = next == nil ? 0 : shown ?? min(index, max(ids.count - 1, 0))
        input = next ?? start
        (sent, sentReply) = (nil, nil)
    }

    private var isUnsent: Bool { sentReply.map(CodexUnsentReplies.shared.replies.contains) == true }

    private var canSend: Bool {
        onAnswer != nil && steps.allSatisfy(input.isSettled)
    }

    private func send() {
        guard canSend, let onAnswer else { return }
        if let reply = Self.reply(questions, input: input) {
            CodexUnsentReplies.shared.remove(reply)
            (sent, sentReply) = (input, reply)
            onAnswer(reply)
        } else {
            CodexQuestionSkips.shared.skip(questions)
        }
    }

    static func reply(_ questions: [CodexAsyncQuestion], input: ConversationRequestFormInput) -> String? {
        CodexAsyncQuestionReply.message(questions.compactMap { question in
            guard let value = input.answer(for: ConversationQuestionStep(question))?.values.first else { return nil }
            return CodexAsyncQuestionReply.Answer(questionItemID: question.itemID, question: question.title, answer: value)
        })
    }
}

struct CodexImplementPlanPrompt: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.answerCodexQuestion) private var sendMessage
    let onImplement: () -> Void

    var body: some View {
        if NewDesign.isOn {
            DesignPlanCard(plan: nil, floats: false, onProceed: { _ in onImplement() },
                           onRequestChanges: sendMessage.map { send in { send($0) } })
        } else {
            prompt
        }
    }

    private var prompt: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s8) {
            Text(L10n.string("Implement this plan?"))
                .font(.parity(.control, weight: .medium, scale: interfaceScale))
            Button(L10n.string("Yes, implement this plan"), action: onImplement)
                .parityProminentButton()
                .parityPointer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}
