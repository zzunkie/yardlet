import Foundation

struct ConversationQuestionStep: Identifiable, Equatable, Sendable {
    let id: String
    let header: String?
    let text: String?
    let options: [PermissionQuestionOption]
    let allowsMultipleSelections: Bool
    let allowsCustomAnswer: Bool
    let canSkip: Bool
    let isSecret: Bool
    var hint: String? = nil
    var recommendedOption: String? = nil

    var isFreeTextOnly: Bool { options.isEmpty }

    var showsPreviews: Bool {
        !allowsMultipleSelections && options.contains { $0.preview != nil }
    }

    func preview(for answer: ConversationQuestionAnswer?) -> String? {
        guard showsPreviews, let picked = answer?.options.first else { return nil }
        return options.first { $0.label == picked }?.preview
    }
}

extension ConversationRequestForm {
    var questionSteps: [ConversationQuestionStep] {
        switch self {
        case let .choices(questions):
            questions.map(ConversationQuestionStep.init)
        case let .freeText(questions):
            questions.map(ConversationQuestionStep.init)
        case .planReview, .mcpForm:
            []
        }
    }
}

extension ConversationQuestionStep {
    init(_ question: PermissionQuestion) {
        self.init(
            id: question.question, header: question.header, text: question.question, options: question.options,
            allowsMultipleSelections: question.allowsMultipleSelections,
            allowsCustomAnswer: question.allowsCustomAnswer, canSkip: !question.requiresAnswer, isSecret: false
        )
    }

    init(_ question: ConversationRequestQuestion) {
        self.init(
            id: question.id, header: question.header, text: question.text, options: question.options,
            allowsMultipleSelections: false,
            allowsCustomAnswer: question.options.isEmpty || question.allowsCustomAnswer, canSkip: true,
            isSecret: question.isSecret
        )
    }

    init(_ question: CodexAsyncQuestion) {
        self.init(
            id: question.itemID, header: nil, text: question.title,
            options: question.options.map { PermissionQuestionOption(label: $0) },
            allowsMultipleSelections: false, allowsCustomAnswer: true, canSkip: true, isSecret: false
        )
    }
}

extension ConversationRequestFormInput {
    func answer(for step: ConversationQuestionStep) -> ConversationQuestionAnswer? {
        let picked = step.options.map(\.label).filter { selections[step.id]?.contains($0) == true }
        let words = (text[step.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let custom = step.allowsCustomAnswer && !words.isEmpty && (step.allowsMultipleSelections || picked.isEmpty)
            ? words : nil
        guard !picked.isEmpty || custom != nil else { return nil }
        return ConversationQuestionAnswer(options: step.allowsMultipleSelections ? picked : Array(picked.prefix(1)),
                                          custom: custom)
    }

    func isSettled(_ step: ConversationQuestionStep) -> Bool {
        answer(for: step) != nil || (step.canSkip && skipped.contains(step.id))
    }

    func isCustomAnswerChosen(for step: ConversationQuestionStep) -> Bool {
        answer(for: step)?.custom != nil
    }

    func carried(from asked: [String], to ids: [String], start: ConversationRequestFormInput) -> ConversationRequestFormInput? {
        let kept = Set(asked).intersection(ids)
        guard !kept.isEmpty else { return nil }
        var next = start
        for id in kept {
            next.selections[id] = selections[id]
            next.text[id] = text[id]
        }
        next.skipped.formUnion(skipped.intersection(kept))
        return next
    }

    mutating func preselect(_ steps: [ConversationQuestionStep]) {
        for step in steps where !step.allowsMultipleSelections && selections[step.id] == nil
            && (text[step.id] ?? "").isEmpty && !skipped.contains(step.id) {
            if let first = step.options.first { selections[step.id] = [first.label] }
        }
    }

    mutating func toggle(_ label: String, for step: ConversationQuestionStep) {
        var picked = selections[step.id] ?? []
        if step.allowsMultipleSelections {
            if picked.contains(label) { picked.remove(label) } else { picked.insert(label) }
        } else {
            picked = [label]
        }
        selections[step.id] = picked
        skipped.remove(step.id)
    }

    mutating func setCustomAnswer(_ words: String, for step: ConversationQuestionStep) {
        text[step.id] = words
        guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if !step.allowsMultipleSelections { selections[step.id] = [] }
        skipped.remove(step.id)
    }

    mutating func chooseCustomAnswer(for step: ConversationQuestionStep) {
        guard !step.allowsMultipleSelections else { return }
        selections[step.id] = []
    }

    mutating func skip(_ step: ConversationQuestionStep) {
        guard step.canSkip else { return }
        selections[step.id] = []
        text[step.id] = ""
        skipped.insert(step.id)
    }

    func answers(for steps: [ConversationQuestionStep]) -> [String: ConversationQuestionAnswer] {
        var answers: [String: ConversationQuestionAnswer] = [:]
        for step in steps { if let answer = answer(for: step) { answers[step.id] = answer } }
        return answers
    }
}

struct ConversationQuestionStepper: Equatable, Sendable {
    let steps: [ConversationQuestionStep]
    private(set) var index: Int = 0

    init(steps: [ConversationQuestionStep], index: Int = 0) {
        self.steps = steps
        self.index = steps.isEmpty ? 0 : min(max(index, 0), steps.count - 1)
    }

    var current: ConversationQuestionStep? { steps.indices.contains(index) ? steps[index] : nil }
    var isLast: Bool { index >= steps.count - 1 }
    var hasPrevious: Bool { index > 0 }
    var isStepped: Bool { steps.count > 1 }

    mutating func move(to index: Int) {
        guard !steps.isEmpty else { return }
        self.index = min(max(index, 0), steps.count - 1)
    }

    func firstUnsettled(_ input: ConversationRequestFormInput) -> Int? {
        steps.firstIndex { !input.isSettled($0) }
    }

    func blocker(_ input: ConversationRequestFormInput) -> String? {
        guard let current else { return nil }
        if !input.isSettled(current) {
            return current.canSkip ? L10n.string("Choose an option or skip this question")
                : L10n.string("Choose an option")
        }
        if isLast, let waiting = firstUnsettled(input) {
            return L10n.format("Question %lld is unanswered", Int64(waiting + 1))
        }
        return nil
    }
}
