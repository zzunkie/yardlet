import Foundation
import Observation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsKeptTypingTests: XCTestCase {
    @Observable
    final class Request {
        var isOpen = true
    }

    func testAnswersStayWithTheirQuestionsWhenOthersComeOrGo() {
        var input = ConversationRequestFormInput()
        input.selections = ["a": ["Yes"], "b": ["No"]]
        input.text = ["b": "half a"]
        input.skipped = ["a"]
        let draft = OpenAnswers.Draft(input: input, index: 1, customChosen: ["b"], asked: ["a", "b"])
        var start = ConversationRequestFormInput()
        start.selections = ["b": ["Later"], "c": ["First"]]

        let joined = draft.carried(to: ["a", "b", "c"], from: start)
        XCTAssertEqual(joined?.index, 1)
        XCTAssertEqual(joined?.input.selections, ["a": ["Yes"], "b": ["No"], "c": ["First"]])
        XCTAssertEqual(joined?.input.text, ["b": "half a"])
        XCTAssertEqual(joined?.input.skipped, ["a"])
        XCTAssertEqual(joined?.customChosen, ["b"])

        let left = draft.carried(to: ["b", "c"], from: start)
        XCTAssertEqual(left?.index, 0)
        XCTAssertEqual(left?.input.selections, ["b": ["No"], "c": ["First"]])
        XCTAssertEqual(left?.input.skipped, [])
        XCTAssertEqual(draft.carried(to: ["a"], from: start)?.index, 0)
        XCTAssertNil(draft.carried(to: ["c"], from: start))

        let answers = OpenAnswers()
        answers.keep(["turn\na,b": draft], of: "one") { true }
        XCTAssertNil(answers.take(of: "one") { $1.asked.contains("c") })
        XCTAssertEqual(answers.take(of: "one") { $0.hasPrefix("turn") && $1.asked.contains("b") }, draft)
        XCTAssertFalse(answers.holds("one"))
    }

    private func draft(_ words: String) -> OpenAnswers.Draft {
        .init(input: ConversationRequestFormInput(text: ["q": words]), index: 1, customChosen: [])
    }

    func testAnAnswerComesBackOnce() {
        let answers = OpenAnswers()
        answers.keep(["a": draft("답"), "b": draft("다른 답")], of: "task") { true }
        XCTAssertNil(answers.take("a", of: "other"))
        XCTAssertEqual(answers.take("a", of: "task"), draft("답"))
        XCTAssertNil(answers.take("a", of: "task"))
        answers.retain(of: "other") { _ in false }
        XCTAssertTrue(answers.holds("task"))
        answers.retain(of: "task") { $0 == "c" }
        XCTAssertFalse(answers.holds("task"))
    }

    func testAnAnswerIsDroppedWhenItsRequestCloses() async throws {
        let answers = OpenAnswers(), request = Request()
        answers.keep(["a": draft("비밀")], of: "task") { request.isOpen }
        XCTAssertTrue(answers.holds("task"))
        request.isOpen = false
        for _ in 0..<200 where answers.holds("task") { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(answers.holds("task"))
        answers.keep(["a": draft("늦은 답")], of: "task") { request.isOpen }
        XCTAssertFalse(answers.holds("task"))
    }

    func testOnlyWhatAPersonChangedCountsAsWritten() {
        var schedule = ScheduleDraft(now: Date(timeIntervalSince1970: 1_800_000_000), calendar: Calendar(identifier: .gregorian))
        let start = schedule
        schedule.harness = .codex
        schedule.accountID = "account"
        XCTAssertFalse(schedule.isWritten(over: start))
        schedule.prompt = "매일 정리"
        XCTAssertTrue(schedule.isWritten(over: start))

        var card = VaultCardDraft(nil)
        let empty = card
        XCTAssertFalse(card.isWritten(over: empty))
        card.nickname = "생활비"
        XCTAssertTrue(card.isWritten(over: empty))

        var item = VaultItemDraft(nil, sites: ["example.com"], username: "a")
        let filled = item
        XCTAssertFalse(item.isWritten(over: filled))
        item.password = "x"
        XCTAssertTrue(item.isWritten(over: filled))
    }
}
