import SwiftUI

private struct AnswerCodexQuestionKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (String) -> Void)? = nil
}

private struct CodexQuestionIsAnswerableKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var answerCodexQuestion: (@MainActor @Sendable (String) -> Void)? {
        get { self[AnswerCodexQuestionKey.self] }
        set { self[AnswerCodexQuestionKey.self] = newValue }
    }

    var codexQuestionIsAnswerable: Bool {
        get { self[CodexQuestionIsAnswerableKey.self] }
        set { self[CodexQuestionIsAnswerableKey.self] = newValue }
    }
}

struct CodexQuestionCard: View {
    let questions: [CodexUserQuestion]

    @Environment(\.answerCodexQuestion) private var answerCodexQuestion
    @Environment(\.codexQuestionIsAnswerable) private var isLatest
    @State private var input = ConversationRequestFormInput()
    @State private var index = 0
    @State private var isSent = false
    @State private var didPreselect = false

    private var isAnswerable: Bool { isLatest && answerCodexQuestion != nil && !isSent }

    private var steps: [ConversationQuestionStep] {
        let allowsTyping = isAnswerable
        return questions.enumerated().map { $1.step(at: $0, allowsTyping: allowsTyping) }
    }

    var body: some View {
        if NewDesign.isOn { designBody } else { legacyBody }
    }

    private var designBody: some View {
        let steps = steps
        let current = ConversationQuestionStepper(steps: steps, index: index).current?.text
        let title = current.flatMap { $0.isEmpty ? nil : $0 }
            ?? L10n.string(questions.count > 1 ? "Questions" : "Question")
        return DesignRequestPanel(symbol: "questionmark.bubble", title: title, floats: false) {
            ConversationQuestionStepsView(steps: steps, input: $input, index: $index, isAnswerable: isAnswerable,
                                          submit: send) {
                Button { send() } label: { DesignKeyLabel(L10n.string("Send"), key: "↩") }
                    .designButton(.primary)
                    .disabled(!canSend)
                    .help(ConversationQuestionStepper(steps: steps, index: index).blocker(input) ?? "")
                    .accessibilityLabel(L10n.string("Send"))
            }
            .environment(\.designQuestionInHeader, true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .onAppear(perform: preselect)
        .onChange(of: isAnswerable) { _, _ in preselect() }
    }

    private var legacyBody: some View {
        let steps = steps
        return ConversationQuestionStepsView(steps: steps, input: $input, index: $index, isAnswerable: isAnswerable,
                                             submit: send) {
            Button(L10n.string("Send")) { send() }
                .parityPrimaryActionButton()
                .parityPointer()
                .disabled(!canSend)
                .help(ConversationQuestionStepper(steps: steps, index: index).blocker(input) ?? "")
                .accessibilityLabel(L10n.string("Send"))
        }
        .modifier(ConversationRequestSurface(header: AnyView(
            ConversationQuestionBand(title: L10n.string(questions.count > 1 ? "Questions" : "Question"),
                                     steps: steps, index: $index))))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .onAppear(perform: preselect)
        .onChange(of: isAnswerable) { _, _ in preselect() }
    }

    private var canSend: Bool {
        isAnswerable && steps.allSatisfy(input.isSettled)
    }

    private func preselect() {
        guard isAnswerable, !didPreselect else { return }
        didPreselect = true
        for step in steps where input.selections[step.id] == nil {
            if let label = step.recommendedOption ?? (step.options.count == 1 ? step.options[0].label : nil) {
                input.selections[step.id] = [label]
            }
        }
    }

    private func send() {
        guard canSend, let answerCodexQuestion else { return }
        let steps = steps
        let answers = zip(questions, steps).map { question, step in
            (question: question, answer: input.answer(for: step)?.values.first ?? "")
        }
        guard let reply = CodexUserQuestion.reply(answers) else { return }
        isSent = true
        answerCodexQuestion(reply)
    }
}
