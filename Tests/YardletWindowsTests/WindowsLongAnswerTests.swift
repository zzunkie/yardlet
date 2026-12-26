import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsLongAnswerTests: XCTestCase {
    private let limit = TranscriptRenderWindow.messageCharacterLimit
    private let ellipsis = TranscriptMarkdownBlock.paragraph("…")

    private func answer(_ text: String, dialect: TranscriptMarkdownDialect = .standard, isStreaming: Bool = false,
                        choices: ConversationDisclosureChoices = ConversationDisclosureChoices()) -> LongAnswer {
        var answer = LongAnswer(id: "answer", choices: choices, dialect: dialect)
        answer.read(text, isStreaming: isStreaming)
        return answer
    }

    private func letters(_ count: Int) -> String { String(repeating: "a", count: count) }

    private func paragraph(_ text: String) -> TranscriptMarkdownBlock { .paragraph(TranscriptInlineContent(stringLiteral: text)) }

    func testAnAnswerFoldsPastFiveThousandCharacters() {
        XCTAssertEqual(limit, 5_000)
        let short = answer(letters(limit))
        XCTAssertFalse(short.canFold)
        XCTAssertEqual(short.shown, [paragraph(letters(limit))])
        XCTAssertFalse(answer(letters(limit) + "\n\n").canFold)

        var long = answer(letters(limit + 1) + "\n\nThe end")
        XCTAssertTrue(long.isFolded)
        XCTAssertEqual(long.shown, [paragraph(letters(limit)), ellipsis])
        long.fold(false)
        XCTAssertTrue(long.canFold)
        XCTAssertFalse(long.isFolded)
        XCTAssertEqual(long.shown, [paragraph(letters(limit + 1)), paragraph("The end")])
        long.fold(true)
        XCTAssertTrue(long.isFolded)
    }

    func testAnAnswerFoldsPastEightyLines() {
        let text = (1...60).map { "Line \($0)" }.joined(separator: "\n\n")
        let long = answer(text)
        XCTAssertEqual(long.whole.count, 60)
        XCTAssertEqual(long.shown, (1...40).map { paragraph("Line \($0)") } + [ellipsis])

        let list = answer((1...90).map { "- Item \($0)" }.joined(separator: "\n"))
        guard case let .unorderedList(all, isLoose)? = list.whole.first else { return XCTFail("no list") }
        XCTAssertEqual(all.count, 90)
        XCTAssertEqual(list.shown, [.unorderedList(Array(all.prefix(80)), isLoose: isLoose), ellipsis])
    }

    func testACodeBlockIsNeverCut() {
        let code = "```swift\n" + (1...200).map { "let value\($0) = \($0)" }.joined(separator: "\n") + "\n```"
        let within = answer("Before\n\n" + code + "\n\nAfter")
        XCTAssertEqual(within.whole.count, 3)
        XCTAssertEqual(within.shown, within.whole.prefix(2) + [ellipsis])
        XCTAssertFalse(answer("Before\n\n" + code).canFold)

        let atTheFence = answer(letters(limit - 4) + "\n\n" + code + "\n\nAfter")
        XCTAssertEqual(atTheFence.whole.count, 3)
        XCTAssertEqual(atTheFence.shown, atTheFence.whole.prefix(2) + [ellipsis])
    }

    func testATableIsNeverCut() {
        let table = "| a | b |\n|---|---|\n" + (1...100).map { "| \($0) | x |" }.joined(separator: "\n")
        let within = answer("Before\n\n" + table + "\n\nAfter")
        XCTAssertEqual(within.whole.count, 3)
        XCTAssertEqual(within.shown, [paragraph("Before"), ellipsis])

        let first = answer(table + "\n\nAfter")
        XCTAssertEqual(first.whole.count, 2)
        XCTAssertEqual(first.shown, first.whole.prefix(1) + [ellipsis])

        let afterItsHeader = answer((1...39).map { "Line \($0)\n\n" }.joined() + "Table:\n" + table + "\n\nAfter")
        XCTAssertEqual(afterItsHeader.whole.count, 42)
        XCTAssertEqual(afterItsHeader.shown, afterItsHeader.whole.prefix(40) + [ellipsis])
        XCTAssertEqual(afterItsHeader.shown[39], paragraph("Table:"))
    }

    func testMarkupIsNeverCut() {
        for markup in ["https://example.com/a/long/address and more", "[a link](https://example.com/a) and more",
                       "**bold words here** and more", "`code words here` and more"] {
            let long = answer(String(repeating: "a ", count: limit / 2 - 5) + markup + "\n\nAfter")
            XCTAssertEqual(long.whole.count, 2, markup)
            XCTAssertEqual(long.shown, long.whole.prefix(1) + [ellipsis], markup)
        }
        let comment = "::code-comment{title=\"Check the end\" body=\"It can be empty.\" file=\"a.swift\" start=\"12\" end=\"12\"}"
        let long = answer(letters(limit - 10) + "\n\n" + comment + "\n\nAfter", dialect: .codex)
        XCTAssertEqual(long.whole.count, 3)
        XCTAssertEqual(long.shown, long.whole.prefix(1) + [ellipsis])
    }

    func testAnAnswerReadWhileItWasWrittenStaysOpen() {
        let choices = ConversationDisclosureChoices()
        let text = letters(limit + 1) + "\n\nThe end"
        let written = answer(text, isStreaming: true, choices: choices)
        XCTAssertFalse(written.canFold)
        XCTAssertEqual(written.shown, written.whole)
        var done = answer(text, choices: choices)
        XCTAssertTrue(done.canFold)
        XCTAssertFalse(done.isFolded)
        done.fold(true)
        XCTAssertTrue(answer(text, choices: choices).isFolded)

        let other = ConversationDisclosureChoices()
        _ = answer(letters(limit), isStreaming: true, choices: other)
        XCTAssertNil(other.choice("answer"))
    }

    func testAnOpenedAnswerIsRememberedInItsConversation() {
        let places = ConversationPlaces()
        places.answers(of: "one").record("answer", isOpen: true)
        places.forget("one")
        XCTAssertEqual(places.answers(of: "one").choice("answer"), true)
        XCTAssertNil(places.answers(of: "two").choice("answer"))
        XCTAssertNil(places.answers(of: nil).choice("answer"))
    }

    func testTheLogCountsContentsOutsideAQuietCheck() {
        XCTAssertEqual(QAEventLog.masked("안녕 Dana", tells: false), "(7 characters)")
        XCTAssertEqual(QAEventLog.masked("안녕 Dana", tells: true), "안녕 Dana")
    }

    func testTheLogGivesAnErrorsCodeInsteadOfItsPathOutsideAQuietCheck() {
        let missing = CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: "C:\\Users\\Dana\\plan.txt"])
        XCTAssertEqual(QAEventLog.masked(missing, tells: false), "NSCocoaErrorDomain 260")
        XCTAssertEqual(QAEventLog.masked(missing, tells: true), "\(missing)")
    }

    func testAMatchChosenAgainIsSoughtOnceBeforeTheOldPlace() {
        let places = ConversationPlaces()
        places.keep(.init(turnID: "turn", offset: 40), of: "one")
        XCTAssertFalse(places.takesSoughtMatch(of: "one"))
        places.seekMatch(in: "one")
        XCTAssertNil(places.place(of: "one"))
        XCTAssertFalse(places.takesSoughtMatch(of: "two"))
        XCTAssertTrue(places.takesSoughtMatch(of: "one"))
        XCTAssertFalse(places.takesSoughtMatch(of: "one"))
    }

    func testAMatchIsNewOnceInItsConversation() {
        let places = ConversationPlaces()
        let match = CodexHistorySearchSelection(query: "rail", snippet: nil, turnID: "turn")
        XCTAssertTrue(places.takesNewMatch(match, of: "one"))
        places.forget("one")
        XCTAssertFalse(places.takesNewMatch(match, of: "one"))
        XCTAssertTrue(places.takesNewMatch(match, of: "two"))
        XCTAssertTrue(places.takesNewMatch(.init(query: "rail", snippet: nil, turnID: "other"), of: "one"))
    }
}
