import XCTest
@testable import NativeHarnessClient

final class WindowsWrittenQuestionsTests: XCTestCase {
    private let who = CodexUserQuestion(heading: "Who tries it first?",
                                        options: [.init(label: "Us", detail: "Fast"), .init(label: "Them", detail: nil)],
                                        recommendedIndex: 1)
    private let when = CodexUserQuestion(heading: "When?", hint: "A week is enough.")

    func testATagThatIsNotFinishedIsThePersonsOwnText() {
        let text = "<yardlet-context source=\"x\"</yardlet-context>"
        XCTAssertNil(YardletContextEnvelope.parse(text))
        XCTAssertEqual(YardletContextEnvelope.personText(text), text)
    }

    func testTheRecommendedOrOnlyOptionOfAWrittenQuestionStartsChosen() {
        let steps = CodexQuestions.written([who, when]).steps
        let input = CodexQuestions.written([who, when]).startingInput
        XCTAssertEqual(input.answer(for: steps[0])?.values, ["Them"])
        XCTAssertNil(input.answer(for: steps[1]))
        XCTAssertFalse(steps.allSatisfy(input.isSettled))

        let open = CodexUserQuestion(heading: "Which?", options: who.options)
        XCTAssertNil(CodexQuestions.written([open]).startingInput.answer(for: open.step(at: 0)))
        let only = CodexUserQuestion(heading: "Implement this plan?", options: [.init(label: "Yes", detail: nil)])
        XCTAssertEqual(CodexQuestions.written([only]).startingInput.answer(for: only.step(at: 0))?.values, ["Yes"])
    }

    func testTheAnswersOfWrittenQuestionsAreOneMessage() {
        let questions = CodexQuestions.written([who, when])
        var input = questions.startingInput
        input.setCustomAnswer(" Next week ", for: questions.steps[1])
        XCTAssertTrue(questions.steps.allSatisfy(input.isSettled))
        XCTAssertEqual(questions.reply(input), "Who tries it first?\nThem\n\nWhen?\nNext week")

        let one = CodexQuestions.written([when])
        var words = one.startingInput
        words.setCustomAnswer("Tomorrow", for: one.steps[0])
        XCTAssertEqual(one.reply(words), "Tomorrow")
        XCTAssertNil(one.reply(one.startingInput))
    }

    @MainActor
    func testAWrittenQuestionIsNeverSkipped() {
        XCTAssertFalse(CodexQuestions.written([who]).areSkipped)
        XCTAssertFalse(CodexQuestions.written([who, when]).steps.contains(where: \.canSkip))
        XCTAssertEqual(CodexQuestions.written([who]).title, L10n.string("Question"))
        XCTAssertEqual(CodexQuestions.written([who, when]).title, L10n.string("Questions"))
    }
}
