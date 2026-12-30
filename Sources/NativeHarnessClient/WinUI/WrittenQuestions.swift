import WinUI

enum CodexQuestions: Equatable {
    case asked([CodexAsyncQuestion])
    case written([CodexUserQuestion])

    var steps: [ConversationQuestionStep] {
        switch self {
        case let .asked(questions): questions.map(ConversationQuestionStep.init)
        case let .written(questions): questions.enumerated().map { $1.step(at: $0) }
        }
    }

    var askedIDs: [String] {
        if case let .asked(questions) = self { questions.map(\.itemID) } else { [] }
    }

    var title: String {
        if case let .written(questions) = self, questions.count == 1 { return L10n.string("Question") }
        return L10n.string("Questions")
    }

    var startingInput: ConversationRequestFormInput {
        var input = ConversationRequestFormInput()
        switch self {
        case .asked:
            input.preselect(steps)
        case .written:
            for step in steps {
                if let label = step.recommendedOption ?? (step.options.count == 1 ? step.options[0].label : nil) {
                    input.selections[step.id] = [label]
                }
            }
        }
        return input
    }

    @MainActor
    var areSkipped: Bool {
        if case let .asked(questions) = self { CodexQuestionSkips.shared.unskipped(questions).isEmpty } else { false }
    }

    @MainActor
    func skip() {
        if case let .asked(questions) = self { CodexQuestionSkips.shared.skip(questions) }
    }

    func reply(_ input: ConversationRequestFormInput) -> String? {
        switch self {
        case let .asked(questions):
            CodexAsyncQuestionReply.message(questions.compactMap { question in
                guard let value = input.answer(for: ConversationQuestionStep(question))?.values.first else { return nil }
                return CodexAsyncQuestionReply.Answer(questionItemID: question.itemID, question: question.title, answer: value)
            })
        case let .written(questions):
            CodexUserQuestion.reply(zip(questions, steps).map { question, step in
                (question: question, answer: input.answer(for: step)?.values.first ?? "")
            })
        }
    }
}

@MainActor
final class WrittenQuestions {
    struct Asking {
        let card: @MainActor ([CodexUserQuestion], [Int]) -> CodexQuestionCard
        let answer: @MainActor (String) -> Void
    }

    @MainActor
    private final class Place {
        let questions: [CodexUserQuestion]
        let panel = StackPanel()
        private let path: [Int]
        private(set) var card: CodexQuestionCard?
        private var showsCard: Bool?

        init(_ questions: [CodexUserQuestion], at path: [Int], card: CodexQuestionCard?) {
            self.questions = questions
            self.path = path
            self.card = card
        }

        func show(_ asking: Asking?) {
            if let asking {
                let card = card ?? asking.card(questions, path)
                card.update(questions: .written(questions), answers: nil, onAnswer: asking.answer)
                self.card = card
            } else if let card, card.isSent || card.openAnswer != nil {
                card.update(questions: .written(questions), answers: nil, onAnswer: nil)
            } else {
                card = nil
            }
            guard showsCard != (card != nil) else { return }
            showsCard = card != nil
            panel.children.clear()
            panel.children.append(card?.claimed(by: panel) ?? CodexAnswerCards.questions(questions))
        }
    }

    private var places: [[Int]: Place] = [:]
    var asking: Asking? {
        didSet { for place in places.values { place.show(asking) } }
    }

    var holdsKeyboard: Bool { places.values.contains { $0.card?.holdsKeyboard == true } }

    func view(_ questions: [CodexUserQuestion], at path: [Int]) -> FrameworkElement {
        let old = places[path]
        let place = Place(questions, at: path, card: old?.questions == questions ? old?.card : nil)
        places[path] = place
        place.show(asking)
        return place.panel
    }
}
