import Foundation
import XCTest
@testable import NativeHarnessClient

final class SavedCodexTurnEndingTests: XCTestCase {
    private static let words = "Codex ended while it worked."

    private static func state(_ status: String, error: JSONValue = .null, answer: String? = nil,
                              thread: String = "thread", lastTurn: String = "turn-2") -> CodexTaskState {
        func turn(_ id: String, _ status: String, _ error: JSONValue, _ items: [JSONValue]) -> JSONValue {
            .object(["id": .string(id), "status": .string(status), "error": error, "items": .array(items)])
        }
        let request = JSONValue.object(["id": .string("user"), "type": .string("userMessage"), "content": .array([
            .object(["type": .string("text"), "text": .string("Run it again")])
        ])])
        let said = answer.map {
            JSONValue.object(["id": .string("answer"), "type": .string("agentMessage"), "text": .string($0)])
        }
        return CodexTaskState(thread: CodexTaskDecoder().thread(from: .object([
            "id": .string(thread),
            "turns": .array([turn("turn-1", "completed", .null, []),
                             turn(lastTurn, status, error, [request] + (said.map { [$0] } ?? []))])
        ])))
    }

    private static var failed: CodexTaskState {
        state("failed", error: .object(["message": .string(words)]), answer: "Half an answer")
    }

    private func ending(_ read: CodexTaskState, shown: CodexTaskState? = nil,
                        saved: [TranscriptEntry] = []) -> CodexTurnState? {
        var state = read
        SavedCodexTurnEnding.keep(in: &state, shown: shown?.thread, saved: saved)
        return state.thread?.turns.last
    }

    func testATurnItsProgramEndedKeepsItsReason() {
        let saved = CodexTranscriptSnapshotProjection.entries(from: Self.failed)
        let shown = ending(Self.state("interrupted"), shown: Self.failed)
        XCTAssertEqual(shown?.status, .failed)
        XCTAssertEqual(CodexTurnErrorPresentation(shown?.error)?.text, Self.words)
        let restarted = ending(Self.state("interrupted"), saved: saved)
        XCTAssertEqual(restarted?.status, .failed)
        XCTAssertEqual(CodexTurnErrorPresentation(restarted?.error)?.text, Self.words)
    }

    func testOnlyTheSameCutTurnGetsTheReason() {
        let saved = CodexTranscriptSnapshotProjection.entries(from: Self.failed)
        let newer = ending(Self.state("interrupted", lastTurn: "turn-3"), shown: Self.failed, saved: saved)
        XCTAssertEqual(newer?.status, .interrupted)
        let elsewhere = ending(Self.state("interrupted", thread: "other"), shown: Self.failed, saved: saved)
        XCTAssertEqual(elsewhere?.status, .interrupted)
        let finished = ending(Self.state("completed"), shown: Self.failed, saved: saved)
        XCTAssertEqual(finished?.status, .completed)
        XCTAssertNil(CodexTurnErrorPresentation(ending(Self.state("interrupted"), shown: Self.state("interrupted"))?.error))
        let own = ending(Self.state("interrupted", error: .object(["message": .string("Its own")])), shown: Self.failed)
        XCTAssertEqual(CodexTurnErrorPresentation(own?.error)?.text, "Its own")
    }

    func testTheReasonStaysWhenTheConversationGoesOn() {
        func goneOn(_ status: String, _ error: JSONValue = .null) -> CodexTaskState {
            var state = Self.state(status, error: error)
            let next = Self.state("completed", lastTurn: "turn-3").thread?.turns.last
            if let next { state.thread?.turns.append(next) }
            return state
        }
        let kept = goneOn("failed", .object(["message": .string(Self.words)]))
        for (shown, saved) in [(kept.thread, []), (nil, CodexTranscriptSnapshotProjection.entries(from: kept))] {
            var state = goneOn("interrupted")
            SavedCodexTurnEnding.keep(in: &state, shown: shown, saved: saved)
            XCTAssertEqual(state.thread?.turns.map(\.status), [.completed, .failed, .completed])
            XCTAssertEqual(CodexTurnErrorPresentation(state.thread?.turns[1].error)?.text, Self.words)
        }
        var stopped = goneOn("interrupted")
        SavedCodexTurnEnding.keep(in: &stopped, shown: goneOn("interrupted").thread,
                                  saved: CodexTranscriptSnapshotProjection.entries(from: kept))
        XCTAssertEqual(stopped.thread?.turns[1].status, .interrupted, "what is shown is newer than what is saved")
    }

    func testTheReasonIsSavedWithTheConversation() {
        let errors = CodexTranscriptSnapshotProjection.entries(from: Self.failed).compactMap { entry -> String? in
            guard case let .error(message, _, _) = entry.content else { return nil }
            return message
        }
        XCTAssertEqual(errors, [Self.words])
        XCTAssertFalse(CodexTranscriptSnapshotProjection.entries(from: Self.state("failed")).contains { entry in
            if case .error = entry.content { true } else { false }
        })
    }

    func testAHalfWrittenAnswerComesBackToTheCutTurn() {
        var timeline = CodexPersistedTimeline()
        let cards = timeline.items(from: Self.failed)
        XCTAssertEqual(cards.map(\.turnID), ["turn-2"])
        let entries = timeline.supplementEntries(for: Self.state("interrupted"), saved: cards)
        XCTAssertEqual(entries.map(\.item.id), ["answer"])
        XCTAssertEqual(entries.map(\.turnID), ["turn-2"])
    }
}
