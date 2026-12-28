import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsAnswersAheadTests: XCTestCase {
    private func item(_ text: String, _ kind: ConversationItemKind) -> ConversationItem {
        ConversationItem(id: text, kind: kind, phase: .completed, source: .transcript(TranscriptEntry(content: .plan(text))))
    }

    private func turn(_ index: Int, isStreaming: Bool = false) -> ConversationTurn {
        ConversationTurn(id: "\(index)", status: .completed, timing: ConversationTurnTiming(),
                         work: [item("work \(index)", .commentary(text: "work \(index)", isStreaming: false))],
                         answers: [item("answer \(index)", .answer(text: "answer \(index)", isStreaming: isStreaming))])
    }

    func testTheAnswersThatAreDrawnAreReadLastOneFirst() {
        let presentation = ConversationPresentation(harness: .codex, turns: (1...12).map { turn($0) })
        XCTAssertEqual(presentation.latestAnswers, (3...12).reversed().map { "answer \($0)" })
    }

    func testAnAnswerBeingWrittenIsNotReadAhead() {
        let presentation = ConversationPresentation(harness: .codex, turns: [turn(1), turn(2, isStreaming: true)])
        XCTAssertEqual(presentation.latestAnswers, ["answer 1"])
    }
}
