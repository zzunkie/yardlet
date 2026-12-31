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
        XCTAssertLessThanOrEqual(recent?.estimatedTokens ?? .max, 4_100)
        XCTAssertEqual(recent?.body.contains("PERSON-0320: "), false)
    }

    func testAgentRepliesFillOnlyTheBaseBudgetAndALongLastReplyStaysWholeWhenItFits() {
        let longLastReply = String(lastAgentReply.prefix(20_000)) + " LAST-TAIL-MARKER"
        XCTAssertGreaterThan(ContextBundleTokenEstimator.estimate(longLastReply), 4_000)
        let turns = (1...310).map { number in
            Turn(person: String(format: "PERSON-%04d: keep going please", number),
                 agent: number == 310 ? longLastReply : agent(number, padding: 100))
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

    private func filler(_ marker: String, tokens: Int) -> String {
        marker + " " + String(repeating: "abcd", count: tokens)
    }

    func testPersonWordsAreNotCountedTwiceAgainstTheExpandedBudget() {
        let single = ContextBundleBuilder.build(from: items([
            Turn(person: filler("ONLY-REQUEST", tokens: 18_000), agent: "Short answer.")
        ]))
        XCTAssertEqual(single.manifest.includedUserMessages, 1)
        XCTAssertEqual(single.manifest.omittedUserMessages, 0)
        XCTAssertLessThanOrEqual(single.manifest.estimatedTokens, 32_000)
        XCTAssertTrue(single.renderedText.contains("Short answer."))

        let turns = [
            Turn(person: filler("TURN-ONE", tokens: 1_000), agent: "Answer one."),
            Turn(person: filler("TURN-TWO", tokens: 8_000), agent: "Answer two."),
            Turn(person: filler("TURN-THREE", tokens: 17_000), agent: "Answer three.")
        ]
        for conversation in [turns, turns.dropLast() + [Turn(person: turns[2].person, agent: nil)]] {
            let bundle = ContextBundleBuilder.build(from: items(Array(conversation)))
            XCTAssertEqual(bundle.manifest.omittedUserMessages, 0)
            XCTAssertLessThanOrEqual(bundle.manifest.estimatedTokens, 32_000)
            XCTAssertTrue(bundle.renderedText.contains("TURN-TWO"))
            XCTAssertTrue(bundle.renderedText.contains("TURN-THREE"))
        }
    }

    func testReportsAfterTheLastAgentReplyGoBeforeThePersonsWords() {
        var all = items([
            Turn(person: "Coordinate the workers and keep the schema.", agent: "Dispatched the workers."),
            Turn(person: "Decision: hold the merge until Linux passes.", agent: nil)
        ])
        for index in 1...20 {
            let report = TaskMessage(senderID: UUID().uuidString, senderName: "Worker \(index)",
                                     body: filler("WORKER-REPORT-\(index)", tokens: 1_800), relation: .task)
            let sequence = Int64(all.count + 1)
            all.append(ConversationArchiveItem(
                sequence: sequence, taskID: taskID, itemKey: "r-\(index)", version: 1, orderKey: Double(sequence),
                position: all.count, kind: .userMessage, timestamp: baseDate.addingTimeInterval(Double(sequence)),
                isFinal: true, payload: ConversationArchivePayload(text: report.text(in: .yardlet))
            ))
        }
        let bundle = ContextBundleBuilder.build(from: all)

        XCTAssertLessThanOrEqual(bundle.manifest.estimatedTokens, 16_000)
        XCTAssertEqual(bundle.manifest.omittedUserMessages, 0)
        XCTAssertTrue(bundle.renderedText.contains("Dispatched the workers."))
        XCTAssertTrue(bundle.renderedText.contains("hold the merge until Linux passes"))
        XCTAssertTrue(bundle.renderedText.contains("WORKER-REPORT-20 "))
        XCTAssertFalse(bundle.renderedText.contains("WORKER-REPORT-1 "))
        let omission = bundle.manifest.omissions.first { $0.category == .agentReplies }
        XCTAssertEqual(omission?.count, bundle.manifest.omittedAgentReplies)
        XCTAssertEqual(omission?.firstOmittedItemKey, "r-1")
    }

    func testChangedFilesNeverStretchTheBudgetOrPushOutThePersonsWords() {
        let manyFiles = (1...4_000).map { String(format: "Sources/Generated/Module%04d/GeneratedFile.swift", $0) }
        let short = ContextBundleBuilder.build(
            from: items([Turn(person: "Regenerate the client.", agent: "Regenerated.")]),
            additionalChangedFiles: manyFiles
        )
        XCTAssertLessThanOrEqual(short.manifest.estimatedTokens, 16_000)
        XCTAssertGreaterThan(short.changedFiles.count, 0)
        XCTAssertEqual(short.changedFiles.last, manyFiles.last)

        let turns = (1...12).map { Turn(person: filler("RULE-\($0)", tokens: 1_000), agent: "Noted \($0).") }
        let crowded = ContextBundleBuilder.build(from: items(turns), additionalChangedFiles: manyFiles)
        XCTAssertEqual(crowded.manifest.omittedUserMessages, 0)
        XCTAssertLessThanOrEqual(crowded.manifest.estimatedTokens, 16_000)
        XCTAssertGreaterThan(crowded.manifest.omittedChangedFiles, 0)
        XCTAssertEqual(crowded.changedFiles.last, manyFiles.last)
    }

    func testDeltaIgnoresOlderItemsStoredAfterTheBoundary() {
        var all = items([
            Turn(person: "Old request.", agent: "Old answer with OLD-ANSWER-MARKER.\n\nKeep A or B?"),
            Turn(person: "A로 하자", agent: "Applied A.")
        ])
        let boundary = all.first { $0.itemKey == "a-1" }!.sequence
        let older = ConversationArchiveItem(
            sequence: Int64(all.count + 1), taskID: taskID, itemKey: "older-page", version: 1, orderKey: -5,
            position: 0, kind: .userMessage, timestamp: baseDate, isFinal: true,
            payload: ConversationArchivePayload(text: "PAGED-HISTORY-MARKER")
        )
        let rewritten = ConversationArchiveItem(
            sequence: Int64(all.count + 2), taskID: taskID, itemKey: "a-1", version: 2, orderKey: 2,
            position: 1, kind: .assistantMessage, timestamp: baseDate, isFinal: true,
            payload: ConversationArchivePayload(text: "Old answer REWRITTEN-MARKER.\n\nKeep A or B?")
        )
        all.append(contentsOf: [older, rewritten])

        let delta = ContextBundleBuilder.buildDelta(from: all, afterSequence: boundary)
        XCTAssertFalse(delta.renderedText.contains("PAGED-HISTORY-MARKER"))
        XCTAssertFalse(delta.renderedText.contains("REWRITTEN-MARKER"))
        XCTAssertFalse(delta.renderedText.contains("OLD-ANSWER-MARKER"))
        XCTAssertFalse(delta.renderedText.contains("Old request."))
        XCTAssertTrue(delta.renderedText.contains("> Keep A or B?\nA로 하자"))
        XCTAssertTrue(delta.renderedText.contains("Applied A."))
        XCTAssertEqual(delta.manifest.totalUserMessages, 1)
    }

    func testLargeToolInputWithoutDiffsKeepsItsPathThroughTheArchiveStore() async throws {
        let body = String(repeating: "print('generated line')\n", count: 400)
        let jsonInput = "{\n  \"content\" : \"\(body.replacingOccurrences(of: "\n", with: "\\n"))\",\n  \"file_path\" : \"/tmp/acp-work/big.py\"\n}"
        XCTAssertGreaterThan(jsonInput.utf8.count, 8_000)
        let entries: [TranscriptEntry] = [
            TranscriptEntry(content: .user(text: "Write the big file.")),
            TranscriptEntry(content: .activity(HarnessActivity(id: "w-1", kind: "edit", title: "write_file", input: jsonInput),
                                               state: .completed)),
            TranscriptEntry(content: .activity(HarnessActivity(id: "w-2", kind: "Write", title: "Write",
                                                               input: "/tmp/acp-work/other.py\n" + body),
                                               state: .completed)),
            TranscriptEntry(content: .assistant(text: "Wrote both.", isStreaming: false))
        ]
        let store = SQLiteConversationArchiveStore(inMemory: true)
        try await store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: taskID, harness: "antigravity", providerSessionID: "acp-2", enrolledReason: .started
        ))
        _ = try await store.syncItems(taskID: taskID, items: ConversationArchiveProjection.records(from: entries),
                                      anchorKey: nil, droppedFromHead: 0, isFullSnapshot: true, timestamp: baseDate)

        let bundle = try await ContextBundleBuilder.build(fromArchiveStore: store, taskID: taskID)
        XCTAssertEqual(bundle.changedFiles, ["/tmp/acp-work/big.py", "/tmp/acp-work/other.py"])
    }

    func testChangedPathsAreNormalizedWithoutTouchingTheFileSystem() {
        XCTAssertEqual(ContextBundleBuilder.lexicallyNormalizedPath("/tmp/w/./sub/../a.py"), "/tmp/w/a.py")
        XCTAssertEqual(ContextBundleBuilder.lexicallyNormalizedPath("./sub/../a.py"), "a.py")
        XCTAssertEqual(ContextBundleBuilder.lexicallyNormalizedPath("../shared/a.py"), "../shared/a.py")
        XCTAssertEqual(ContextBundleBuilder.lexicallyNormalizedPath("C:\\work\\.\\sub\\..\\a.py"), "C:\\work\\a.py")
        XCTAssertEqual(ContextBundleBuilder.lexicallyNormalizedPath("/../a.py"), "/a.py")
    }

    private func personHeavyTurns(_ thousands: Int) -> [Turn] {
        (1...thousands).map { Turn(person: filler("RULE-\($0)", tokens: 1_000), agent: "Noted \($0).") }
    }

    func testSectionsAndFilesBelowTheEssentialPriorityStayWithinTheBaseBudget() {
        let files = (1...700).map { String(format: "Sources/Generated/Module%04d/GeneratedFile.swift", $0) }
        let bundle = ContextBundleBuilder.build(
            from: items(personHeavyTurns(17)),
            additionalChangedFiles: files,
            additionalSections: [.init(id: "low", title: "Low", content: filler("LOW-SECTION", tokens: 6_000), priority: 10)]
        )
        XCTAssertEqual(bundle.manifest.omittedUserMessages, 0)
        XCTAssertEqual(bundle.manifest.omittedAdditionalSectionIDs, ["low"])
        XCTAssertFalse(bundle.renderedText.contains("LOW-SECTION"))
        XCTAssertLessThanOrEqual(bundle.sections.first { $0.kind == .changedFiles }?.estimatedTokens ?? .max, 2_100)
        XCTAssertLessThan(bundle.manifest.estimatedTokens, 20_500)
        XCTAssertEqual(bundle.changedFiles.last, files.last)
    }

    func testFilesShrinkBeforeThePersonsWordsAtEitherLimit() {
        let files = (1...4_000).map { String(format: "Sources/Generated/Module%04d/GeneratedFile.swift", $0) }
        for (thousands, limit) in [(15, 16_000), (31, 32_000)] {
            let bundle = ContextBundleBuilder.build(from: items(personHeavyTurns(thousands)), additionalChangedFiles: files)
            XCTAssertEqual(bundle.manifest.omittedUserMessages, 0, "\(thousands)k")
            XCTAssertLessThanOrEqual(bundle.manifest.estimatedTokens, limit, "\(thousands)k")
            XCTAssertGreaterThan(bundle.manifest.omittedChangedFiles, 0, "\(thousands)k")
        }
    }

    func testFailedWritesRecordNoPathsAndRecordedPathsAreNotReparsedFromShortenedInput() {
        let failed = HarnessActivity(id: "f-1", kind: "edit", title: "write_file", input: "Path: /tmp/acp-work/failed.py",
                                     diff: HarnessActivityDiff(path: "/tmp/acp-work/failed.py", oldText: nil, newText: "x"))
        for state in [TranscriptActivityState.failed, .stopped] {
            let record = ConversationArchiveProjection.records(from: [TranscriptEntry(content: .activity(failed, state: state))])
            XCTAssertNil(record.first?.payload.metadata?[ConversationArchiveProjection.diffPathsKey])
        }

        let body = "path: /fake/inside-body.conf\n" + String(repeating: "setting = value\n", count: 400)
        let large = HarnessActivity(id: "w-3", kind: "edit", title: "write_file",
                                    input: "Content:\n\(body)Overwrite: true\nPath: /tmp/acp-work/real.conf",
                                    diff: HarnessActivityDiff(path: "/tmp/acp-work/real.conf", oldText: nil, newText: body))
        let entries: [TranscriptEntry] = [
            TranscriptEntry(content: .user(text: "Write the config.")),
            TranscriptEntry(content: .activity(large, state: .completed)),
            TranscriptEntry(content: .assistant(text: "Wrote it.", isStreaming: false))
        ]
        let archived = ConversationArchiveProjection.records(from: entries).enumerated().map { index, record in
            ConversationArchiveItem(sequence: Int64(index + 1), taskID: taskID, itemKey: record.itemKey, version: 1,
                                    orderKey: Double(index + 1), position: index, kind: record.kind,
                                    timestamp: record.timestamp, isFinal: record.isFinal, payload: record.payload)
        }
        XCTAssertEqual(ContextBundleBuilder.build(from: archived).changedFiles, ["/tmp/acp-work/real.conf"])
    }
}
