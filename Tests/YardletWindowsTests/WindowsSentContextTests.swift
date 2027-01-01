import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsSentContextTests: XCTestCase {
    private func envelope(_ source: String, _ body: String) -> String {
        YardletContextEnvelope(source: source, sections: [.init(id: "part", title: "Part", body: body)]).text
    }

    private func codexMessage(_ texts: [String]) -> CodexUserMessageItem {
        CodexUserMessageItem(content: texts.map { .object(["type": .string("text"), "text": .string($0)]) }, clientID: nil)
    }

    func testEveryAttachedRecordStaysOutOfTheShownMessage() throws {
        for source in [HarnessSwitchContext.source, HarnessSwitchContext.deltaSource, BotCallText.contextSource,
                       FileRewindCenter.contextSource] {
            let record = envelope(source, "Earlier work")
            XCTAssertEqual(codexMessage([record, "Finish it"]).sentContent.text, "Finish it", source)
            XCTAssertEqual(codexMessage([record + "\n\nFinish it"]).sentContent.text, "Finish it", source)
            XCTAssertEqual(codexMessage([record, "Finish it"]).displayText, "Finish it", source)
            let shown = TranscriptConversationProjection.presentation(
                from: [TranscriptEntry(content: .user(text: record + "\nFinish it")),
                       TranscriptEntry(content: .assistant(text: "Done.", isStreaming: false))],
                harness: .claudeCode, status: .ready, latestTurnIsComplete: true)
            XCTAssertEqual(try XCTUnwrap(shown.turns.first?.prompt.first).sentText, "Finish it", source)
        }
    }

    func testTwoRecordsOneAfterTheOtherAreBothTakenOff() throws {
        let both = envelope(HarnessSwitchContext.source, "The task so far") + "\n"
            + envelope(FileRewindCenter.contextSource, "Reverted: a.txt.") + "\n\nFinish it"
        let sent = try XCTUnwrap(SentContext.split(both))
        XCTAssertEqual(sent.words, "Finish it")
        XCTAssertTrue(sent.context.contains("The task so far") && sent.context.contains("Reverted: a.txt."))
        XCTAssertEqual(SentContext.split(sent.context + "\n\nFinish it")?.context, sent.context)
    }

    func testWordsThatOnlyLookLikeARecordStay() {
        for text in ["<yardlet-context> is a tag", "See this:\n" + envelope(HarnessSwitchContext.source, "x"),
                     envelope("somewhere-else", "x") + "\n\nFinish it"] {
            XCTAssertNil(SentContext.split(text), text)
            XCTAssertEqual(SentContext.words(in: text), text)
        }
    }

    func testAnEditedMessageLeavesTheRecordAsideAndTakesItAlongAgain() throws {
        let record = envelope(HarnessSwitchContext.source, "The task so far")
        let picture = CodexUserInput.localImage(URL(filePath: "C:/work/plan.png"), detail: .auto)
        for inputs in [[CodexUserInput.text(record), .text("Finish it"), picture], [.text(record + "\n\nFinish it"), picture]] {
            let (draft, context) = CodexComposerDraft(inputs: inputs).takingOffSentContext
            XCTAssertEqual(draft.inputs, [.text("Finish it"), picture])
            XCTAssertEqual(context, record)
            let again = CodexComposerDraft(inputs: [.text("Finish all of it"), picture]).sending(context: context)
            XCTAssertEqual(again.inputs, [.text(record), .text("Finish all of it"), picture])
            XCTAssertEqual(SentContext.words(in: again.text), "Finish all of it")
        }
        let plain = CodexComposerDraft(inputs: [.text("Finish it"), picture])
        XCTAssertEqual(plain.takingOffSentContext.draft, plain)
        XCTAssertNil(plain.takingOffSentContext.context)
        XCTAssertEqual(plain.sending(context: nil), plain)
    }

    private func codexState(_ texts: [String]) -> CodexTaskState {
        let content = texts.map { JSONValue.object(["type": .string("text"), "text": .string($0)]) }
        let asked = JSONValue.object(["id": .string("asked"), "type": .string("userMessage"), "content": .array(content)])
        let turn = JSONValue.object(["id": .string("turn"), "status": .string("completed"), "items": .array([asked])])
        return CodexTaskState(thread: CodexTaskDecoder().thread(from: .object([
            "id": .string("thread"), "turns": .array([turn])
        ])))
    }

    func testTheRequestOfferedForEditingHoldsOnlyTheWords() throws {
        let state = codexState([envelope(HarnessSwitchContext.source, "The task so far"), "Finish it"])
        let shown = CodexConversationProjection.presentation(state, workspaceURL: URL(filePath: "C:/work"), historySelection: nil)
        XCTAssertEqual(try XCTUnwrap(shown.turns.first).actions.editDraft, CodexComposerDraft("Finish it"))
        let only = codexState(["Finish it"])
        XCTAssertEqual(only.thread?.turns.first?.userInputDraft, CodexComposerDraft("Finish it"))
    }

    func testASearchDoesNotFindWhatOnlyTheRecordSays() {
        let state = codexState([envelope(HarnessSwitchContext.source, "Zebra crossing"), "Finish it"])
        XCTAssertFalse(CodexHistorySearchProjection.contains(in: state, query: "zebra"))
        XCTAssertTrue(CodexHistorySearchProjection.contains(in: state, query: "finish"))
    }
}
