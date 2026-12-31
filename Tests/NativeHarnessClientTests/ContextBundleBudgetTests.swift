import Foundation
import XCTest
@testable import NativeHarnessClient

final class ContextBundleBudgetTests: XCTestCase {
    private let taskID = UUID()
    private let baseDate = Date(timeIntervalSince1970: 1_800_200_000)

    private struct Turn {
        let person: String
        let agent: String?
    }

    private func items(_ turns: [Turn], extra: (Int64) -> [ConversationArchiveRecordInput] = { _ in [] }) -> [ConversationArchiveItem] {
        var result: [ConversationArchiveItem] = []
        var sequence: Int64 = 0
        func append(_ kind: ConversationArchiveItemKind, key: String, payload: ConversationArchivePayload) {
            sequence += 1
            result.append(ConversationArchiveItem(
                sequence: sequence,
                taskID: taskID,
                itemKey: key,
                version: 1,
                orderKey: Double(sequence),
                position: Int(sequence - 1),
                kind: kind,
                timestamp: baseDate.addingTimeInterval(Double(sequence)),
                isFinal: true,
                payload: payload
            ))
        }
        for (index, turn) in turns.enumerated() {
            append(.userMessage, key: "p-\(index + 1)", payload: ConversationArchivePayload(text: turn.person))
            for record in extra(Int64(index + 1)) {
                append(record.kind, key: record.itemKey, payload: record.payload)
            }
            if let agent = turn.agent {
                append(.assistantMessage, key: "a-\(index + 1)", payload: ConversationArchivePayload(text: agent))
            }
        }
        return result
    }

    private func person(_ number: Int, padding: Int) -> String {
        String(format: "PERSON-%04d: ", number) + String(repeating: "keep this rule ", count: padding)
    }

    private func agent(_ number: Int, padding: Int) -> String {
        String(format: "AGENT-%04d: ", number) + String(repeating: "checked the module ", count: padding)
    }

    private let lastAgentReply = "LAST-HEAD-MARKER " + String(repeating: "final verification notes ", count: 1_300)
        + " LAST-TAIL-MARKER"

    private func longConversation(personPadding: Int, count: Int) -> [Turn] {
        (1...count).map { number in
            Turn(person: person(number, padding: personPadding),
                 agent: number == count ? lastAgentReply : agent(number, padding: 100))
        }
    }

    func testLastAgentReplyStaysAndPersonWordsExpandTheBudgetUpToTwiceTheBase() {
        let turns = longConversation(personPadding: 16, count: 320)
        let bundle = ContextBundleBuilder.build(from: items(turns))
        let manifest = bundle.manifest

        XCTAssertEqual(manifest.totalUserMessages, 320)
        XCTAssertEqual(manifest.omittedUserMessages, 0)
        XCTAssertGreaterThan(manifest.estimatedTokens, 16_000)
        XCTAssertLessThanOrEqual(manifest.estimatedTokens, 32_000)
        XCTAssertEqual(manifest.includedAgentReplies, 1)
        XCTAssertEqual(manifest.omittedAgentReplies, 319)
        XCTAssertTrue(bundle.renderedText.contains("PERSON-0001: "))
        XCTAssertTrue(bundle.renderedText.contains("PERSON-0320: "))
        XCTAssertFalse(bundle.renderedText.contains("AGENT-0319: "))

        let recent = bundle.sections.first { $0.kind == .recentConversation }
        XCTAssertEqual(recent?.body.contains("LAST-TAIL-MARKER"), true)
        XCTAssertEqual(recent?.body.contains("LAST-HEAD-MARKER"), false)
        XCTAssertEqual(recent?.body.contains("Beginning of this reply omitted"), true)
        XCTAssertLessThanOrEqual(recent?.estimatedTokens ?? .max, 4_200)
    }

    func testAgentRepliesFillOnlyTheBaseBudgetAndAShortLastReplyStaysWhole() {
        let turns = (1...310).map { number in
            Turn(person: String(format: "PERSON-%04d: keep going please", number),
                 agent: number == 310 ? String(lastAgentReply.prefix(20_000)) + " LAST-TAIL-MARKER"
                     : agent(number, padding: 100))
        }
        let bundle = ContextBundleBuilder.build(from: items(turns))
        let manifest = bundle.manifest

        XCTAssertEqual(manifest.omittedUserMessages, 0)
        XCTAssertLessThanOrEqual(manifest.estimatedTokens, 16_000)
        XCTAssertGreaterThan(manifest.includedAgentReplies, 1)
        XCTAssertLessThan(manifest.includedAgentReplies, 310)
        XCTAssertTrue(bundle.renderedText.contains("LAST-HEAD-MARKER"))
        XCTAssertTrue(bundle.renderedText.contains("LAST-TAIL-MARKER"))
        XCTAssertTrue(bundle.renderedText.contains("AGENT-0309: "))
        XCTAssertFalse(bundle.renderedText.contains("AGENT-0001: "))
    }

    func testPersonWordsBeyondTheExpandedBudgetDropOldestFirstWithAnExactCount() {
        let turns = longConversation(personPadding: 32, count: 340)
        let bundle = ContextBundleBuilder.build(from: items(turns))
        let manifest = bundle.manifest
        let omitted = manifest.omittedUserMessages

        XCTAssertGreaterThan(omitted, 0)
        XCTAssertLessThanOrEqual(manifest.estimatedTokens, 32_000)
        XCTAssertEqual(manifest.includedUserMessages + omitted, 340)
        XCTAssertEqual(manifest.sections.first { $0.kind == .userInstructionsAndDecisions }?.omittedItemCount, omitted)
        let record = manifest.omissions.first { $0.category == .userMessages }
        XCTAssertEqual(record?.count, omitted)
        XCTAssertEqual(record?.firstOmittedItemKey, "p-2")
        XCTAssertEqual(record?.lastOmittedItemKey, "p-\(omitted + 1)")
        XCTAssertTrue(bundle.renderedText.contains("[Earlier person messages omitted: \(omitted) earlier person messages "
            + "omitted to stay within the 32000-token budget.]"))
        XCTAssertTrue(bundle.renderedText.contains("PERSON-0001: "))
        XCTAssertFalse(bundle.renderedText.contains(String(format: "PERSON-%04d: ", omitted + 1)))
        XCTAssertTrue(bundle.renderedText.contains(String(format: "PERSON-%04d: ", omitted + 2)))
        XCTAssertTrue(bundle.renderedText.contains("LAST-TAIL-MARKER"))
    }

    func testBotHandoffUsesTheSameBudgetRulesWithoutTheToolNote() {
        let turns = longConversation(personPadding: 16, count: 320)
        let input = BotSessionHandoff.Input(
            role: BotRole(revision: 1, definition: BotDefinition(name: "Day"), instructions: "Plan my day."),
            memories: [],
            promises: [],
            activity: [],
            conversation: items(turns),
            now: baseDate.addingTimeInterval(10_000)
        )
        let bundle = BotSessionHandoff.bundle(input)

        XCTAssertEqual(bundle.manifest.omittedUserMessages, 0)
        XCTAssertLessThanOrEqual(bundle.manifest.estimatedTokens, 32_000)
        XCTAssertTrue(bundle.renderedText.contains("LAST-TAIL-MARKER"))
        XCTAssertTrue(bundle.renderedText.contains("## Your Role"))
        XCTAssertFalse(bundle.renderedText.contains("read_task"))
        XCTAssertFalse(bundle.renderedText.contains("can be searched"))
    }

    func testAcpWriteKeepsItsChangedFilesThroughTheArchiveStore() async throws {
        let written = HarnessActivity(
            id: "write-1",
            kind: "edit",
            title: "write_file",
            input: "Content:\nprint(1)\nOverwrite: true\nPath: /tmp/acp-work/slug_maker.py",
            diff: HarnessActivityDiff(path: "/tmp/acp-work/slug_maker.py", oldText: nil, newText: "print(1)"),
            additionalDiffs: [HarnessActivityDiff(path: "/tmp/acp-work/test_slug.py", oldText: nil, newText: "assert 1")]
        )
        let readableOnly = HarnessActivity(
            id: "write-2",
            kind: "edit",
            title: "write_file",
            input: "Content:\n# Notes\nOverwrite: true\nPath: /tmp/acp-work/./notes.md"
        )
        let entries: [TranscriptEntry] = [
            TranscriptEntry(content: .user(text: "Write the slug maker.")),
            TranscriptEntry(content: .activity(written, state: .completed)),
            TranscriptEntry(content: .activity(readableOnly, state: .completed)),
            TranscriptEntry(content: .assistant(text: "Wrote it.", isStreaming: false))
        ]
        let store = SQLiteConversationArchiveStore(inMemory: true)
        try await store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: taskID, harness: "antigravity", providerSessionID: "acp-1", enrolledReason: .started
        ))
        _ = try await store.syncItems(
            taskID: taskID,
            items: ConversationArchiveProjection.records(from: entries),
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: baseDate
        )

        let bundle = try await ContextBundleBuilder.build(
            fromArchiveStore: store,
            taskID: taskID,
            additionalChangedFiles: ["/tmp/acp-work/sub/../test_slug.py", "/tmp/acp-work/shell_made.py", " "]
        )
        XCTAssertEqual(bundle.changedFiles, [
            "/tmp/acp-work/slug_maker.py",
            "/tmp/acp-work/test_slug.py",
            "/tmp/acp-work/notes.md",
            "/tmp/acp-work/shell_made.py"
        ])
    }

    func testDeltaCarriesOnlyTheInterveningWorkAndPairsAShortReplyAcrossTheBoundary() {
        let envelope = YardletContextEnvelope(source: "switch", sections: [
            .init(id: "history", title: "History", body: "- ATTACHED_HISTORY_SENTINEL")
        ])
        let turns = [
            Turn(person: "Build the invoice formatter.", agent: "Formatter drafted.\n\nShould totals round with A or B?"),
            Turn(person: envelope.attached(to: "A로 하자"), agent: "Applied rounding A."),
            Turn(person: "Add a zero total test.", agent: "Added the test.")
        ]
        let all = items(turns) { turn in
            guard turn == 2 else { return [] }
            return ConversationArchiveProjection.records(from: [TranscriptEntry(content: .activity(
                HarnessActivity(id: "edit-9", kind: "Edit", title: "Edit",
                                diff: HarnessActivityDiff(path: "invoice.py", oldText: "a", newText: "b")),
                state: .completed
            ))])
        }
        let boundary = all.first { $0.itemKey == "a-1" }!.sequence

        let delta = ContextBundleBuilder.buildDelta(from: all, afterSequence: boundary,
                                                    additionalChangedFiles: ["test_invoice.py"],
                                                    configuration: ContextBundleConfiguration(hasYardletTools: true))
        let text = delta.renderedText
        XCTAssertEqual(delta.sections.map(\.title), [
            "Intervening Instructions and Decisions", "Intervening Conversation", "Changed Files"
        ])
        XCTAssertTrue(text.contains("> Should totals round with A or B?\nA로 하자"))
        XCTAssertTrue(text.contains("Add a zero total test."))
        XCTAssertTrue(text.contains("Added the test."))
        XCTAssertFalse(text.contains("Build the invoice formatter."))
        XCTAssertFalse(text.contains("Formatter drafted."))
        XCTAssertFalse(text.contains("ATTACHED_HISTORY_SENTINEL"))
        XCTAssertFalse(text.contains("Initial Request"))
        XCTAssertFalse(text.contains("Older conversation history"))
        XCTAssertEqual(delta.changedFiles, ["invoice.py", "test_invoice.py"])
        XCTAssertEqual(delta.manifest.totalUserMessages, 2)
        XCTAssertEqual(delta.manifest.shortUserMessagesWithAttachedContext, 1)

        XCTAssertTrue(ContextBundleBuilder.buildDelta(from: all, afterSequence: all.last!.sequence).isEmpty)
    }

    func testLongDeltaFollowsTheSameBudgetAndPointsToReadTaskOnlyWithTools() {
        let all = items(longConversation(personPadding: 32, count: 341))
        let boundary = all.first { $0.itemKey == "a-1" }!.sequence

        let withTools = ContextBundleBuilder.buildDelta(from: all, afterSequence: boundary,
                                                        configuration: ContextBundleConfiguration(hasYardletTools: true))
        XCTAssertGreaterThan(withTools.manifest.omittedUserMessages, 0)
        XCTAssertLessThanOrEqual(withTools.manifest.estimatedTokens, 32_000)
        XCTAssertTrue(withTools.renderedText.contains("LAST-TAIL-MARKER"))
        XCTAssertEqual(withTools.sections.last?.kind, .localArchiveSearchNote)
        XCTAssertTrue(withTools.renderedText.contains("read_task tool with task_id \"self\" and a query"))
        XCTAssertFalse(withTools.renderedText.contains("Initial Request"))

        let withoutTools = ContextBundleBuilder.buildDelta(from: all, afterSequence: boundary)
        XCTAssertEqual(withoutTools.manifest.omittedUserMessages, withTools.manifest.omittedUserMessages)
        XCTAssertFalse(withoutTools.sections.contains { $0.kind == .localArchiveSearchNote })
        XCTAssertFalse(withoutTools.renderedText.contains("read_task"))
    }
}
