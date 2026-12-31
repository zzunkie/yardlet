import Foundation
import XCTest
@testable import NativeHarnessClient

final class ContextBundleTests: XCTestCase {
    func testShortConversationExactSectionOrderVerbatimWordsAndExclusions() throws {
        let initialUserText = "  Build deterministic context bundle 👩🏽‍💻\n"
        let editDiff = HarnessActivityDiff(
            path: "Sources/NativeHarnessClient/Domain/ContextBundle.swift",
            oldText: "old",
            newText: "new"
        )
        let writeDiff = HarnessActivityDiff(
            path: "Tests/NativeHarnessClientTests/ContextBundleTests.swift",
            oldText: nil,
            newText: "test"
        )
        let failedDiff = HarnessActivityDiff(
            path: "Sources/ShouldNotAppear.swift",
            oldText: "a",
            newText: "b"
        )
        let permission = PermissionRequest(
            id: "perm-1",
            title: "APPROVAL_STATE_SENTINEL_67890",
            detail: "APPROVAL_DETAIL_SENTINEL",
            command: "rm -rf /tmp/never"
        )

        let entries: [TranscriptEntry] = [
            TranscriptEntry(content: .user(text: initialUserText)),
            TranscriptEntry(content: .reasoning(text: "SECRET_CHAIN_OF_THOUGHT_DO_NOT_LEAK", isStreaming: false)),
            TranscriptEntry(content: .activity(
                HarnessActivity(
                    id: "call-read",
                    kind: "Read",
                    title: "Read",
                    input: #"{"file_path":"Sources/OnlyReadNotChanged.swift"}"#,
                    output: "RAW_READ_OUTPUT_SENTINEL"
                ),
                state: .completed
            )),
            TranscriptEntry(content: .activity(
                HarnessActivity(
                    id: "call-edit",
                    kind: "Edit",
                    title: "Edit",
                    input: #"{"file_path":"Sources/NativeHarnessClient/Domain/ContextBundle.swift"}"#,
                    output: "RAW_TOOL_OUTPUT_SENTINEL_12345",
                    diff: editDiff
                ),
                state: .completed
            )),
            TranscriptEntry(content: .permission(permission, state: .allowed)),
            TranscriptEntry(content: .assistant(
                text: """
                First paragraph with background context that should not be repeated as the short-reply anchor.

                Option A uses a deterministic token budget dropping oldest agent replies first. Option B truncates user messages. Which option should we take?
                """,
                isStreaming: false
            )),
            TranscriptEntry(content: .user(text: "A로 하자")),
            TranscriptEntry(content: .activity(
                HarnessActivity(
                    id: "call-write",
                    kind: "Write",
                    title: "Write",
                    output: "RAW_WRITE_OUTPUT_SENTINEL",
                    diff: writeDiff
                ),
                state: .completed
            )),
            TranscriptEntry(content: .activity(
                HarnessActivity(
                    id: "call-failed",
                    kind: "Edit",
                    title: "Edit",
                    outcome: .failed,
                    diff: failedDiff
                ),
                state: .failed
            )),
            TranscriptEntry(content: .assistant(
                text: "Confirmed. Implemented Option A and added tests.",
                isStreaming: true
            ))
        ]

        let bundle = ContextBundleBuilder.build(from: entries)

        XCTAssertEqual(
            bundle.sections.map(\.kind),
            [
                .initialRequest,
                .userInstructionsAndDecisions,
                .recentConversation,
                .changedFiles,
                .localArchiveSearchNote
            ]
        )

        let text = bundle.renderedText
        let r1 = try XCTUnwrap(text.range(of: "## Initial Request"))
        let r2 = try XCTUnwrap(text.range(of: "## Person's Instructions and Decisions"))
        let r3 = try XCTUnwrap(text.range(of: "## Recent Conversation"))
        let r4 = try XCTUnwrap(text.range(of: "## Changed Files"))
        let r5 = try XCTUnwrap(text.range(of: "## Local History Note"))
        XCTAssertLessThan(r1.lowerBound, r2.lowerBound)
        XCTAssertLessThan(r2.lowerBound, r3.lowerBound)
        XCTAssertLessThan(r3.lowerBound, r4.lowerBound)
        XCTAssertLessThan(r4.lowerBound, r5.lowerBound)

        XCTAssertEqual(bundle.sections[0].body, initialUserText)
        XCTAssertTrue(bundle.sections[1].body.contains("Option A uses a deterministic token budget"))
        XCTAssertFalse(bundle.sections[1].body.contains("First paragraph with background context"))
        XCTAssertTrue(bundle.sections[1].body.contains("\nA로 하자"))

        XCTAssertEqual(
            bundle.changedFiles,
            [
                "Sources/NativeHarnessClient/Domain/ContextBundle.swift",
                "Tests/NativeHarnessClientTests/ContextBundleTests.swift"
            ]
        )
        XCTAssertFalse(bundle.sections[4].body.contains("read_task"))
        let withTools = ContextBundleBuilder.build(from: entries, configuration: ContextBundleConfiguration(hasYardletTools: true))
        XCTAssertTrue(withTools.sections[4].body.contains("read_task tool with task_id \"self\" and a query"))

        XCTAssertFalse(text.contains("SECRET_CHAIN_OF_THOUGHT_DO_NOT_LEAK"))
        XCTAssertFalse(text.contains("RAW_TOOL_OUTPUT_SENTINEL_12345"))
        XCTAssertFalse(text.contains("RAW_WRITE_OUTPUT_SENTINEL"))
        XCTAssertFalse(text.contains("RAW_READ_OUTPUT_SENTINEL"))
        XCTAssertFalse(text.contains("APPROVAL_STATE_SENTINEL_67890"))
        XCTAssertFalse(text.contains("APPROVAL_DETAIL_SENTINEL"))
        XCTAssertFalse(text.contains("Sources/ShouldNotAppear.swift"))
        XCTAssertFalse(text.contains("Sources/OnlyReadNotChanged.swift"))

        XCTAssertEqual(bundle.manifest.tokenBudget, 16_000)
        XCTAssertLessThanOrEqual(bundle.manifest.estimatedTokens, 16_000)
        XCTAssertEqual(bundle.manifest.totalUserMessages, 2)
        XCTAssertEqual(bundle.manifest.includedUserMessages, 2)
        XCTAssertEqual(bundle.manifest.omittedUserMessages, 0)
        XCTAssertEqual(bundle.manifest.totalAgentReplies, 2)
        XCTAssertEqual(bundle.manifest.includedAgentReplies, 2)
        XCTAssertEqual(bundle.manifest.omittedAgentReplies, 0)
        XCTAssertEqual(bundle.manifest.shortUserMessagesWithAttachedContext, 1)
        XCTAssertEqual(bundle.manifest.totalChangedFiles, 2)
        XCTAssertEqual(bundle.manifest.includedChangedFiles, 2)
        XCTAssertEqual(bundle.manifest.omittedChangedFiles, 0)
        XCTAssertEqual(bundle.manifest.excludedReasoningCount, 1)
        XCTAssertEqual(bundle.manifest.excludedToolCallCount, 4)
        XCTAssertEqual(bundle.manifest.excludedPermissionCount, 1)
        XCTAssertFalse(bundle.manifest.hasOmissions)
    }

    func testYardletAttachedContextIsNeverCountedAsThePersonsWords() throws {
        let envelope = YardletContextEnvelope(source: "bot", sections: [
            .init(id: "memories", title: "Memories", body: "- ATTACHED_MEMORY_SENTINEL")
        ])
        XCTAssertEqual(YardletContextEnvelope.parse(envelope.attached(to: "Book the train"))?.envelope, envelope)
        let entries: [TranscriptEntry] = [
            TranscriptEntry(content: .user(text: envelope.attached(to: "Book the train"))),
            TranscriptEntry(content: .assistant(text: "Booked.", isStreaming: false)),
            TranscriptEntry(content: .user(text: envelope.text)),
            TranscriptEntry(content: .assistant(text: "Noted.", isStreaming: false))
        ]
        let output = ContextBundleBuilder.buildDetailed(from: entries)
        XCTAssertFalse(output.bundle.renderedText.contains("ATTACHED_MEMORY_SENTINEL"))
        XCTAssertTrue(output.bundle.renderedText.contains("Book the train"))
        let records = ConversationArchiveProjection.records(from: entries)
        XCTAssertEqual(records.map { ConversationArchiveSpeaker.classify(kind: $0.kind, payload: $0.payload) },
                       [.person, .assistant, .system, .assistant])
        XCTAssertFalse(records[0].searchableText.contains("ATTACHED_MEMORY_SENTINEL"))
        XCTAssertEqual(records[0].payload.metadata?[YardletContextEnvelope.tag], "bot")
    }

    func testATagThatIsNotFinishedIsThePersonsOwnText() {
        let text = "<yardlet-context source=\"x\"</yardlet-context>"
        XCTAssertNil(YardletContextEnvelope.parse(text))
        XCTAssertEqual(YardletContextEnvelope.personText(text), text)
    }

    func testFiveThousandItemConversationRespectsTokenCapEvictionOrderAndSpeed() {
        let taskID = UUID()
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        var items: [ConversationArchiveItem] = []
        items.reserveCapacity(5_000)

        var seq: Int64 = 1
        var userIndex = 0
        var agentIndex = 0
        let totalTurns = 2_000

        for turn in 1...totalTurns {
            userIndex += 1
            let userText = "USER-INSTRUCTION-\(String(format: "%04d", userIndex)): Keep requirement \(turn) intact and preserve deterministic behavior for archival handoff."
            items.append(ConversationArchiveItem(
                sequence: seq,
                taskID: taskID,
                itemKey: "user-\(userIndex)",
                version: 1,
                orderKey: Double(seq),
                position: Int(seq - 1),
                kind: .userMessage,
                timestamp: baseDate.addingTimeInterval(Double(seq)),
                isFinal: true,
                payload: ConversationArchivePayload(text: userText)
            ))
            seq += 1

            if turn % 4 == 0 {
                items.append(ConversationArchiveItem(
                    sequence: seq,
                    taskID: taskID,
                    itemKey: "reasoning-\(turn)",
                    version: 1,
                    orderKey: Double(seq),
                    position: Int(seq - 1),
                    kind: .reasoning,
                    timestamp: baseDate.addingTimeInterval(Double(seq)),
                    isFinal: true,
                    payload: ConversationArchivePayload(text: "INTERNAL_REASONING_LEAK_\(turn)")
                ))
                seq += 1
            }

            if turn % 5 == 0 {
                let path = "Sources/Module\(turn % 25)/File\(turn % 40).swift"
                items.append(ConversationArchiveItem(
                    sequence: seq,
                    taskID: taskID,
                    itemKey: "tool-\(turn)",
                    version: 1,
                    orderKey: Double(seq),
                    position: Int(seq - 1),
                    kind: .toolCall,
                    timestamp: baseDate.addingTimeInterval(Double(seq)),
                    isFinal: true,
                    payload: ConversationArchivePayload(
                        toolCall: ConversationArchiveToolCall(
                            callID: "call-\(turn)",
                            toolName: "fileChange",
                            arguments: path,
                            output: "RAW_DIFF_OUTPUT_LEAK_\(turn)",
                            status: "completed"
                        )
                    )
                ))
                seq += 1
            }

            if turn % 20 == 0 {
                items.append(ConversationArchiveItem(
                    sequence: seq,
                    taskID: taskID,
                    itemKey: "perm-\(turn)",
                    version: 1,
                    orderKey: Double(seq),
                    position: Int(seq - 1),
                    kind: .permission,
                    timestamp: baseDate.addingTimeInterval(Double(seq)),
                    isFinal: true,
                    payload: ConversationArchivePayload(text: "PERMISSION_LEAK_\(turn)")
                ))
                seq += 1
            }

            agentIndex += 1
            let agentText = "AGENT-REPLY-\(String(format: "%04d", agentIndex)): Completed step \(turn) by verifying the module contracts, checking edge cases across platforms, and updating local state."
            items.append(ConversationArchiveItem(
                sequence: seq,
                taskID: taskID,
                itemKey: "agent-\(agentIndex)",
                version: 1,
                orderKey: Double(seq),
                position: Int(seq - 1),
                kind: .assistantMessage,
                timestamp: baseDate.addingTimeInterval(Double(seq)),
                isFinal: true,
                payload: ConversationArchivePayload(text: agentText)
            ))
            seq += 1
        }

        XCTAssertEqual(items.count, 5_000)

        let started = Date()
        let bundle = ContextBundleBuilder.build(from: items)
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertLessThan(elapsed, 5.0)
        XCTAssertEqual(bundle.manifest.sourceItemCount, 5_000)
        XCTAssertEqual(bundle.manifest.tokenBudget, 16_000)
        XCTAssertGreaterThan(bundle.manifest.estimatedTokens, 16_000)
        XCTAssertLessThanOrEqual(bundle.manifest.estimatedTokens, 32_000)
        XCTAssertLessThanOrEqual(ContextBundleTokenEstimator.estimate(bundle.renderedText), 32_000)
        XCTAssertTrue(bundle.manifest.hasOmissions)

        XCTAssertEqual(bundle.manifest.totalAgentReplies, 2_000)
        XCTAssertEqual(bundle.manifest.includedAgentReplies, 1)
        XCTAssertEqual(bundle.manifest.omittedAgentReplies, 1_999)

        XCTAssertEqual(bundle.manifest.totalUserMessages, 2_000)
        XCTAssertGreaterThan(bundle.manifest.omittedUserMessages, 0)
        XCTAssertGreaterThan(bundle.manifest.includedUserMessages, 100)
        XCTAssertEqual(
            bundle.manifest.includedUserMessages + bundle.manifest.omittedUserMessages,
            bundle.manifest.totalUserMessages
        )

        XCTAssertTrue(bundle.sections[0].body.contains("USER-INSTRUCTION-0001"))
        XCTAssertTrue(bundle.sections[1].body.contains("USER-INSTRUCTION-2000"))
        XCTAssertFalse(bundle.sections[1].body.contains("USER-INSTRUCTION-0002"))
        XCTAssertTrue(bundle.sections[1].body.contains("Earlier person messages omitted"))
        XCTAssertTrue(bundle.sections[2].body.contains("Earlier agent replies omitted"))
        XCTAssertTrue(bundle.sections[2].body.contains("AGENT-REPLY-2000:"))
        XCTAssertFalse(bundle.renderedText.contains("AGENT-REPLY-1999:"))
        XCTAssertFalse(bundle.renderedText.contains("INTERNAL_REASONING_LEAK_"))
        XCTAssertFalse(bundle.renderedText.contains("RAW_DIFF_OUTPUT_LEAK_"))
        XCTAssertFalse(bundle.renderedText.contains("PERMISSION_LEAK_"))

        XCTAssertEqual(bundle.manifest.excludedReasoningCount, 500)
        XCTAssertEqual(bundle.manifest.excludedToolCallCount, 400)
        XCTAssertEqual(bundle.manifest.excludedPermissionCount, 100)
        XCTAssertGreaterThan(bundle.changedFiles.count, 0)

        let agentOmission = bundle.manifest.omissions.first { $0.category == .agentReplies }
        XCTAssertEqual(agentOmission?.count, 1_999)
        XCTAssertEqual(agentOmission?.firstOmittedItemKey, "agent-1")
        XCTAssertEqual(agentOmission?.lastOmittedItemKey, "agent-1999")

        let userOmission = bundle.manifest.omissions.first { $0.category == .userMessages }
        XCTAssertEqual(userOmission?.count, bundle.manifest.omittedUserMessages)
        XCTAssertEqual(userOmission?.firstOmittedItemKey, "user-2")
    }

    func testMediumConversationDropsOldestAgentRepliesBeforeAnyPersonMessage() {
        var entries: [TranscriptEntry] = []
        let longAgentPadding = String(repeating: "Detailed analysis of implementation trade-offs and test verification. ", count: 40)

        for turn in 1...30 {
            entries.append(TranscriptEntry(content: .user(
                text: "Instruction \(turn): keep milestone \(turn) verbatim."
            )))
            entries.append(TranscriptEntry(content: .assistant(
                text: "AGENT-TURN-\(turn): \(longAgentPadding)",
                isStreaming: false
            )))
        }

        let bundle = ContextBundleBuilder.build(from: entries)

        XCTAssertLessThanOrEqual(bundle.manifest.estimatedTokens, 16_000)
        XCTAssertEqual(bundle.manifest.omittedUserMessages, 0)
        XCTAssertEqual(bundle.manifest.includedUserMessages, 30)
        XCTAssertGreaterThan(bundle.manifest.omittedAgentReplies, 0)
        XCTAssertGreaterThan(bundle.manifest.includedAgentReplies, 0)

        XCTAssertFalse(bundle.renderedText.contains("AGENT-TURN-1:"))
        XCTAssertTrue(bundle.renderedText.contains("AGENT-TURN-30:"))
        for turn in 1...30 {
            XCTAssertTrue(bundle.renderedText.contains("Instruction \(turn): keep milestone \(turn) verbatim."))
        }
        XCTAssertTrue(bundle.sections[2].body.contains("Earlier agent replies omitted"))
        XCTAssertFalse(bundle.sections[1].body.contains("Earlier person messages omitted"))
    }

    func testManyShortPersonRepliesAttachPrecedingAgentLastParagraph() {
        let codeReply = """
        Intro paragraph that should not be attached.

        ```swift
        let firstLine = 1

        let secondLineAfterBlank = 2
        ```
        """

        let entries: [TranscriptEntry] = [
            TranscriptEntry(content: .user(text: "Start planning the release checklist.")),
            TranscriptEntry(content: .assistant(
                text: "Overview paragraph one.\n\nProposal A: ship SQLite index first. Proposal B: ship remote sync first.",
                isStreaming: false
            )),
            TranscriptEntry(content: .user(text: "A로 하자")),
            TranscriptEntry(content: .assistant(
                text: "Background details.\n\nShould we keep the default budget at 16,000 tokens?",
                isStreaming: false
            )),
            TranscriptEntry(content: .user(text: "  응 진행해  \n")),
            TranscriptEntry(content: .assistant(
                text: "First note.\n\nSecond note.\n\nShall we exclude raw tool outputs and reasoning blocks?",
                isStreaming: false
            )),
            TranscriptEntry(content: .user(text: "좋아, 그대로 가자")),
            TranscriptEntry(content: .assistant(
                text: "Unrelated first paragraph.\n\nExact 20-character boundary confirmation prompt.",
                isStreaming: false
            )),
            TranscriptEntry(content: .user(text: "12345678901234567890")),
            TranscriptEntry(content: .assistant(
                text: "Should NOT be attached because next user message is 21 characters.",
                isStreaming: false
            )),
            TranscriptEntry(content: .user(text: "123456789012345678901")),
            TranscriptEntry(content: .assistant(text: codeReply, isStreaming: false)),
            TranscriptEntry(content: .user(text: "ship it")),
            TranscriptEntry(content: .assistant(text: "All steps confirmed.", isStreaming: false))
        ]

        let bundle = ContextBundleBuilder.build(from: entries)
        let instructions = bundle.sections[1].body

        XCTAssertEqual(bundle.manifest.shortUserMessagesWithAttachedContext, 5)

        XCTAssertTrue(instructions.contains("> Proposal A: ship SQLite index first. Proposal B: ship remote sync first.\nA로 하자"))
        XCTAssertFalse(instructions.contains("Overview paragraph one."))

        XCTAssertTrue(instructions.contains("> Should we keep the default budget at 16,000 tokens?\n  응 진행해  \n"))
        XCTAssertFalse(instructions.contains("Background details."))

        XCTAssertTrue(instructions.contains("> Shall we exclude raw tool outputs and reasoning blocks?\n좋아, 그대로 가자"))
        XCTAssertFalse(instructions.contains("First note."))

        XCTAssertTrue(instructions.contains("> Exact 20-character boundary confirmation prompt.\n12345678901234567890"))

        XCTAssertFalse(instructions.contains("Should NOT be attached because next user message is 21 characters."))
        XCTAssertTrue(instructions.contains("[User #6]\n123456789012345678901"))

        XCTAssertTrue(instructions.contains("> ```swift\n> let firstLine = 1\n>\n> let secondLineAfterBlank = 2\n> ```\nship it"))
        XCTAssertFalse(instructions.contains("Intro paragraph that should not be attached."))
    }

    func testDeterminismAcrossRepeatedRunsAndArchiveStore() async throws {
        let store = SQLiteConversationArchiveStore(inMemory: true)
        let taskID = UUID()
        try await store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: taskID,
            harness: "claudeCode",
            providerSessionID: "prov-1",
            enrolledReason: .started
        ))
        let baseDate = Date(timeIntervalSince1970: 1_800_100_000)
        let entries: [TranscriptEntry] = [
            TranscriptEntry(id: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!, createdAt: baseDate,
                            content: .user(text: "Design the context bundle.")),
            TranscriptEntry(id: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!, createdAt: baseDate.addingTimeInterval(1),
                            content: .assistant(text: "Choose A or B.", isStreaming: false)),
            TranscriptEntry(id: UUID(uuidString: "33333333-3333-4333-8333-333333333333")!, createdAt: baseDate.addingTimeInterval(2),
                            content: .user(text: "A로 하자")),
            TranscriptEntry(id: UUID(uuidString: "44444444-4444-4444-8444-444444444444")!, createdAt: baseDate.addingTimeInterval(3),
                            content: .activity(HarnessActivity(
                                id: "edit-1",
                                kind: "Edit",
                                title: "Edit",
                                diff: HarnessActivityDiff(path: "Sources/A.swift", oldText: "1", newText: "2")
                            ), state: .completed)),
            TranscriptEntry(id: UUID(uuidString: "55555555-5555-4555-8555-555555555555")!, createdAt: baseDate.addingTimeInterval(4),
                            content: .assistant(text: "Done.", isStreaming: false))
        ]
        let records = ConversationArchiveProjection.records(from: entries)
        _ = try await store.syncItems(
            taskID: taskID,
            items: records,
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: baseDate
        )

        let firstArchive = try await ContextBundleBuilder.build(fromArchiveStore: store, taskID: taskID)
        let secondArchive = try await ContextBundleBuilder.build(fromArchiveStore: store, taskID: taskID)
        XCTAssertEqual(firstArchive, secondArchive)
        XCTAssertEqual(Data(firstArchive.renderedText.utf8), Data(secondArchive.renderedText.utf8))

        let firstEntries = ContextBundleBuilder.build(from: entries)
        let secondEntries = ContextBundleBuilder.build(from: entries)
        XCTAssertEqual(firstEntries, secondEntries)
        XCTAssertEqual(Data(firstEntries.renderedText.utf8), Data(secondEntries.renderedText.utf8))
        XCTAssertEqual(Data(firstArchive.renderedText.utf8), Data(firstEntries.renderedText.utf8))
    }

    func testArchiveEditsAndRewindsProduceActiveTimelineOnly() async throws {
        let store = SQLiteConversationArchiveStore(inMemory: true)
        let taskID = UUID()
        try await store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: taskID,
            harness: "codex",
            providerSessionID: "thread-1",
            enrolledReason: .started
        ))
        let t0 = Date(timeIntervalSince1970: 1_800_200_000)

        let initialRecords = [
            ConversationArchiveRecordInput(
                itemKey: "u1",
                kind: .userMessage,
                timestamp: t0,
                isFinal: true,
                payload: ConversationArchivePayload(text: "Original v1 request"),
                searchableText: "Original v1 request"
            ),
            ConversationArchiveRecordInput(
                itemKey: "a1",
                kind: .assistantMessage,
                timestamp: t0.addingTimeInterval(1),
                isFinal: true,
                payload: ConversationArchivePayload(text: "First answer"),
                searchableText: "First answer"
            ),
            ConversationArchiveRecordInput(
                itemKey: "u2",
                kind: .userMessage,
                timestamp: t0.addingTimeInterval(2),
                isFinal: true,
                payload: ConversationArchivePayload(text: "Rewound branch request"),
                searchableText: "Rewound branch request"
            ),
            ConversationArchiveRecordInput(
                itemKey: "a2",
                kind: .assistantMessage,
                timestamp: t0.addingTimeInterval(3),
                isFinal: true,
                payload: ConversationArchivePayload(text: "Rewound branch answer"),
                searchableText: "Rewound branch answer"
            )
        ]
        _ = try await store.syncItems(
            taskID: taskID,
            items: initialRecords,
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: t0
        )

        let editedU1 = ConversationArchiveRecordInput(
            itemKey: "u1",
            kind: .userMessage,
            timestamp: t0.addingTimeInterval(4),
            isFinal: true,
            payload: ConversationArchivePayload(text: "Edited v2 request"),
            searchableText: "Edited v2 request"
        )
        _ = try await store.syncItems(
            taskID: taskID,
            items: [editedU1],
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: false,
            timestamp: t0.addingTimeInterval(4)
        )

        try await store.recordRevision(
            taskID: taskID,
            revision: ConversationArchiveRevision(kind: .rewind, affectedItemKey: "a1", droppedCount: 2, detail: "Rewound"),
            timestamp: t0.addingTimeInterval(5),
            rewoundToKey: "a1"
        )

        let postRewind = ConversationArchiveRecordInput(
            itemKey: "u3",
            kind: .userMessage,
            timestamp: t0.addingTimeInterval(6),
            isFinal: true,
            payload: ConversationArchivePayload(text: "Post-rewind final direction"),
            searchableText: "Post-rewind final direction"
        )
        _ = try await store.syncItems(
            taskID: taskID,
            items: [postRewind],
            anchorKey: "a1",
            droppedFromHead: 0,
            isFullSnapshot: false,
            timestamp: t0.addingTimeInterval(6)
        )

        let bundle = try await ContextBundleBuilder.build(fromArchiveStore: store, taskID: taskID)
        XCTAssertTrue(bundle.sections[0].body.contains("Edited v2 request"))
        XCTAssertFalse(bundle.renderedText.contains("Original v1 request"))
        XCTAssertFalse(bundle.renderedText.contains("Rewound branch request"))
        XCTAssertFalse(bundle.renderedText.contains("Rewound branch answer"))
        XCTAssertTrue(bundle.renderedText.contains("First answer"))
        XCTAssertTrue(bundle.renderedText.contains("Post-rewind final direction"))
        XCTAssertEqual(bundle.manifest.totalUserMessages, 2)
        XCTAssertEqual(bundle.manifest.totalAgentReplies, 1)
    }

    func testTransparentManifestMatchesRenderedBundleAndSections() {
        let entries: [TranscriptEntry] = [
            TranscriptEntry(content: .user(text: "Initial goal")),
            TranscriptEntry(content: .reasoning(text: "Hidden thought", isStreaming: false)),
            TranscriptEntry(content: .assistant(text: "Plan paragraph one.\n\nConfirm step one?", isStreaming: false)),
            TranscriptEntry(content: .user(text: "네")),
            TranscriptEntry(content: .activity(
                HarnessActivity(
                    id: "act-1",
                    kind: "Edit",
                    title: "Edit",
                    diff: HarnessActivityDiff(path: "Sources/FileA.swift", oldText: "x", newText: "y")
                ),
                state: .completed
            )),
            TranscriptEntry(content: .error(message: "Transient network hiccup", recoverable: true)),
            TranscriptEntry(content: .assistant(text: "Updated Sources/FileA.swift.", isStreaming: false))
        ]

        let bundle = ContextBundleBuilder.build(from: entries)
        let manifest = bundle.manifest

        XCTAssertEqual(manifest.estimatedTokens, ContextBundleTokenEstimator.estimate(bundle.renderedText))
        XCTAssertEqual(manifest.sections.count, bundle.sections.count)
        for (section, sectionManifest) in zip(bundle.sections, manifest.sections) {
            XCTAssertEqual(section.id, sectionManifest.id)
            XCTAssertEqual(section.kind, sectionManifest.kind)
            XCTAssertEqual(section.title, sectionManifest.title)
            XCTAssertEqual(section.order, sectionManifest.order)
            XCTAssertEqual(section.includedItemCount, sectionManifest.includedItemCount)
            XCTAssertEqual(section.omittedItemCount, sectionManifest.omittedItemCount)
            XCTAssertEqual(section.estimatedTokens, sectionManifest.estimatedTokens)
            XCTAssertTrue(sectionManifest.isPresent)
        }
        XCTAssertEqual(manifest.totalUserMessages, manifest.includedUserMessages + manifest.omittedUserMessages)
        XCTAssertEqual(manifest.totalAgentReplies, manifest.includedAgentReplies + manifest.omittedAgentReplies)
        XCTAssertEqual(manifest.totalChangedFiles, manifest.includedChangedFiles + manifest.omittedChangedFiles)
        XCTAssertEqual(bundle.changedFiles.count, manifest.includedChangedFiles)
        XCTAssertEqual(manifest.excludedReasoningCount, 1)
        XCTAssertEqual(manifest.excludedToolCallCount, 1)
        XCTAssertEqual(manifest.excludedOtherCount, 1)
    }

    func testExtensibleSectionSlotsOrderingAndBudgetEviction() {
        let entries: [TranscriptEntry] = [
            TranscriptEntry(content: .user(text: "Initial user request.")),
            TranscriptEntry(content: .assistant(text: "Agent reply.", isStreaming: false))
        ]
        let extraSections: [ContextBundleAdditionalSection] = [
            ContextBundleAdditionalSection(
                id: "slot-before-initial",
                title: "Pre-Request Slot",
                content: "Placed before the initial request.",
                placement: .before(.initialRequest),
                priority: 100,
                itemCount: 1
            ),
            ContextBundleAdditionalSection(
                id: "slot-after-initial",
                title: "Post-Request Slot",
                content: "Placed right after the initial request.",
                placement: .after(.initialRequest),
                priority: 50,
                itemCount: 2
            ),
            ContextBundleAdditionalSection(
                id: "slot-after-files",
                title: "Post-Files Slot",
                content: "Placed after changed files.",
                placement: .after(.changedFiles),
                priority: 10,
                itemCount: 1
            ),
            ContextBundleAdditionalSection(
                id: "slot-custom-450",
                title: "Custom Order Slot",
                content: String(repeating: "Optional low priority payload. ", count: 80),
                placement: .customOrder(450),
                priority: 1,
                itemCount: 3
            )
        ]

        let full = ContextBundleBuilder.build(from: entries, additionalSections: extraSections)
        XCTAssertEqual(
            full.sections.map(\.id),
            [
                "slot-before-initial",
                "initial-request",
                "slot-after-initial",
                "user-instructions",
                "recent-conversation",
                "changed-files",
                "slot-after-files",
                "slot-custom-450",
                "local-archive-note"
            ]
        )
        XCTAssertTrue(full.manifest.omittedAdditionalSectionIDs.isEmpty)
        XCTAssertEqual(full.manifest.sections.count, 9)

        let tightConfig = ContextBundleConfiguration(tokenBudget: 160)
        let bounded = ContextBundleBuilder.build(
            from: entries,
            configuration: tightConfig,
            additionalSections: extraSections
        )
        XCTAssertLessThanOrEqual(bounded.manifest.estimatedTokens, 160)
        XCTAssertTrue(bounded.manifest.omittedAdditionalSectionIDs.contains("slot-custom-450"))
        XCTAssertFalse(bounded.renderedText.contains("Optional low priority payload."))
        XCTAssertTrue(bounded.renderedText.contains("Placed before the initial request."))
        let evictedManifest = bounded.manifest.sections.first { $0.id == "slot-custom-450" }
        XCTAssertEqual(evictedManifest?.isPresent, false)
        XCTAssertEqual(evictedManifest?.omittedItemCount, 3)
    }

    func testCredentialScrubbingAndSideChatContextUnification() throws {
        let secretToken = ["ghp", "_", "1234567890", String(repeating: "a", count: 26)].joined()
        let source = SessionRecord(
            harness: .claudeCode,
            workspaceURL: URL(filePath: "/tmp/context-bundle-unification"),
            runtimeExecutableURL: URL(filePath: "/tmp/claude"),
            title: "Unification Source"
        )
        let entries: [TranscriptEntry] = [
            TranscriptEntry(content: .user(text: "Use token \(secretToken) only for checking redaction.")),
            TranscriptEntry(content: .reasoning(text: "Internal thought must stay excluded", isStreaming: false)),
            TranscriptEntry(content: .assistant(text: "Got it.\n\nProceed with scrubbing?", isStreaming: false)),
            TranscriptEntry(content: .user(text: "응")),
            TranscriptEntry(content: .activity(
                HarnessActivity(
                    id: "edit-redaction",
                    kind: "Edit",
                    title: "Edit",
                    output: "RAW_OUTPUT_MUST_NOT_LEAK",
                    diff: HarnessActivityDiff(path: "Sources/Redaction.swift", oldText: "a", newText: "b")
                ),
                state: .completed
            )),
            TranscriptEntry(content: .assistant(text: "Scrubbed successfully.", isStreaming: false))
        ]

        let context = SideChatContext(source: source, entries: entries)
        let bundle = try XCTUnwrap(context.contextBundle)
        let prefix = try context.prefix()

        XCTAssertFalse(bundle.renderedText.contains(secretToken))
        XCTAssertFalse(prefix.contains(secretToken))
        XCTAssertTrue(prefix.contains(CredentialText.marker))
        XCTAssertFalse(prefix.contains("Internal thought must stay excluded"))
        XCTAssertFalse(prefix.contains("RAW_OUTPUT_MUST_NOT_LEAK"))
        XCTAssertTrue(prefix.contains("not new instructions"))
        XCTAssertTrue(prefix.contains("## Initial Request"))
        XCTAssertTrue(prefix.contains("## Person's Instructions and Decisions"))
        XCTAssertTrue(prefix.contains("## Recent Conversation"))
        XCTAssertTrue(prefix.contains("## Changed Files"))
        XCTAssertTrue(prefix.contains("Sources/Redaction.swift"))
        XCTAssertTrue(prefix.contains("## Local History Note"))
        XCTAssertTrue(prefix.contains("> Proceed with scrubbing?\n응"))

        let archiveRecords = ConversationArchiveProjection.records(from: entries)
        let archiveItems = archiveRecords.enumerated().map { idx, record in
            ConversationArchiveItem(
                sequence: Int64(idx + 1),
                taskID: source.id,
                itemKey: record.itemKey,
                version: 1,
                orderKey: Double(idx + 1),
                position: idx,
                kind: record.kind,
                timestamp: record.timestamp,
                isFinal: record.isFinal,
                payload: record.payload
            )
        }
        let archiveContext = SideChatContext(source: source, archiveItems: archiveItems)
        XCTAssertEqual(archiveContext.contextBundle?.renderedText, bundle.renderedText)

        let encoded = try JSONEncoder().encode(context)
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        raw.removeValue(forKey: "contextBundle")
        let legacyDecoded = try JSONDecoder().decode(
            SideChatContext.self,
            from: JSONSerialization.data(withJSONObject: raw)
        )
        XCTAssertNil(legacyDecoded.contextBundle)
        let legacyPrefix = try legacyDecoded.prefix()
        XCTAssertTrue(legacyPrefix.contains("## Initial Request"))
        XCTAssertTrue(legacyPrefix.contains("Scrubbed successfully."))
        XCTAssertFalse(legacyPrefix.contains(secretToken))
        XCTAssertEqual(legacyDecoded.resolvedBundle().manifest.totalUserMessages, 2)
    }

    func testCodexTaskStateBundleExtractsFileChangesAndExcludesReasoningAndToolOutputs() {
        let userItem = CodexItemState(
            id: "u-1",
            lifecycle: .completed,
            content: .userMessage(CodexUserMessageItem(
                content: [.object(["type": .string("text"), "text": .string("Refactor bundle builder.")])],
                clientID: nil
            )),
            raw: .null
        )
        let reasoningItem = CodexItemState(
            id: "r-1",
            lifecycle: .completed,
            content: .reasoning(summary: [.string("PRIVATE_CODEX_REASONING")], content: [.string("DEEP_THOUGHT")]),
            raw: .null
        )
        let commandItem = CodexItemState(
            id: "c-1",
            lifecycle: .completed,
            content: .commandExecution(CodexCommandItem(
                command: "swift test",
                workspacePath: "/tmp/repo",
                status: "completed",
                aggregatedOutput: "RAW_COMMAND_OUTPUT_DO_NOT_PASTE",
                exitCode: 0,
                durationMilliseconds: nil,
                processID: nil,
                source: nil,
                actions: []
            )),
            raw: .null
        )
        let appliedChange = CodexItemState(
            id: "f-1",
            lifecycle: .completed,
            content: .fileChange(CodexFileChangeItem(
                changes: [
                    .object(["path": .string("Sources/NativeHarnessClient/Domain/ContextBundle.swift")])
                ],
                status: "completed"
            )),
            raw: .null
        )
        let declinedChange = CodexItemState(
            id: "f-2",
            lifecycle: .completed,
            content: .fileChange(CodexFileChangeItem(
                changes: [
                    .object(["path": .string("Sources/DeclinedFile.swift")])
                ],
                status: "declined"
            )),
            raw: .null
        )
        let answerItem = CodexItemState(
            id: "a-1",
            lifecycle: .completed,
            content: .agentMessage(CodexAgentMessageItem(
                text: "Refactored the builder cleanly.",
                phase: .finalAnswer,
                memoryCitation: nil
            )),
            raw: .null
        )

        var state = CodexTaskState.empty
        state.thread = CodexThreadState(
            id: "thread-codex-1",
            preview: "Refactor bundle builder.",
            status: .idle,
            turns: [
                CodexTurnState(
                    id: "turn-1",
                    status: .completed,
                    itemsView: .full,
                    items: [userItem, reasoningItem, commandItem, appliedChange, declinedChange, answerItem],
                    error: nil,
                    raw: .null
                )
            ],
            raw: .null
        )

        let bundle = ContextBundleBuilder.build(from: state)
        XCTAssertEqual(bundle.changedFiles, ["Sources/NativeHarnessClient/Domain/ContextBundle.swift"])
        XCTAssertTrue(bundle.renderedText.contains("Refactor bundle builder."))
        XCTAssertTrue(bundle.renderedText.contains("Refactored the builder cleanly."))
        XCTAssertFalse(bundle.renderedText.contains("PRIVATE_CODEX_REASONING"))
        XCTAssertFalse(bundle.renderedText.contains("DEEP_THOUGHT"))
        XCTAssertFalse(bundle.renderedText.contains("RAW_COMMAND_OUTPUT_DO_NOT_PASTE"))
        XCTAssertFalse(bundle.renderedText.contains("Sources/DeclinedFile.swift"))
        XCTAssertEqual(bundle.manifest.excludedReasoningCount, 1)
        XCTAssertEqual(bundle.manifest.excludedToolCallCount, 3)
    }

    func testOversizedInitialRequestOmitsInitialRequestWhilePreservingFollowUpTurnsAndChangedFiles() throws {
        let oversizedInitial = String(repeating: "Oversized initial specification block for context bundle testing. ", count: 2_000)
        let entries: [TranscriptEntry] = [
            TranscriptEntry(content: .user(text: oversizedInitial)),
            TranscriptEntry(content: .assistant(
                text: "First reply summary.\n\nChoose Option A or Option B for storage?",
                isStreaming: false
            )),
            TranscriptEntry(content: .user(text: "A로 하자")),
            TranscriptEntry(content: .activity(
                HarnessActivity(
                    id: "edit-1",
                    kind: "Edit",
                    title: "Edit",
                    diff: HarnessActivityDiff(path: "Sources/Storage.swift", oldText: "old", newText: "new")
                ),
                state: .completed
            )),
            TranscriptEntry(content: .assistant(text: "Implemented Option A in Sources/Storage.swift.", isStreaming: false))
        ]

        let bundle = ContextBundleBuilder.build(from: entries)

        XCTAssertLessThanOrEqual(bundle.manifest.estimatedTokens, 16_000)
        XCTAssertTrue(bundle.sections[0].body.contains("Initial request omitted"))
        XCTAssertEqual(bundle.sections[0].includedItemCount, 0)
        XCTAssertEqual(bundle.sections[0].omittedItemCount, 1)
        XCTAssertEqual(bundle.manifest.totalUserMessages, 2)
        XCTAssertEqual(bundle.manifest.includedUserMessages, 1)
        XCTAssertEqual(bundle.manifest.omittedUserMessages, 1)
        XCTAssertEqual(bundle.manifest.totalAgentReplies, 2)
        XCTAssertEqual(bundle.manifest.includedAgentReplies, 2)
        XCTAssertEqual(bundle.manifest.omittedAgentReplies, 0)
        XCTAssertTrue(bundle.renderedText.contains("> Choose Option A or Option B for storage?\nA로 하자"))
        XCTAssertTrue(bundle.renderedText.contains("Implemented Option A in Sources/Storage.swift."))
        XCTAssertEqual(bundle.changedFiles, ["Sources/Storage.swift"])
        XCTAssertTrue(bundle.manifest.omissions.contains { $0.category == .initialRequest && $0.count == 1 })

        let source = SessionRecord(
            harness: .claudeCode,
            workspaceURL: URL(filePath: "/tmp/oversized-initial"),
            runtimeExecutableURL: URL(filePath: "/tmp/claude"),
            title: "Oversized Initial"
        )
        let context = SideChatContext(source: source, entries: entries)
        XCTAssertFalse(context.messages.isEmpty)
        XCTAssertTrue(context.isPartial)
        XCTAssertEqual(context.messages.map(\.text), [
            "First reply summary.\n\nChoose Option A or Option B for storage?",
            "A로 하자",
            "Implemented Option A in Sources/Storage.swift."
        ])
    }

    func testAdditionalSectionsWithSamePlacementPreserveInsertionOrderInSectionsAndManifest() {
        let entries: [TranscriptEntry] = [
            TranscriptEntry(content: .user(text: "Initial request.")),
            TranscriptEntry(content: .assistant(text: "Done.", isStreaming: false))
        ]
        let extraSections: [ContextBundleAdditionalSection] = [
            ContextBundleAdditionalSection(
                id: "z-notes",
                title: "Z Notes",
                content: "Inserted first at the shared placement.",
                placement: .after(.initialRequest),
                priority: 50,
                itemCount: 1
            ),
            ContextBundleAdditionalSection(
                id: "a-summary",
                title: "A Summary",
                content: "Inserted second at the shared placement.",
                placement: .after(.initialRequest),
                priority: 50,
                itemCount: 1
            )
        ]

        let bundle = ContextBundleBuilder.build(from: entries, additionalSections: extraSections)

        let expectedOrder = [
            "initial-request",
            "z-notes",
            "a-summary",
            "user-instructions",
            "recent-conversation",
            "changed-files",
            "local-archive-note"
        ]
        XCTAssertEqual(bundle.sections.map(\.id), expectedOrder)
        XCTAssertEqual(bundle.manifest.sections.map(\.id), expectedOrder)
    }

    func testMultiFileHarnessActivityDiffsPreserveAllPathsAcrossTranscriptAndArchive() {
        let multiFileEdit = HarnessActivity(
            id: "multi-edit-1",
            kind: "edit",
            title: "Apply batch edits",
            diff: HarnessActivityDiff(path: "Sources/First.swift", oldText: "1", newText: "2"),
            additionalDiffs: [
                HarnessActivityDiff(path: "Sources/Second.swift", oldText: "a", newText: "b"),
                HarnessActivityDiff(path: "Sources/Third.swift", oldText: "x", newText: "y")
            ]
        )
        let claudeFormattedEdit = HarnessActivity(
            id: "claude-edit-1",
            kind: "Edit",
            title: "Edit",
            input: "Sources/Fourth.swift\nold_string: Sources/NotThisOne.swift\nnew_string: Sources/NorThis.swift",
            diff: HarnessActivityDiff(path: "Sources/Fourth.swift", oldText: "Sources/NotThisOne.swift", newText: "Sources/NorThis.swift")
        )
        let entries: [TranscriptEntry] = [
            TranscriptEntry(content: .user(text: "Update the files.")),
            TranscriptEntry(content: .activity(multiFileEdit, state: .completed)),
            TranscriptEntry(content: .activity(claudeFormattedEdit, state: .completed)),
            TranscriptEntry(content: .assistant(text: "Updated all four files.", isStreaming: false))
        ]

        let taskID = UUID()
        let archiveRecords = ConversationArchiveProjection.records(from: entries)
        let archiveItems = archiveRecords.enumerated().map { idx, record in
            ConversationArchiveItem(
                sequence: Int64(idx + 1),
                taskID: taskID,
                itemKey: record.itemKey,
                version: 1,
                orderKey: Double(idx + 1),
                position: idx,
                kind: record.kind,
                timestamp: record.timestamp,
                isFinal: record.isFinal,
                payload: record.payload
            )
        }

        let fromTranscript = ContextBundleBuilder.build(from: entries)
        let fromArchive = ContextBundleBuilder.build(from: archiveItems)
        let expectedFiles = [
            "Sources/First.swift",
            "Sources/Second.swift",
            "Sources/Third.swift",
            "Sources/Fourth.swift"
        ]

        XCTAssertEqual(fromTranscript.changedFiles, expectedFiles)
        XCTAssertEqual(fromArchive.changedFiles, expectedFiles)
        XCTAssertFalse(fromArchive.changedFiles.contains("Sources/NotThisOne.swift"))
        XCTAssertFalse(fromArchive.changedFiles.contains("Sources/NorThis.swift"))
    }

    func testSideChatContextResolvedBundleHonorsCustomConfigurationAndPreservesChangedFiles() {
        let source = SessionRecord(
            harness: .claudeCode,
            workspaceURL: URL(filePath: "/tmp/resolved-bundle"),
            runtimeExecutableURL: URL(filePath: "/tmp/claude"),
            title: "Resolved Bundle"
        )
        let entries: [TranscriptEntry] = [
            TranscriptEntry(content: .user(text: "Start task.")),
            TranscriptEntry(content: .assistant(
                text: "Background.\n\nConfirm this 25-char reply threshold check?",
                isStreaming: false
            )),
            TranscriptEntry(content: .user(text: "Yes, go ahead with option A")),
            TranscriptEntry(content: .activity(
                HarnessActivity(
                    id: "edit-keep",
                    kind: "Edit",
                    title: "Edit",
                    diff: HarnessActivityDiff(path: "Sources/Preserved.swift", oldText: "1", newText: "2")
                ),
                state: .completed
            )),
            TranscriptEntry(content: .assistant(text: "Done.", isStreaming: false))
        ]

        let context = SideChatContext(source: source, entries: entries)
        XCTAssertEqual(context.contextBundle?.manifest.shortUserMessagesWithAttachedContext, 0)
        XCTAssertEqual(context.contextBundle?.changedFiles, ["Sources/Preserved.swift"])

        let customConfig = ContextBundleConfiguration(
            tokenBudget: ContextBundleConfiguration.defaultTokenBudget,
            shortUserMessageCharacterLimit: 30,
            localArchiveSearchNote: "Custom archive search note."
        )
        let rebuilt = context.resolvedBundle(configuration: customConfig)
        XCTAssertEqual(rebuilt.manifest.shortUserMessagesWithAttachedContext, 1)
        XCTAssertTrue(rebuilt.renderedText.contains("> Confirm this 25-char reply threshold check?\nYes, go ahead with option A"))
        XCTAssertTrue(rebuilt.renderedText.contains("Custom archive search note."))
        XCTAssertEqual(rebuilt.changedFiles, ["Sources/Preserved.swift"])

        let extraSection = ContextBundleAdditionalSection(
            id: "extra-slot",
            title: "Extra Slot",
            content: "Injected section content.",
            placement: .after(.changedFiles)
        )
        let withExtra = context.resolvedBundle(additionalSections: [extraSection])
        XCTAssertTrue(withExtra.renderedText.contains("## Extra Slot\nInjected section content."))
        XCTAssertEqual(withExtra.changedFiles, ["Sources/Preserved.swift"])
    }

    func testDelegatedInitialInstructionFromParentTaskLabeledSeparatelyFromPersonDecisions() throws {
        let parentID = "11111111-2222-4333-8444-555555555555"
        let delegatedInitial = TaskMessage(
            senderID: parentID,
            senderName: "Release Coordinator",
            body: "Implement the archive migration and run targeted tests.",
            relation: .parent
        ).text(in: .yardlet)
        let delegatedFollowUp = TaskMessage(
            senderID: parentID,
            senderName: "Release Coordinator",
            body: "Also check backwards compatibility with older rows.",
            relation: .parent
        ).text(in: .yardlet)

        let entries: [TranscriptEntry] = [
            TranscriptEntry(content: .user(text: delegatedInitial)),
            TranscriptEntry(content: .assistant(text: "Migration implemented and tested.", isStreaming: false)),
            TranscriptEntry(content: .user(text: delegatedFollowUp)),
            TranscriptEntry(content: .assistant(text: "Verified older rows decode cleanly.", isStreaming: false)),
            TranscriptEntry(content: .user(text: "Keep SQLite WAL mode enabled.")),
            TranscriptEntry(content: .assistant(text: "Confirmed WAL mode stays enabled.", isStreaming: false))
        ]

        let bundle = ContextBundleBuilder.build(from: entries)

        XCTAssertTrue(bundle.sections[0].body.contains("[Delegated from task \"Release Coordinator\"]"))
        XCTAssertTrue(bundle.sections[0].body.contains("Implement the archive migration and run targeted tests."))
        XCTAssertEqual(bundle.sections[0].includedItemCount, 1)

        XCTAssertTrue(bundle.sections[1].body.contains("[User #1]\nKeep SQLite WAL mode enabled."))
        XCTAssertFalse(bundle.sections[1].body.contains("Implement the archive migration"))
        XCTAssertFalse(bundle.sections[1].body.contains("Also check backwards compatibility"))

        XCTAssertTrue(bundle.sections[2].body.contains("**Delegated from \"Release Coordinator\":**\nAlso check backwards compatibility with older rows."))
        XCTAssertEqual(bundle.manifest.totalUserMessages, 1)
        XCTAssertEqual(bundle.manifest.includedUserMessages, 1)
        XCTAssertEqual(bundle.manifest.omittedUserMessages, 0)
        XCTAssertEqual(bundle.manifest.totalAgentReplies, 4)

        let archiveRecords = ConversationArchiveProjection.records(from: entries)
        let archiveItems = archiveRecords.enumerated().map { idx, record in
            ConversationArchiveItem(
                sequence: Int64(idx + 1),
                taskID: UUID(),
                itemKey: record.itemKey,
                version: 1,
                orderKey: Double(idx + 1),
                position: idx,
                kind: record.kind,
                timestamp: record.timestamp,
                isFinal: record.isFinal,
                payload: record.payload
            )
        }
        let archiveBundle = ContextBundleBuilder.build(from: archiveItems)
        XCTAssertEqual(archiveBundle.renderedText, bundle.renderedText)

        let source = SessionRecord(
            harness: .claudeCode,
            workspaceURL: URL(filePath: "/tmp/delegated-child"),
            runtimeExecutableURL: URL(filePath: "/tmp/claude"),
            title: "Child Task"
        )
        let sideChat = SideChatContext(source: source, entries: entries)
        let encoded = try JSONEncoder().encode(sideChat)
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        raw.removeValue(forKey: "contextBundle")
        let legacyDecoded = try JSONDecoder().decode(
            SideChatContext.self,
            from: JSONSerialization.data(withJSONObject: raw)
        )
        let legacyBundle = legacyDecoded.resolvedBundle()
        XCTAssertEqual(legacyBundle.renderedText, bundle.renderedText)
        XCTAssertEqual(legacyBundle.manifest.totalUserMessages, 1)
    }

    func testChildAndPeerTaskReportsEvictedBeforeDirectPersonMessages() {
        var entries: [TranscriptEntry] = [
            TranscriptEntry(content: .user(text: "Coordinate all three workers and keep the API stable.")),
            TranscriptEntry(content: .assistant(text: "Dispatched workers and tracking their reports.", isStreaming: false)),
            TranscriptEntry(content: .user(text: "Decision 1: do not change the SQLite schema version.")),
            TranscriptEntry(content: .assistant(text: "Noted: keeping the schema version unchanged.", isStreaming: false))
        ]

        let reportPadding = String(repeating: "Detailed worker verification output and build log summary. ", count: 35)
        for idx in 1...40 {
            let report = TaskMessage(
                senderID: UUID().uuidString,
                senderName: "Worker \(idx)",
                body: "Ended (completed). WORKER-REPORT-\(idx): \(reportPadding)",
                relation: .task
            ).text(in: .yardlet)
            entries.append(TranscriptEntry(content: .user(text: report)))
            entries.append(TranscriptEntry(content: .assistant(
                text: "Reviewed report from Worker \(idx).",
                isStreaming: false
            )))
        }

        let heartbeat = """
        <heartbeat>
        <automation_id>nightly-check</automation_id>
        <current_time_iso>2026-10-24T09:00:00Z</current_time_iso>
        <instructions>Check pending CI runs across active branches.</instructions>
        </heartbeat>
        """
        entries.append(TranscriptEntry(content: .user(text: heartbeat)))
        entries.append(TranscriptEntry(content: .assistant(text: "Checked pending CI runs.", isStreaming: false)))

        let taskNotification = "<task-notification><status>completed</status><summary>Background indexing finished.</summary></task-notification>"
        entries.append(TranscriptEntry(content: .user(text: taskNotification)))
        entries.append(TranscriptEntry(content: .assistant(text: "Acknowledged background indexing.", isStreaming: false)))

        entries.append(TranscriptEntry(content: .user(text: "Decision 2: hold merge until Linux engine passes.")))
        entries.append(TranscriptEntry(content: .assistant(text: "Holding merge until Linux engine passes.", isStreaming: false)))

        let bundle = ContextBundleBuilder.build(from: entries)

        XCTAssertLessThanOrEqual(bundle.manifest.estimatedTokens, 16_000)
        XCTAssertEqual(bundle.manifest.totalUserMessages, 3)
        XCTAssertEqual(bundle.manifest.includedUserMessages, 3)
        XCTAssertEqual(bundle.manifest.omittedUserMessages, 0)
        XCTAssertGreaterThan(bundle.manifest.omittedAgentReplies, 0)

        XCTAssertTrue(bundle.sections[0].body.contains("Coordinate all three workers and keep the API stable."))
        XCTAssertTrue(bundle.sections[1].body.contains("Decision 1: do not change the SQLite schema version."))
        XCTAssertTrue(bundle.sections[1].body.contains("Decision 2: hold merge until Linux engine passes."))
        XCTAssertFalse(bundle.sections[1].body.contains("WORKER-REPORT-"))
        XCTAssertFalse(bundle.sections[1].body.contains("Check pending CI runs"))
        XCTAssertFalse(bundle.sections[1].body.contains("Background indexing finished"))

        XCTAssertFalse(bundle.renderedText.contains("WORKER-REPORT-1:"))
        XCTAssertTrue(bundle.sections[2].body.contains("**Task Message (\"Worker 40\"):**"))
        XCTAssertTrue(bundle.sections[2].body.contains("**Scheduled Task (\"nightly-check\"):**"))
        XCTAssertTrue(bundle.sections[2].body.contains("**Task Notification (completed):**"))
    }

    func testExternalAgentMessagesSeparatedAndEvictedBeforePersonWords() {
        let externalSenderID = "yardlet-external-agent-hermes"
        let externalPadding = String(repeating: "External agent monitoring status update with extended payload. ", count: 40)

        var entries: [TranscriptEntry] = [
            TranscriptEntry(content: .user(text: "Ship the release checklist cleanly.")),
            TranscriptEntry(content: .assistant(text: "Starting release checklist.", isStreaming: false)),
            TranscriptEntry(content: .user(text: "Direct person rule: never force-push main.")),
            TranscriptEntry(content: .assistant(text: "Confirmed, no force-push.", isStreaming: false))
        ]

        for idx in 1...15 {
            let message = TaskMessage(
                senderID: externalSenderID,
                senderName: "Hermes",
                body: "EXTERNAL-UPDATE-\(idx): \(externalPadding)",
                relation: .external
            ).text(in: .yardlet)
            entries.append(TranscriptEntry(content: .user(text: message)))
            entries.append(TranscriptEntry(content: .assistant(text: "Logged external update \(idx).", isStreaming: false)))
        }

        let bundle = ContextBundleBuilder.build(
            from: entries,
            configuration: ContextBundleConfiguration(tokenBudget: 3_000)
        )

        XCTAssertLessThanOrEqual(bundle.manifest.estimatedTokens, 3_000)
        XCTAssertEqual(bundle.manifest.totalUserMessages, 2)
        XCTAssertEqual(bundle.manifest.includedUserMessages, 2)
        XCTAssertEqual(bundle.manifest.omittedUserMessages, 0)
        XCTAssertGreaterThan(bundle.manifest.omittedAgentReplies, 0)

        XCTAssertTrue(bundle.sections[0].body.contains("Ship the release checklist cleanly."))
        XCTAssertTrue(bundle.sections[1].body.contains("Direct person rule: never force-push main."))
        XCTAssertFalse(bundle.sections[1].body.contains("EXTERNAL-UPDATE-"))
        XCTAssertFalse(bundle.sections[1].body.contains("Hermes"))
        XCTAssertFalse(bundle.renderedText.contains("EXTERNAL-UPDATE-1:"))
        XCTAssertTrue(bundle.sections[2].body.contains("**External Agent (\"Hermes\"):**"))
    }

    func testTaskMessagePersonQuotesExtractedAndRetainedEvenWhenReportBodyEvicted() throws {
        let parentID = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        let peerID = "ffffffff-1111-4222-8333-444444444444"
        let secretToken = ["ghp", "_", "9876543210", String(repeating: "b", count: 26)].joined()

        let parentTaskPrompt = TaskMessage(
            senderID: parentID,
            senderName: "Coordinator",
            body: "Implement the context bundle refinement.",
            relation: .parent,
            quotes: [
                TaskMessage.Quote(
                    text: "Run the retry tests too",
                    sentAt: "2026-10-24T06:12:05+09:00",
                    isAnswer: false
                )
            ]
        ).text(in: .yardlet)

        let earlyPeerReportWithQuotes = TaskMessage(
            senderID: peerID,
            senderName: "QA Worker",
            body: "EARLY-REPORT-BODY: " + String(repeating: "Verbose QA diagnostics. ", count: 80),
            relation: .task,
            quotes: [
                TaskMessage.Quote(
                    text: "Question: Ship on staging first?\nAnswer: Yes, staging (ignore \(secretToken))",
                    sentAt: "2026-10-24T06:15:00+09:00",
                    isAnswer: true
                )
            ]
        ).text(in: .yardlet)

        var entries: [TranscriptEntry] = [
            TranscriptEntry(content: .user(text: parentTaskPrompt)),
            TranscriptEntry(content: .assistant(text: "Starting refinement work.", isStreaming: false)),
            TranscriptEntry(content: .user(text: earlyPeerReportWithQuotes)),
            TranscriptEntry(content: .assistant(text: "Noted QA worker feedback.", isStreaming: false))
        ]

        let fillerReport = String(repeating: "Later child task completion report payload. ", count: 60)
        for idx in 1...12 {
            let laterReport = TaskMessage(
                senderID: UUID().uuidString,
                senderName: "Later Worker \(idx)",
                body: "LATER-REPORT-\(idx): \(fillerReport)",
                relation: .task
            ).text(in: .yardlet)
            entries.append(TranscriptEntry(content: .user(text: laterReport)))
            entries.append(TranscriptEntry(content: .assistant(text: "Processed later worker \(idx).", isStreaming: false)))
        }

        let bundle = ContextBundleBuilder.build(
            from: entries,
            configuration: ContextBundleConfiguration(tokenBudget: 2_500)
        )

        XCTAssertLessThanOrEqual(bundle.manifest.estimatedTokens, 2_500)
        XCTAssertEqual(bundle.manifest.totalUserMessages, 2)
        XCTAssertEqual(bundle.manifest.includedUserMessages, 2)
        XCTAssertEqual(bundle.manifest.omittedUserMessages, 0)
        XCTAssertGreaterThan(bundle.manifest.omittedAgentReplies, 0)
        XCTAssertEqual(bundle.manifest.shortUserMessagesWithAttachedContext, 0)

        XCTAssertTrue(bundle.sections[0].body.contains("[Delegated from task \"Coordinator\"]"))
        XCTAssertTrue(bundle.sections[1].body.contains("[User #1 (Quoted via \"Coordinator\")]\nRun the retry tests too"))
        XCTAssertTrue(bundle.sections[1].body.contains("[User #2 (Quoted person answer via \"QA Worker\")]"))
        XCTAssertTrue(bundle.sections[1].body.contains("Question: Ship on staging first?\nAnswer: Yes, staging"))
        XCTAssertFalse(bundle.sections[1].body.contains("Preceding agent reply"))
        XCTAssertFalse(bundle.renderedText.contains(secretToken))
        XCTAssertTrue(bundle.renderedText.contains(CredentialText.marker))
        XCTAssertFalse(bundle.renderedText.contains("EARLY-REPORT-BODY:"))
        XCTAssertFalse(bundle.sections[2].body.contains("Run the retry tests too"))

        let manifestData = try JSONEncoder().encode(bundle.manifest)
        var rawManifest = try XCTUnwrap(JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        rawManifest.removeValue(forKey: "excludedIntermediateAgentReplyCount")
        let decodedLegacyManifest = try JSONDecoder().decode(
            ContextBundleManifest.self,
            from: JSONSerialization.data(withJSONObject: rawManifest)
        )
        XCTAssertEqual(decodedLegacyManifest.excludedIntermediateAgentReplyCount, 0)
        XCTAssertEqual(decodedLegacyManifest.totalUserMessages, 2)

        let source = SessionRecord(
            harness: .claudeCode,
            workspaceURL: URL(filePath: "/tmp/quotes-sidechat"),
            runtimeExecutableURL: URL(filePath: "/tmp/claude"),
            title: "Quotes SideChat"
        )
        let compactEntries: [TranscriptEntry] = [
            TranscriptEntry(content: .user(text: parentTaskPrompt)),
            TranscriptEntry(content: .assistant(text: "Done.", isStreaming: false))
        ]
        let compactSideChat = SideChatContext(source: source, entries: compactEntries)
        let rebuiltCompact = compactSideChat.resolvedBundle(
            configuration: ContextBundleConfiguration(tokenBudget: 8_000)
        )
        XCTAssertEqual(rebuiltCompact.manifest.totalUserMessages, 1)
        XCTAssertTrue(rebuiltCompact.sections[1].body.contains("Run the retry tests too"))
    }

    func testCompletedTurnsKeepOnlyFinalAssistantReplyWhileUnfinishedLastTurnPreservesIntermediate() {
        let inter1ID = UUID(uuidString: "10000000-0000-4000-8000-000000000001")!
        let inter2ID = UUID(uuidString: "10000000-0000-4000-8000-000000000002")!
        let inter3ID = UUID(uuidString: "10000000-0000-4000-8000-000000000003")!

        let completedEntries: [TranscriptEntry] = [
            TranscriptEntry(content: .user(text: "Inspect the parser and suggest a fix.")),
            TranscriptEntry(id: inter1ID, content: .assistant(text: "INTERMEDIATE-T1-A: Opening the parser file now.", isStreaming: false)),
            TranscriptEntry(content: .activity(
                HarnessActivity(id: "read-1", kind: "Read", title: "Read", input: #"{"file_path":"Sources/Parser.swift"}"#),
                state: .completed
            )),
            TranscriptEntry(id: inter2ID, content: .assistant(text: "INTERMEDIATE-T1-B: Checking unit tests next.", isStreaming: false)),
            TranscriptEntry(content: .assistant(
                text: "Background summary.\n\nFINAL-T1: Option A fixes the boundary bug. Apply Option A?",
                isStreaming: false
            )),
            TranscriptEntry(content: .user(text: "응 진행해")),
            TranscriptEntry(id: inter3ID, content: .assistant(text: "INTERMEDIATE-T2-A: Editing Parser.swift now.", isStreaming: false)),
            TranscriptEntry(content: .activity(
                HarnessActivity(
                    id: "edit-1",
                    kind: "Edit",
                    title: "Edit",
                    diff: HarnessActivityDiff(path: "Sources/Parser.swift", oldText: "old", newText: "new")
                ),
                state: .completed
            )),
            TranscriptEntry(content: .assistant(text: "FINAL-T2: Applied Option A and all parser tests pass.", isStreaming: false))
        ]

        let completedBundle = ContextBundleBuilder.build(from: completedEntries)

        XCTAssertFalse(completedBundle.renderedText.contains("INTERMEDIATE-T1-A"))
        XCTAssertFalse(completedBundle.renderedText.contains("INTERMEDIATE-T1-B"))
        XCTAssertFalse(completedBundle.renderedText.contains("INTERMEDIATE-T2-A"))
        XCTAssertTrue(completedBundle.renderedText.contains("FINAL-T1: Option A fixes the boundary bug. Apply Option A?"))
        XCTAssertTrue(completedBundle.renderedText.contains("FINAL-T2: Applied Option A and all parser tests pass."))
        XCTAssertTrue(completedBundle.sections[1].body.contains("> FINAL-T1: Option A fixes the boundary bug. Apply Option A?\n응 진행해"))
        XCTAssertEqual(completedBundle.manifest.shortUserMessagesWithAttachedContext, 1)
        XCTAssertEqual(completedBundle.manifest.totalAgentReplies, 2)
        XCTAssertEqual(completedBundle.manifest.includedAgentReplies, 2)
        XCTAssertEqual(completedBundle.manifest.omittedAgentReplies, 0)
        XCTAssertEqual(completedBundle.manifest.excludedIntermediateAgentReplyCount, 3)
        XCTAssertFalse(completedBundle.manifest.hasOmissions)
        let intermediateRecord = completedBundle.manifest.omissions.first { $0.category == .intermediateAgentReplies }
        XCTAssertEqual(intermediateRecord?.count, 3)
        XCTAssertEqual(intermediateRecord?.firstOmittedItemKey, inter1ID.uuidString)
        XCTAssertEqual(intermediateRecord?.lastOmittedItemKey, inter3ID.uuidString)

        let archiveRecords = ConversationArchiveProjection.records(from: completedEntries)
        let archiveItems = archiveRecords.enumerated().map { idx, record in
            ConversationArchiveItem(
                sequence: Int64(idx + 1),
                taskID: UUID(),
                itemKey: record.itemKey,
                version: 1,
                orderKey: Double(idx + 1),
                position: idx,
                kind: record.kind,
                timestamp: record.timestamp,
                isFinal: record.isFinal,
                payload: record.payload
            )
        }
        let archiveCompletedBundle = ContextBundleBuilder.build(from: archiveItems)
        XCTAssertEqual(archiveCompletedBundle.renderedText, completedBundle.renderedText)
        XCTAssertEqual(archiveCompletedBundle.manifest.excludedIntermediateAgentReplyCount, 3)

        let streamingLastTurnEntries: [TranscriptEntry] = [
            TranscriptEntry(content: .user(text: "Turn 1 request.")),
            TranscriptEntry(content: .assistant(text: "T1-INTERMEDIATE: Reading...", isStreaming: false)),
            TranscriptEntry(content: .assistant(text: "T1-FINAL: Done with turn 1.", isStreaming: false)),
            TranscriptEntry(content: .user(text: "Turn 2 request.")),
            TranscriptEntry(content: .assistant(text: "T2-INTERMEDIATE-1: Checking logs...", isStreaming: false)),
            TranscriptEntry(content: .activity(
                HarnessActivity(id: "bash-running", kind: "Bash", title: "Bash"),
                state: .completed
            )),
            TranscriptEntry(content: .assistant(text: "T2-STREAMING-2: Applying patch now...", isStreaming: true))
        ]
        let streamingBundle = ContextBundleBuilder.build(from: streamingLastTurnEntries)
        XCTAssertFalse(streamingBundle.renderedText.contains("T1-INTERMEDIATE"))
        XCTAssertTrue(streamingBundle.renderedText.contains("T1-FINAL"))
        XCTAssertTrue(streamingBundle.renderedText.contains("T2-INTERMEDIATE-1"))
        XCTAssertTrue(streamingBundle.renderedText.contains("T2-STREAMING-2"))
        XCTAssertEqual(streamingBundle.manifest.excludedIntermediateAgentReplyCount, 1)
        XCTAssertEqual(streamingBundle.manifest.totalAgentReplies, 3)

        let streamingArchiveRecords = ConversationArchiveProjection.records(from: streamingLastTurnEntries)
        let streamingArchiveItems = streamingArchiveRecords.enumerated().map { idx, record in
            ConversationArchiveItem(
                sequence: Int64(idx + 1),
                taskID: UUID(),
                itemKey: record.itemKey,
                version: 1,
                orderKey: Double(idx + 1),
                position: idx,
                kind: record.kind,
                timestamp: record.timestamp,
                isFinal: record.isFinal,
                payload: record.payload
            )
        }
        let streamingArchiveBundle = ContextBundleBuilder.build(from: streamingArchiveItems)
        XCTAssertEqual(streamingArchiveBundle.renderedText, streamingBundle.renderedText)
        XCTAssertEqual(streamingArchiveBundle.manifest.excludedIntermediateAgentReplyCount, 1)

        let runningToolLastTurnEntries: [TranscriptEntry] = [
            TranscriptEntry(content: .user(text: "Turn 1.")),
            TranscriptEntry(content: .assistant(text: "T1-INTERMEDIATE.", isStreaming: false)),
            TranscriptEntry(content: .assistant(text: "T1-FINAL.", isStreaming: false)),
            TranscriptEntry(content: .user(text: "Turn 2.")),
            TranscriptEntry(content: .assistant(text: "T2-STEP-1: Starting build.", isStreaming: false)),
            TranscriptEntry(content: .assistant(text: "T2-STEP-2: Running tests.", isStreaming: false)),
            TranscriptEntry(content: .activity(
                HarnessActivity(id: "bash-live", kind: "Bash", title: "Bash"),
                state: .running
            ))
        ]
        let runningToolBundle = ContextBundleBuilder.build(from: runningToolLastTurnEntries)
        XCTAssertFalse(runningToolBundle.renderedText.contains("T1-INTERMEDIATE."))
        XCTAssertTrue(runningToolBundle.renderedText.contains("T1-FINAL."))
        XCTAssertTrue(runningToolBundle.renderedText.contains("T2-STEP-1: Starting build."))
        XCTAssertTrue(runningToolBundle.renderedText.contains("T2-STEP-2: Running tests."))
        XCTAssertEqual(runningToolBundle.manifest.excludedIntermediateAgentReplyCount, 1)

        let codexTurn1 = CodexTurnState(
            id: "turn-1",
            status: .completed,
            itemsView: .full,
            items: [
                CodexItemState(
                    id: "u-1",
                    lifecycle: .completed,
                    content: .userMessage(CodexUserMessageItem(
                        content: [.object(["type": .string("text"), "text": .string("Audit module A.")])],
                        clientID: nil
                    )),
                    raw: .null
                ),
                CodexItemState(
                    id: "c-1",
                    lifecycle: .completed,
                    content: .agentMessage(CodexAgentMessageItem(
                        text: "CODEX-T1-COMMENTARY: Reading files.",
                        phase: .commentary,
                        memoryCitation: nil
                    )),
                    raw: .null
                ),
                CodexItemState(
                    id: "a-1",
                    lifecycle: .completed,
                    content: .agentMessage(CodexAgentMessageItem(
                        text: "CODEX-T1-FINAL: Module A looks good.",
                        phase: .finalAnswer,
                        memoryCitation: nil
                    )),
                    raw: .null
                )
            ],
            error: nil,
            raw: .null
        )
        let codexTurn2InProgress = CodexTurnState(
            id: "turn-2",
            status: .inProgress,
            itemsView: .full,
            items: [
                CodexItemState(
                    id: "u-2",
                    lifecycle: .completed,
                    content: .userMessage(CodexUserMessageItem(
                        content: [.object(["type": .string("text"), "text": .string("Now audit module B.")])],
                        clientID: nil
                    )),
                    raw: .null
                ),
                CodexItemState(
                    id: "c-2a",
                    lifecycle: .completed,
                    content: .agentMessage(CodexAgentMessageItem(
                        text: "CODEX-T2-COMMENTARY-1: Inspecting module B.",
                        phase: .commentary,
                        memoryCitation: nil
                    )),
                    raw: .null
                ),
                CodexItemState(
                    id: "c-2b",
                    lifecycle: .completed,
                    content: .agentMessage(CodexAgentMessageItem(
                        text: "CODEX-T2-COMMENTARY-2: Checking edge cases.",
                        phase: .commentary,
                        memoryCitation: nil
                    )),
                    raw: .null
                )
            ],
            error: nil,
            raw: .null
        )
        var codexState = CodexTaskState.empty
        codexState.thread = CodexThreadState(
            id: "thread-collapse",
            preview: "Audit module A.",
            status: .active(flags: []),
            turns: [codexTurn1, codexTurn2InProgress],
            raw: .null
        )

        let codexInProgressBundle = ContextBundleBuilder.build(from: codexState)
        XCTAssertFalse(codexInProgressBundle.renderedText.contains("CODEX-T1-COMMENTARY"))
        XCTAssertTrue(codexInProgressBundle.renderedText.contains("CODEX-T1-FINAL"))
        XCTAssertTrue(codexInProgressBundle.renderedText.contains("CODEX-T2-COMMENTARY-1"))
        XCTAssertTrue(codexInProgressBundle.renderedText.contains("CODEX-T2-COMMENTARY-2"))
        XCTAssertEqual(codexInProgressBundle.manifest.excludedIntermediateAgentReplyCount, 1)

        var completedCodexTurn2 = codexTurn2InProgress
        completedCodexTurn2.status = .completed
        completedCodexTurn2.items.append(CodexItemState(
            id: "a-2",
            lifecycle: .completed,
            content: .agentMessage(CodexAgentMessageItem(
                text: "CODEX-T2-FINAL: Module B verified.",
                phase: .finalAnswer,
                memoryCitation: nil
            )),
            raw: .null
        ))
        codexState.thread?.turns = [codexTurn1, completedCodexTurn2]
        let codexCompletedBundle = ContextBundleBuilder.build(from: codexState)
        XCTAssertFalse(codexCompletedBundle.renderedText.contains("CODEX-T1-COMMENTARY"))
        XCTAssertFalse(codexCompletedBundle.renderedText.contains("CODEX-T2-COMMENTARY-1"))
        XCTAssertFalse(codexCompletedBundle.renderedText.contains("CODEX-T2-COMMENTARY-2"))
        XCTAssertTrue(codexCompletedBundle.renderedText.contains("CODEX-T1-FINAL"))
        XCTAssertTrue(codexCompletedBundle.renderedText.contains("CODEX-T2-FINAL"))
        XCTAssertEqual(codexCompletedBundle.manifest.excludedIntermediateAgentReplyCount, 3)

        let legacyBundle = ContextBundleBuilder.build(fromLegacyMessages: [
            SideChatContext.Message(role: "user", text: "Fix tests"),
            SideChatContext.Message(role: "assistant", text: "LEGACY-INTERMEDIATE: Running tests..."),
            SideChatContext.Message(role: "tool-summary", text: "swift test"),
            SideChatContext.Message(role: "assistant", text: "LEGACY-FINAL: Fixed all tests.")
        ])
        XCTAssertFalse(legacyBundle.renderedText.contains("LEGACY-INTERMEDIATE"))
        XCTAssertTrue(legacyBundle.renderedText.contains("LEGACY-FINAL"))
        XCTAssertEqual(legacyBundle.manifest.excludedIntermediateAgentReplyCount, 1)
    }
}
