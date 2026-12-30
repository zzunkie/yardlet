import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

final class WindowsCodexHistoryTests: XCTestCase {
    private func thread(in folder: String) throws -> CodexThreadSummary {
        let thread = JSONValue.object(["id": .string("thread"), "cwd": .string(folder), "updatedAt": .integer(1_700_000_000),
                                       "preview": .string("Find the lantern")])
        let page = CodexCapabilityProjector().searchPage(from: .object([
            "data": .array([.object(["thread": thread, "snippet": .string("the lantern")])])
        ]))
        return try XCTUnwrap(page.matches.first?.thread)
    }

    func testAConversationIsFoundInItsFolderHoweverItsPathIsWritten() throws {
        let folder = URL(fileURLWithPath: #"C:\Work\My App"#, isDirectory: true)
        for path in [#"C:\Work\My App"#, #"c:\work\my app"#, "C:/Work/My App/", #"C:\Work\My App\"#] {
            XCTAssertTrue(try thread(in: path).isIn(folder), path)
        }
        for path in [#"C:\Work\My App 2"#, #"C:\Work"#, #"D:\Work\My App"#] {
            XCTAssertFalse(try thread(in: path).isIn(folder), path)
        }
    }

    func testAThreadCarriesEachItemOnce() throws {
        let output = "line 1 of the build"
        let command = JSONValue.object([
            "id": .string("command"), "type": .string("commandExecution"), "command": .string("swift build"),
            "cwd": .string("/work"), "status": .string("completed"), "aggregatedOutput": .string(output), "exitCode": .integer(0)
        ])
        let turn = JSONValue.object(["id": .string("turn"), "status": .string("completed"), "items": .array([command])])
        let thread = try XCTUnwrap(CodexTaskDecoder().thread(from: .object([
            "id": .string("thread"), "path": .string("/rollout.jsonl"), "turns": .array([turn])
        ])))
        XCTAssertEqual(thread.raw, .object(["id": .string("thread"), "path": .string("/rollout.jsonl")]))
        XCTAssertEqual(thread.turns.first?.raw, .object(["id": .string("turn"), "status": .string("completed")]))
        XCTAssertEqual(thread.turns.first?.items.first?.raw, command)

        let sent = try JSONEncoder().encode(CodexPresentationWire.thread(thread))
        XCTAssertEqual(String(decoding: sent, as: UTF8.self).components(separatedBy: output).count, 2)
        let received = try JSONDecoder().decode(HarnessProtocolCodexThread.self, from: sent)
        XCTAssertEqual(CodexYHPProjection.thread(received).turns.first?.items.first?.raw, command)
    }

    func testOnlyCodexIsSearched() {
        XCTAssertTrue(CodexHistorySearchProjection.searches(.codex))
        XCTAssertFalse(CodexHistorySearchProjection.searches(.claudeCode))
    }

    func testTheFirstTurnWithAMatchIsShown() {
        func turn(_ id: String, matches: Bool) -> ConversationTurn {
            let entry = TranscriptEntry(content: .plan(id))
            let item = ConversationItem(id: id, kind: .userMessage(text: id, images: []), phase: .completed, isHistoryMatch: matches,
                                        source: .transcript(entry))
            return ConversationTurn(id: id, status: .completed, timing: ConversationTurnTiming(), prompt: [item])
        }
        let turns = [turn("one", matches: false), turn("two", matches: true), turn("three", matches: true)]
        XCTAssertEqual(ConversationPresentation(harness: .codex, turns: turns).firstHistoryMatch, "two")
        XCTAssertNil(ConversationPresentation(harness: .codex, turns: [turns[0]]).firstHistoryMatch)
    }
}
