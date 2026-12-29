import CSQLite
import Foundation
import XCTest
@testable import NativeHarnessClient

final class ConversationArchiveTests: XCTestCase {
    private func makeTempDatabaseURL() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-archive-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir.appending(path: "conversation-archive.sqlite3")
    }

    func testArchivesOver500ItemsAndFindsVeryFirstMessage() async throws {
        let dbURL = makeTempDatabaseURL()
        let store = SQLiteConversationArchiveStore(databaseURL: dbURL)
        let taskID = UUID()
        try await store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: taskID,
            harness: HarnessKind.claudeCode.rawValue,
            providerSessionID: "sess-650",
            enrolledReason: .started
        ))

        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        var builder = TranscriptBuilder(entries: [], limit: 500)
        let firstEntry = TranscriptEntry(
            id: UUID(),
            createdAt: baseDate,
            content: .user(text: "최초의 메시지: 외주 프로젝트 초기 요구사항과 금액을 정리합니다. alpha_origin_marker")
        )
        var allEntries: [TranscriptEntry] = [firstEntry]
        let firstRecord = ConversationArchiveProjection.record(from: firstEntry)
        _ = try await store.syncItems(
            taskID: taskID,
            items: [firstRecord],
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: baseDate
        )

        var batch: [ConversationArchiveRecordInput] = []
        for index in 1..<650 {
            let entry = TranscriptEntry(
                id: UUID(),
                createdAt: baseDate.addingTimeInterval(Double(index)),
                content: index.isMultiple(of: 2)
                    ? .user(text: "Follow-up message #\(index) about routine progress.")
                    : .assistant(text: "Assistant reply #\(index) confirming step completion.", isStreaming: false)
            )
            allEntries.append(entry)
            batch.append(ConversationArchiveProjection.record(from: entry))
        }
        _ = try await store.syncItems(
            taskID: taskID,
            items: batch,
            anchorKey: firstEntry.id.uuidString,
            droppedFromHead: 150,
            isFullSnapshot: false,
            timestamp: baseDate.addingTimeInterval(650)
        )

        builder = TranscriptBuilder(entries: allEntries, limit: 500)
        XCTAssertEqual(builder.entries.count, 500)
        XCTAssertFalse(builder.entries.contains(where: { $0.id == firstEntry.id }))

        let archived = try await store.loadItems(for: taskID)
        XCTAssertEqual(archived.count, 650)
        XCTAssertEqual(archived.first?.itemKey, firstEntry.id.uuidString)
        XCTAssertEqual(archived.first?.position, 0)
        XCTAssertFalse(archived.contains(where: { $0.kind == .revision }))

        let hits = try await store.search(ConversationArchiveSearchQuery(
            query: "alpha_origin_marker",
            scope: .task(taskID)
        ))
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].taskID, taskID)
        XCTAssertEqual(hits[0].itemKey, firstEntry.id.uuidString)
        XCTAssertEqual(hits[0].position, 0)
        XCTAssertEqual(hits[0].timestamp.timeIntervalSince1970, baseDate.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertTrue(hits[0].snippet.contains("alpha_origin_marker"))

        let korean2 = try await store.search(ConversationArchiveSearchQuery(query: "외주", scope: .task(taskID)))
        XCTAssertEqual(korean2.count, 1)
        XCTAssertEqual(korean2[0].position, 0)

        let korean3 = try await store.search(ConversationArchiveSearchQuery(query: "금액을", scope: .task(taskID)))
        XCTAssertEqual(korean3.count, 1)
        XCTAssertEqual(korean3[0].position, 0)
    }

    func testKoreanAndEnglishScopedSearchExcludesDisallowedTasks() async throws {
        let store = SQLiteConversationArchiveStore(databaseURL: makeTempDatabaseURL())
        let taskA = UUID()
        let taskB = UUID()
        let taskSecret = UUID()
        let now = Date(timeIntervalSince1970: 1_750_100_000)

        for (task, text) in [
            (taskA, "외주 계약서를 검토하고 있습니다. Swift SQLite archive search."),
            (taskB, "이번 달 청구 금액을 확정했고 " + "외주".decomposedStringWithCanonicalMapping + " 정산표를 공유했습니다."),
            (taskSecret, "비밀 외주 금액을 절대 노출하지 마세요. Swift SQLite archive search.")
        ] {
            try await store.enrollTask(ConversationArchiveTaskIdentity(
                taskID: task,
                harness: HarnessKind.codex.rawValue,
                enrolledReason: .started
            ))
            let entry = TranscriptEntry(createdAt: now, content: .user(text: text))
            _ = try await store.syncItems(
                taskID: task,
                items: [ConversationArchiveProjection.record(from: entry)],
                anchorKey: nil,
                droppedFromHead: 0,
                isFullSnapshot: true,
                timestamp: now
            )
        }

        let twoCharKorean = try await store.search(ConversationArchiveSearchQuery(
            query: "외주",
            scope: .allowedTasks([taskA, taskB])
        ))
        XCTAssertEqual(Set(twoCharKorean.map(\.taskID)), Set([taskA, taskB]))
        XCTAssertFalse(twoCharKorean.contains(where: { $0.taskID == taskSecret }))

        let threeCharKorean = try await store.search(ConversationArchiveSearchQuery(
            query: "금액을",
            scope: .allowedTasks([taskA, taskB])
        ))
        XCTAssertEqual(threeCharKorean.map(\.taskID), [taskB])
        XCTAssertTrue(threeCharKorean[0].snippet.contains("금액을"))

        let singleChar = try await store.search(ConversationArchiveSearchQuery(
            query: "달",
            scope: .allowedTasks([taskA, taskB])
        ))
        XCTAssertEqual(singleChar.map(\.taskID), [taskB])

        let english = try await store.search(ConversationArchiveSearchQuery(
            query: "sqlite archive",
            scope: .allowedTasks([taskA, taskB])
        ))
        XCTAssertEqual(english.map(\.taskID), [taskA])

        let singleTask = try await store.search(ConversationArchiveSearchQuery(
            query: "외주",
            scope: .task(taskA)
        ))
        XCTAssertEqual(singleTask.map(\.taskID), [taskA])

        let emptyScope = try await store.search(ConversationArchiveSearchQuery(
            query: "외주",
            scope: .allowedTasks([])
        ))
        XCTAssertTrue(emptyScope.isEmpty)
    }

    func testToolOutputTruncationAttachmentMetadataAndCredentialRedaction() async throws {
        let store = SQLiteConversationArchiveStore(databaseURL: makeTempDatabaseURL())
        let taskID = UUID()
        try await store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: taskID,
            harness: HarnessKind.claudeCode.rawValue,
            enrolledReason: .started
        ))

        let secretToken = ["ghp", "_", String(repeating: "a1", count: 20)].joined()
        let apiKey = ["sk", "-proj-", String(repeating: "b2", count: 20)].joined()
        let headMarker = "HEAD_MARKER_한국어시작"
        let tailMarker = "TAIL_MARKER_한국어끝"
        let middleChunk = String(repeating: "가나다라마바사아자차카타파하0123456789\n", count: 800)
        let hugeOutput = "\(headMarker) \(secretToken)\n\(middleChunk)\n\(apiKey) \(tailMarker)"
        XCTAssertGreaterThan(hugeOutput.utf8.count, 30_000)

        let fileURL = URL(filePath: "/tmp/example/report-외주.png")
        let dataURL = URL(string: "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAAB")!

        let userEntry = TranscriptEntry(
            createdAt: Date(timeIntervalSince1970: 1_750_200_000),
            content: .user(
                text: "Use token \(secretToken) and inspect attached images.",
                images: [
                    TranscriptImageAttachment(url: fileURL, name: "report-외주.png"),
                    TranscriptImageAttachment(url: dataURL, name: "pasted.png")
                ]
            )
        )
        let toolEntry = TranscriptEntry(
            createdAt: Date(timeIntervalSince1970: 1_750_200_005),
            content: .activity(
                HarnessActivity(
                    id: "call-1",
                    kind: "command",
                    title: "bash",
                    input: "curl -H 'Authorization: Bearer \(apiKey)' https://api.example.com",
                    output: hugeOutput,
                    images: [TranscriptImageAttachment(url: fileURL, name: "capture.png")]
                ),
                state: .completed
            )
        )
        let failedEntry = TranscriptEntry(
            createdAt: Date(timeIntervalSince1970: 1_750_200_006),
            content: .activity(
                HarnessActivity(
                    id: "call-2",
                    kind: "command",
                    title: "bash",
                    input: "{\"command\": \"swift build --product 빌드대상\", \"file_path\": \"/tmp/repo/Sources/Main.swift\", \"edits\": [{\"new\": \"내부편집\"}]}",
                    output: "\nerror: no such module 모듈없음\nsecond line 둘째줄오류"
                ),
                state: .failed
            )
        )
        let reasoningEntry = TranscriptEntry(
            createdAt: Date(timeIntervalSince1970: 1_750_200_007),
            content: .reasoning(text: "버린생각 about another approach", isStreaming: false)
        )

        _ = try await store.syncItems(
            taskID: taskID,
            items: ConversationArchiveProjection.records(from: [userEntry, toolEntry, failedEntry, reasoningEntry]),
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: Date(timeIntervalSince1970: 1_750_200_010)
        )

        let items = try await store.loadItems(for: taskID)
        XCTAssertEqual(items.count, 4)

        let storedUser = items[0]
        XCTAssertEqual(storedUser.kind, .userMessage)
        XCTAssertFalse(storedUser.payload.text?.contains(secretToken) ?? true)
        XCTAssertTrue(storedUser.payload.text?.contains(CredentialText.marker) ?? false)
        let attachments = try XCTUnwrap(storedUser.payload.attachments)
        XCTAssertEqual(attachments.count, 2)
        XCTAssertEqual(attachments[0].location, "/tmp/example/report-외주.png")
        XCTAssertEqual(attachments[0].name, "report-외주.png")
        XCTAssertNil(attachments[1].location)
        XCTAssertEqual(attachments[1].name, "pasted.png")
        XCTAssertEqual(attachments[1].mimeType, "image/png")

        let storedTool = items[1]
        XCTAssertEqual(storedTool.kind, .toolCall)
        let tool = try XCTUnwrap(storedTool.payload.toolCall)
        XCTAssertEqual(tool.toolName, "bash")
        XCTAssertTrue(tool.arguments?.contains("curl") ?? false)
        XCTAssertFalse(tool.arguments?.contains(apiKey) ?? true)
        XCTAssertTrue(tool.arguments?.contains(CredentialText.marker) ?? false)
        XCTAssertTrue(tool.outputTruncated)
        let storedOutput = try XCTUnwrap(tool.output)
        XCTAssertLessThanOrEqual(storedOutput.utf8.count, ConversationArchiveTruncation.maxToolOutputBytes)
        XCTAssertTrue(storedOutput.hasPrefix(headMarker))
        XCTAssertTrue(storedOutput.hasSuffix(tailMarker))
        XCTAssertTrue(storedOutput.contains("[truncated "))
        XCTAssertFalse(storedOutput.contains(secretToken))
        XCTAssertFalse(storedOutput.contains(apiKey))
        XCTAssertNotNil(tool.originalOutputBytes)

        let secretSearch = try await store.search(ConversationArchiveSearchQuery(query: secretToken, scope: .task(taskID)))
        XCTAssertTrue(secretSearch.isEmpty)
        XCTAssertEqual(items[3].payload.text, "버린생각 about another approach")
        for (query, kinds) in [
            ("curl", [ConversationArchiveItemKind.toolCall]), ("capture.png", [.toolCall]), ("빌드대상", [.toolCall]),
            ("Sources/Main.swift", [.toolCall]), ("모듈없음", [.toolCall]), ("한국어시작", []), ("한국어끝", []),
            ("둘째줄오류", []), ("내부편집", []), ("버린생각", []), ("외주", [.userMessage, .toolCall])
        ] {
            let hits = try await store.search(ConversationArchiveSearchQuery(query: query, scope: .task(taskID)))
            XCTAssertEqual(hits.map(\.kind), kinds, query)
        }
    }

    func testEditAndRewindAppendRevisionsWithoutOverwritingPriorHistory() async throws {
        let store = SQLiteConversationArchiveStore(databaseURL: makeTempDatabaseURL())
        let taskID = UUID()
        try await store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: taskID,
            harness: HarnessKind.claudeCode.rawValue,
            enrolledReason: .started
        ))

        let t0 = Date(timeIntervalSince1970: 1_750_300_000)
        let u1 = TranscriptEntry(id: UUID(), createdAt: t0, content: .user(text: "First prompt stays."))
        let a1 = TranscriptEntry(id: UUID(), createdAt: t0.addingTimeInterval(1), content: .assistant(text: "First reply.", isStreaming: false))
        let u2 = TranscriptEntry(id: UUID(), createdAt: t0.addingTimeInterval(2), content: .user(text: "Original second prompt with old_clause."))
        let a2 = TranscriptEntry(id: UUID(), createdAt: t0.addingTimeInterval(3), content: .assistant(text: "Original second reply.", isStreaming: false))

        _ = try await store.syncItems(
            taskID: taskID,
            items: ConversationArchiveProjection.records(from: [u1, a1, u2, a2]),
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: t0.addingTimeInterval(4)
        )

        let u2EditedSameKey = TranscriptEntry(
            id: u2.id,
            createdAt: t0.addingTimeInterval(5),
            content: .user(text: "Edited second prompt with revised_clause.")
        )
        let editResult = try await store.syncItems(
            taskID: taskID,
            items: ConversationArchiveProjection.records(from: [u1, a1, u2EditedSameKey, a2]),
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: t0.addingTimeInterval(6)
        )
        XCTAssertEqual(editResult.revisionCount, 1)
        XCTAssertEqual(editResult.insertedCount, 1)

        let u2Replacement = TranscriptEntry(
            id: UUID(),
            createdAt: t0.addingTimeInterval(10),
            content: .user(text: "Rewound branch prompt with branch_clause.")
        )
        let rewindResult = try await store.syncItems(
            taskID: taskID,
            items: ConversationArchiveProjection.records(from: [u1, a1, u2Replacement]),
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: t0.addingTimeInterval(11)
        )
        XCTAssertEqual(rewindResult.revisionCount, 1)
        XCTAssertEqual(rewindResult.insertedCount, 1)

        let log = try await store.loadLog(for: taskID)
        let revisions = log.filter { $0.kind == .revision }
        XCTAssertEqual(revisions.count, 2)
        XCTAssertEqual(revisions[0].payload.revision?.kind, .edit)
        XCTAssertEqual(revisions[0].payload.revision?.affectedItemKey, u2.id.uuidString)
        XCTAssertEqual(revisions[1].payload.revision?.kind, .rewind)
        XCTAssertEqual(revisions[1].payload.revision?.affectedItemKey, a1.id.uuidString)
        XCTAssertEqual(revisions[1].payload.revision?.droppedCount, 2)

        let oldHits = try await store.search(ConversationArchiveSearchQuery(query: "old_clause", scope: .task(taskID)))
        XCTAssertEqual(oldHits.count, 1)
        XCTAssertEqual(oldHits[0].version, 1)

        let editedHits = try await store.search(ConversationArchiveSearchQuery(query: "revised_clause", scope: .task(taskID)))
        XCTAssertEqual(editedHits.count, 1)
        XCTAssertEqual(editedHits[0].version, 2)

        let branchHits = try await store.search(ConversationArchiveSearchQuery(query: "branch_clause", scope: .task(taskID)))
        XCTAssertEqual(branchHits.count, 1)
    }

    func testTaskDeletionRemovesArchiveRowsAndProviderLogRemovalKeepsThem() async throws {
        let dbURL = makeTempDatabaseURL()
        let store = SQLiteConversationArchiveStore(databaseURL: dbURL)
        let deletedTask = UUID()
        let survivorTask = UUID()
        let now = Date(timeIntervalSince1970: 1_750_400_000)

        for (id, text) in [(deletedTask, "삭제될 대화의 외주 기록"), (survivorTask, "보존될 대화의 외주 기록")] {
            try await store.enrollTask(ConversationArchiveTaskIdentity(
                taskID: id,
                harness: HarnessKind.claudeCode.rawValue,
                enrolledReason: .opened
            ))
            let entry = TranscriptEntry(createdAt: now, content: .user(text: text))
            _ = try await store.syncItems(
                taskID: id,
                items: [ConversationArchiveProjection.record(from: entry)],
                anchorKey: nil,
                droppedFromHead: 0,
                isFullSnapshot: true,
                timestamp: now
            )
        }

        _ = try await store.syncItems(
            taskID: survivorTask,
            items: [],
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: now.addingTimeInterval(5)
        )

        try await store.deleteTask(deletedTask)

        let deletedItems = try await store.loadItems(for: deletedTask)
        let deletedMeta = try await store.taskMetadata(for: deletedTask)
        XCTAssertTrue(deletedItems.isEmpty)
        XCTAssertNil(deletedMeta)

        let searchDeleted = try await store.search(ConversationArchiveSearchQuery(query: "외주", scope: .task(deletedTask)))
        XCTAssertTrue(searchDeleted.isEmpty)

        let survivorItems = try await store.loadItems(for: survivorTask)
        XCTAssertEqual(survivorItems.count, 1)
        let searchSurvivor = try await store.search(ConversationArchiveSearchQuery(query: "외주", scope: .task(survivorTask)))
        XCTAssertEqual(searchSurvivor.count, 1)

        let reopened = SQLiteConversationArchiveStore(databaseURL: dbURL)
        let reopenedSurvivor = try await reopened.loadItems(for: survivorTask)
        XCTAssertEqual(reopenedSurvivor.count, 1)
        let reopenedDeleted = try await reopened.loadItems(for: deletedTask)
        XCTAssertTrue(reopenedDeleted.isEmpty)
    }

    @MainActor
    func testAppModelArchivesOnlyStartedAndExplicitlyOpenedConversationsIdempotently() async throws {
        let dbURL = makeTempDatabaseURL()
        let archiveStore = SQLiteConversationArchiveStore(databaseURL: dbURL)
        let listedTask = SessionRecord(
            id: UUID(),
            harness: .claudeCode,
            workspaceURL: URL(filePath: "/tmp/workspace"),
            runtimeExecutableURL: URL(filePath: "/usr/bin/true"),
            title: "Listed only",
            providerSessionID: "native-listed"
        )
        let openedTask = SessionRecord(
            id: UUID(),
            harness: .claudeCode,
            workspaceURL: URL(filePath: "/tmp/workspace"),
            runtimeExecutableURL: URL(filePath: "/usr/bin/true"),
            title: "Opened later",
            providerSessionID: "native-opened"
        )
        let listedEntry = TranscriptEntry(
            id: UUID(),
            createdAt: Date(timeIntervalSince1970: 1_750_500_000),
            content: .user(text: "Listed unopened 외주 secret")
        )
        let openedEntry = TranscriptEntry(
            id: UUID(),
            createdAt: Date(timeIntervalSince1970: 1_750_500_010),
            content: .user(text: "Opened existing 외주 conversation")
        )

        let sessionStore = SessionStore(sessions: [listedTask, openedTask])
        let model = AppModel(
            store: sessionStore,
            runtimeSelections: RuntimeSelectionStore(),
            initialTranscripts: [
                listedTask.id: [listedEntry],
                openedTask.id: [openedEntry]
            ],
            conversationArchiveStore: archiveStore,
            restoresIndexOnLaunch: false
        )

        await model.flushConversationArchive()

        let listedBefore = try await model.archivedConversationItems(for: listedTask.id)
        let openedBefore = try await model.archivedConversationItems(for: openedTask.id)
        XCTAssertTrue(listedBefore.isEmpty)
        XCTAssertTrue(openedBefore.isEmpty)

        model.store.selectedSessionID = openedTask.id
        await model.flushConversationArchive()

        let openedAfterFirst = try await model.archivedConversationItems(for: openedTask.id)
        XCTAssertEqual(openedAfterFirst.count, 1)
        XCTAssertEqual(openedAfterFirst[0].itemKey, openedEntry.id.uuidString)

        model.noteConversationOpened(openedTask.id)
        model.noteConversationOpened(openedTask.id)
        await model.flushConversationArchive()

        let openedAfterRepeat = try await model.archivedConversationItems(for: openedTask.id)
        XCTAssertEqual(openedAfterRepeat.count, 1)

        let stillUnopened = try await model.archivedConversationItems(for: listedTask.id)
        XCTAssertTrue(stillUnopened.isEmpty)

        let startedTask = await model.createSession(
            harness: .claudeCode,
            workspaceURL: URL(filePath: "/tmp/workspace"),
            runtimeExecutableURL: URL(filePath: "/usr/bin/true"),
            title: "Started in Yardlet",
            holdsInitialPrompt: true
        )
        let startedID = try XCTUnwrap(startedTask?.id)
        await model.flushConversationArchive()
        let startedMeta = try await model.conversationArchive.taskMetadata(for: startedID)
        XCTAssertEqual(startedMeta?.enrolledReason, .started)

        await model.delete(openedTask)
        await model.flushConversationArchive()
        let afterDelete = try await model.archivedConversationItems(for: openedTask.id)
        XCTAssertTrue(afterDelete.isEmpty)
    }

    func testWALModeAndIncrementalWritePerformanceOn5000Items() async throws {
        let dbURL = makeTempDatabaseURL()
        let store = SQLiteConversationArchiveStore(databaseURL: dbURL)
        let taskID = UUID()
        try await store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: taskID,
            harness: HarnessKind.codex.rawValue,
            providerSessionID: "thread-5000",
            enrolledReason: .started
        ))

        let baseDate = Date(timeIntervalSince1970: 1_750_600_000)
        var initialBatch: [ConversationArchiveRecordInput] = []
        initialBatch.reserveCapacity(5_000)
        let firstKey = UUID().uuidString
        for index in 0..<5_000 {
            let key = index == 0 ? firstKey : UUID().uuidString
            let text: String = if index == 0 {
                "첫 번째 5000건 테스트 메시지: 외주 금액을 확정했습니다. genesis_5000_marker"
            } else if index.isMultiple(of: 2) {
                "User message #\(index): checking build stability and database WAL integrity."
            } else {
                "Assistant response #\(index): verified incremental SQLite storage behavior."
            }
            let content: TranscriptEntryContent = if index % 10 == 9 {
                .activity(HarnessActivity(id: "call-\(index)", kind: "command", title: "bash",
                                          input: "grep -n tool_marker_\(index) Sources/File.swift",
                                          output: String(repeating: "출력내용 output_body line \(index)\n", count: 300)),
                          state: .completed)
            } else if index.isMultiple(of: 2) {
                .user(text: text)
            } else {
                .assistant(text: text, isStreaming: false)
            }
            let entry = TranscriptEntry(
                id: UUID(uuidString: key) ?? UUID(),
                createdAt: baseDate.addingTimeInterval(Double(index)),
                content: content
            )
            initialBatch.append(ConversationArchiveProjection.record(from: entry))
        }

        let bulkStart = ContinuousClock.now
        let bulkResult = try await store.syncItems(
            taskID: taskID,
            items: initialBatch,
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: baseDate.addingTimeInterval(5_000)
        )
        let bulkElapsed = bulkStart.duration(to: .now)
        XCTAssertEqual(bulkResult.insertedCount, 5_000)

        var lastKey = initialBatch.last?.itemKey
        var incrementalDurationsMs: [Double] = []
        for step in 0..<25 {
            let entry = TranscriptEntry(
                id: UUID(),
                createdAt: baseDate.addingTimeInterval(Double(5_000 + step)),
                content: .assistant(
                    text: "Incremental update #\(step): 추가 외주 금액을 확인하고 반영했습니다.",
                    isStreaming: false
                )
            )
            let record = ConversationArchiveProjection.record(from: entry)
            let start = ContinuousClock.now
            let result = try await store.syncItems(
                taskID: taskID,
                items: [record],
                anchorKey: lastKey,
                droppedFromHead: 1,
                isFullSnapshot: false,
                timestamp: entry.createdAt
            )
            let elapsed = start.duration(to: .now)
            let ms = Double(elapsed.components.seconds) * 1_000.0
                + Double(elapsed.components.attoseconds) / 1e15
            incrementalDurationsMs.append(ms)
            XCTAssertEqual(result.insertedCount, 1)
            XCTAssertEqual(result.revisionCount, 0)
            lastKey = record.itemKey
        }

        incrementalDurationsMs.sort()
        let medianMs = incrementalDurationsMs[incrementalDurationsMs.count / 2]
        XCTAssertLessThan(medianMs, 50.0, "Incremental 1-item append into 5,000-item archive should stay O(changed)")

        let searchStart = ContinuousClock.now
        let firstHits = try await store.search(ConversationArchiveSearchQuery(
            query: "genesis_5000_marker",
            scope: .task(taskID)
        ))
        let searchElapsed = searchStart.duration(to: .now)
        XCTAssertEqual(firstHits.count, 1)
        XCTAssertEqual(firstHits[0].position, 0)
        XCTAssertEqual(firstHits[0].itemKey, firstKey)
        let toolHits = try await store.search(ConversationArchiveSearchQuery(query: "tool_marker_4999", scope: .task(taskID)))
        XCTAssertEqual(toolHits.map(\.kind), [.toolCall])
        let outputHits = try await store.search(ConversationArchiveSearchQuery(query: "output_body", scope: .task(taskID)))
        XCTAssertTrue(outputHits.isEmpty)

        let reopened = SQLiteConversationArchiveStore(databaseURL: dbURL)
        let meta = try await reopened.taskMetadata(for: taskID)
        XCTAssertEqual(meta?.itemCount, 5_025)

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path(percentEncoded: false), &db, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "PRAGMA journal_mode;", -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        let mode = sqlite3_column_text(stmt, 0).map { String(cString: $0) }?.lowercased()
        XCTAssertEqual(mode, "wal")

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: dbURL.path(percentEncoded: false))[.size] as? NSNumber)?.intValue ?? 0
        let bulkMs = Double(bulkElapsed.components.seconds) * 1_000.0 + Double(bulkElapsed.components.attoseconds) / 1e15
        let searchMs = Double(searchElapsed.components.seconds) * 1_000.0 + Double(searchElapsed.components.attoseconds) / 1e15
        print("ARCHIVE_BENCH bulk5000_ms=\(String(format: "%.1f", bulkMs)) inc_median_ms=\(String(format: "%.3f", medianMs)) search_first_ms=\(String(format: "%.3f", searchMs)) db_bytes=\(fileSize)")
    }

    func testCodexProjectionCapturesToolCallsAndDeduplicatesWithReadCache() async throws {
        let store = SQLiteConversationArchiveStore(databaseURL: makeTempDatabaseURL())
        let taskID = UUID()
        try await store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: taskID,
            harness: HarnessKind.codex.rawValue,
            providerSessionID: "thread-codex-1",
            enrolledReason: .opened
        ))

        let now = Date(timeIntervalSince1970: 1_750_700_000)
        let userItem = CodexItemState(
            id: "u1",
            lifecycle: .completed,
            startedAt: now,
            completedAt: now,
            content: .userMessage(CodexUserMessageItem(
                content: [.object(["type": .string("text"), "text": .string("Codex 외주 테스트 메시지")])],
                clientID: nil
            )),
            raw: .null
        )
        let commandItem = CodexItemState(
            id: "cmd1",
            lifecycle: .completed,
            startedAt: now.addingTimeInterval(1),
            completedAt: now.addingTimeInterval(2),
            content: .commandExecution(CodexCommandItem(
                command: "swift test --filter ConversationArchiveTests",
                workspacePath: "/tmp/repo",
                status: "completed",
                aggregatedOutput: "All tests passed with 금액을 verified",
                exitCode: 0,
                durationMilliseconds: 500,
                processID: nil,
                source: nil,
                actions: []
            )),
            raw: .null
        )
        let agentItem = CodexItemState(
            id: "a1",
            lifecycle: .completed,
            startedAt: now.addingTimeInterval(3),
            completedAt: now.addingTimeInterval(4),
            content: .agentMessage(CodexAgentMessageItem(
                text: "Done checking Codex archive.",
                phase: .finalAnswer,
                memoryCitation: nil
            )),
            raw: .null
        )

        let state = CodexTaskState(
            thread: CodexThreadState(
                id: "thread-codex-1",
                preview: "Codex 외주",
                status: .idle,
                turns: [
                    CodexTurnState(
                        id: "turn-1",
                        status: .completed,
                        startedAt: now,
                        completedAt: now.addingTimeInterval(4),
                        itemsView: .full,
                        items: [userItem, commandItem, agentItem],
                        raw: .null
                    )
                ],
                raw: .null
            )
        )

        let readCacheEntries = CodexTranscriptSnapshotProjection.entries(from: state)
        _ = try await store.syncItems(
            taskID: taskID,
            items: ConversationArchiveProjection.records(from: readCacheEntries),
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: now
        )

        let fullSync = try await store.syncItems(
            taskID: taskID,
            items: ConversationArchiveProjection.records(from: state),
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: now.addingTimeInterval(5)
        )
        XCTAssertEqual(fullSync.insertedCount, 1)
        XCTAssertEqual(fullSync.skippedUnchangedCount, 2)
        XCTAssertEqual(fullSync.revisionCount, 0)

        let toolHits = try await store.search(ConversationArchiveSearchQuery(query: "ConversationArchiveTests", scope: .task(taskID)))
        XCTAssertEqual(toolHits.map(\.kind), [.toolCall])
        let outputHits = try await store.search(ConversationArchiveSearchQuery(query: "금액을", scope: .task(taskID)))
        XCTAssertTrue(outputHits.isEmpty)
        let stored = try await store.loadItems(for: taskID).first { $0.kind == .toolCall }
        XCTAssertEqual(stored?.payload.toolCall?.output, "All tests passed with 금액을 verified")
    }

    func testToolCallsAreFoundByTheirKeyArgumentsInEveryShape() async throws {
        let store = SQLiteConversationArchiveStore(databaseURL: makeTempDatabaseURL())
        let taskID = UUID()
        try await store.enrollTask(ConversationArchiveTaskIdentity(taskID: taskID, harness: "codex", enrolledReason: .started))
        let now = Date(timeIntervalSince1970: 1_750_800_000)
        let grep = TranscriptEntry(
            createdAt: now,
            content: .activity(HarnessActivity(id: "g1", kind: "Grep", title: "Grep",
                                               input: "upgradeLocked\n\npath: Sources/GrepTarget.swift",
                                               output: "grep_output_body"), state: .completed)
        )
        let content = String(repeating: "large_content_body ", count: 400)
        let items = [
            CodexItemState(id: "f1", lifecycle: .completed, startedAt: now, completedAt: now,
                           content: .fileChange(CodexFileChangeItem(changes: [
                               .object(["path": .string("Sources/First.swift"), "diff": .string("+change_body")]),
                               .object(["path": .string("Sources/Second.swift"), "diff": .string("+change_body")])
                           ], status: "completed")), raw: .null),
            CodexItemState(id: "m1", lifecycle: .completed, startedAt: now, completedAt: now,
                           content: .mcpToolCall(CodexMCPToolItem(
                               server: "files", tool: "write", status: "completed",
                               arguments: .object(["content": .string(content), "file_path": .string("Sources/McpTarget.swift")]),
                               result: .string("mcp_output_body"), error: nil, pluginID: nil, durationMilliseconds: nil
                           )), raw: .null)
        ]
        let state = CodexTaskState(thread: CodexThreadState(
            id: "thread-shapes", preview: "", status: .idle,
            turns: [CodexTurnState(id: "turn-1", status: .completed, startedAt: now, completedAt: now,
                                   itemsView: .full, items: items, raw: .null)],
            raw: .null
        ))
        let records = ConversationArchiveProjection.records(from: [grep]) + ConversationArchiveProjection.records(from: state)
        XCTAssertGreaterThan(content.utf8.count, ConversationArchiveTruncation.maxToolArgumentsBytes)
        _ = try await store.syncItems(taskID: taskID, items: records, anchorKey: nil, droppedFromHead: 0,
                                      isFullSnapshot: true, timestamp: now)

        for (query, count) in [("GrepTarget.swift", 1), ("upgradeLocked", 1), ("First.swift", 1), ("Second.swift", 1),
                               ("McpTarget.swift", 1), ("grep_output_body", 0), ("change_body", 0), ("mcp_output_body", 0)] {
            let hits = try await store.search(ConversationArchiveSearchQuery(query: query, scope: .task(taskID)))
            XCTAssertEqual(hits.filter { $0.kind == .toolCall }.count, count, query)
        }
    }

    func testPrependingEarlierHistoryMaintainsChronologicalOrderWithoutRewind() async throws {
        let store = SQLiteConversationArchiveStore(databaseURL: makeTempDatabaseURL())
        let taskID = UUID()
        try await store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: taskID,
            harness: HarnessKind.claudeCode.rawValue,
            enrolledReason: .opened
        ))

        let base = Date(timeIntervalSince1970: 1_750_800_000)
        let e1 = TranscriptEntry(id: UUID(), createdAt: base, content: .user(text: "Earlier message one"))
        let e2 = TranscriptEntry(id: UUID(), createdAt: base.addingTimeInterval(1), content: .assistant(text: "Earlier reply two", isStreaming: false))
        let e3 = TranscriptEntry(id: UUID(), createdAt: base.addingTimeInterval(2), content: .user(text: "Newest message three"))
        let e4 = TranscriptEntry(id: UUID(), createdAt: base.addingTimeInterval(3), content: .assistant(text: "Newest reply four", isStreaming: false))

        _ = try await store.syncItems(
            taskID: taskID,
            items: ConversationArchiveProjection.records(from: [e3, e4]),
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: base.addingTimeInterval(4)
        )

        let prependResult = try await store.syncItems(
            taskID: taskID,
            items: ConversationArchiveProjection.records(from: [e1, e2, e3, e4]),
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: base.addingTimeInterval(5)
        )
        XCTAssertEqual(prependResult.insertedCount, 2)
        XCTAssertEqual(prependResult.skippedUnchangedCount, 2)
        XCTAssertEqual(prependResult.revisionCount, 0)

        let ordered = try await store.loadItems(for: taskID)
        XCTAssertEqual(ordered.map(\.itemKey), [e1, e2, e3, e4].map(\.id.uuidString))
        XCTAssertEqual(ordered.map(\.position), [0, 1, 2, 3])
    }

    func testPaginatedLoadItemsAfterPrependMatchesAbsoluteSearchPositions() async throws {
        let store = SQLiteConversationArchiveStore(databaseURL: makeTempDatabaseURL())
        let taskID = UUID()
        try await store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: taskID,
            harness: HarnessKind.claudeCode.rawValue,
            enrolledReason: .opened
        ))

        let base = Date(timeIntervalSince1970: 1_750_850_000)
        let e1 = TranscriptEntry(id: UUID(), createdAt: base, content: .user(text: "Page zero marker_p0"))
        let e2 = TranscriptEntry(id: UUID(), createdAt: base.addingTimeInterval(1), content: .assistant(text: "Page one marker_p1", isStreaming: false))
        let e3 = TranscriptEntry(id: UUID(), createdAt: base.addingTimeInterval(2), content: .user(text: "Page two marker_p2"))
        let e4 = TranscriptEntry(id: UUID(), createdAt: base.addingTimeInterval(3), content: .assistant(text: "Page three marker_p3", isStreaming: false))

        _ = try await store.syncItems(
            taskID: taskID,
            items: ConversationArchiveProjection.records(from: [e3, e4]),
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: base.addingTimeInterval(4)
        )
        _ = try await store.syncItems(
            taskID: taskID,
            items: ConversationArchiveProjection.records(from: [e1, e2, e3, e4]),
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: base.addingTimeInterval(5)
        )

        let page1 = try await store.loadItems(for: taskID, limit: 2, afterSequence: nil)
        XCTAssertEqual(page1.map(\.itemKey), [e1.id.uuidString, e2.id.uuidString])
        XCTAssertEqual(page1.map(\.position), [0, 1])

        let cursor = try XCTUnwrap(page1.last?.sequence)
        let page2 = try await store.loadItems(for: taskID, limit: 2, afterSequence: cursor)
        XCTAssertEqual(page2.map(\.itemKey), [e3.id.uuidString, e4.id.uuidString])
        XCTAssertEqual(page2.map(\.position), [2, 3])

        let page3 = try await store.loadItems(for: taskID, limit: 2, afterSequence: page2.last?.sequence)
        XCTAssertTrue(page3.isEmpty)

        let missingCursor = try await store.loadItems(for: taskID, limit: 2, afterSequence: 999_999)
        XCTAssertTrue(missingCursor.isEmpty)

        for (marker, expectedPosition) in [("marker_p0", 0), ("marker_p1", 1), ("marker_p2", 2), ("marker_p3", 3)] {
            let hits = try await store.search(ConversationArchiveSearchQuery(query: marker, scope: .task(taskID)))
            XCTAssertEqual(hits.count, 1)
            XCTAssertEqual(hits[0].position, expectedPosition)
        }
    }

    func testSingleCharMultiTermKindsFilterAndOver400AllowedTasksSearch() async throws {
        let store = SQLiteConversationArchiveStore(databaseURL: makeTempDatabaseURL())
        let taskID = UUID()
        try await store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: taskID,
            harness: HarnessKind.claudeCode.rawValue,
            enrolledReason: .started
        ))

        let base = Date(timeIntervalSince1970: 1_750_900_000)
        var batch: [ConversationArchiveRecordInput] = []
        batch.reserveCapacity(1_150)

        let targetUser = TranscriptEntry(id: UUID(), createdAt: base, content: .user(text: "돈을 보냈고 가 와 나 모두 포함"))
        batch.append(ConversationArchiveProjection.record(from: targetUser))

        for index in 1...1_100 {
            let entry = TranscriptEntry(
                id: UUID(),
                createdAt: base.addingTimeInterval(Double(index)),
                content: .assistant(text: "돈 관련 일반 답변 #\(index) 가 만 있고 두번째 글자는 없음", isStreaming: false)
            )
            batch.append(ConversationArchiveProjection.record(from: entry))
        }

        _ = try await store.syncItems(
            taskID: taskID,
            items: batch,
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: base.addingTimeInterval(1_200)
        )

        let filteredKindHits = try await store.search(ConversationArchiveSearchQuery(
            query: "돈",
            scope: .task(taskID),
            limit: 10,
            kinds: [.userMessage]
        ))
        XCTAssertEqual(filteredKindHits.map(\.itemKey), [targetUser.id.uuidString])

        let multiSingleCharHits = try await store.search(ConversationArchiveSearchQuery(
            query: "가 나",
            scope: .task(taskID),
            limit: 10
        ))
        XCTAssertEqual(multiSingleCharHits.first?.itemKey, targetUser.id.uuidString)
        XCTAssertGreaterThan(multiSingleCharHits.count, 1)

        let emptyKinds = try await store.search(ConversationArchiveSearchQuery(
            query: "돈",
            scope: .task(taskID),
            limit: 10,
            kinds: []
        ))
        XCTAssertTrue(emptyKinds.isEmpty)

        var taskIDs: [UUID] = []
        taskIDs.reserveCapacity(450)
        for _ in 0..<450 {
            taskIDs.append(UUID())
        }
        let sortedIDs = taskIDs.sorted { $0.uuidString < $1.uuidString }
        let lateChunkTask = try XCTUnwrap(sortedIDs.last)

        for (index, id) in sortedIDs.enumerated() {
            try await store.enrollTask(ConversationArchiveTaskIdentity(
                taskID: id,
                harness: HarnessKind.codex.rawValue,
                enrolledReason: .started
            ))
            let ts = id == lateChunkTask
                ? base.addingTimeInterval(50_000)
                : base.addingTimeInterval(Double(index))
            let entry = TranscriptEntry(
                id: UUID(),
                createdAt: ts,
                content: .user(text: "별 \(index)")
            )
            _ = try await store.syncItems(
                taskID: id,
                items: [ConversationArchiveProjection.record(from: entry)],
                anchorKey: nil,
                droppedFromHead: 0,
                isFullSnapshot: true,
                timestamp: ts
            )
        }

        let across450 = try await store.search(ConversationArchiveSearchQuery(
            query: "별",
            scope: .allowedTasks(Set(sortedIDs)),
            limit: 5
        ))
        XCTAssertEqual(across450.count, 5)
        XCTAssertEqual(across450.first?.taskID, lateChunkTask)
    }

    func testPureTailTruncationReopenHasNoDuplicateRewindAndSingleEditRevision() async throws {
        let dbURL = makeTempDatabaseURL()
        let store = SQLiteConversationArchiveStore(databaseURL: dbURL)
        let taskID = UUID()
        try await store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: taskID,
            harness: HarnessKind.claudeCode.rawValue,
            enrolledReason: .started
        ))

        let base = Date(timeIntervalSince1970: 1_750_950_000)
        let e1 = TranscriptEntry(id: UUID(), createdAt: base, content: .user(text: "Turn one prompt"))
        let e2 = TranscriptEntry(id: UUID(), createdAt: base.addingTimeInterval(1), content: .assistant(text: "Turn one reply", isStreaming: false))
        let e3 = TranscriptEntry(id: UUID(), createdAt: base.addingTimeInterval(2), content: .user(text: "Turn two prompt"))
        let e4 = TranscriptEntry(id: UUID(), createdAt: base.addingTimeInterval(3), content: .assistant(text: "Turn two reply", isStreaming: false))

        _ = try await store.syncItems(
            taskID: taskID,
            items: ConversationArchiveProjection.records(from: [e1, e2, e3, e4]),
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: base.addingTimeInterval(4)
        )

        let truncationResult = try await store.syncItems(
            taskID: taskID,
            items: [],
            anchorKey: e2.id.uuidString,
            droppedFromHead: 0,
            isFullSnapshot: false,
            timestamp: base.addingTimeInterval(5)
        )
        XCTAssertEqual(truncationResult.revisionCount, 1)

        let reopened = SQLiteConversationArchiveStore(databaseURL: dbURL)
        let resyncAfterReopen = try await reopened.syncItems(
            taskID: taskID,
            items: ConversationArchiveProjection.records(from: [e1, e2]),
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: base.addingTimeInterval(6)
        )
        XCTAssertEqual(resyncAfterReopen.revisionCount, 0)
        XCTAssertEqual(resyncAfterReopen.insertedCount, 0)

        let logAfterReopen = try await reopened.loadLog(for: taskID)
        XCTAssertEqual(logAfterReopen.filter { $0.kind == .revision }.count, 1)
        XCTAssertEqual(logAfterReopen.filter { $0.itemKey == e3.id.uuidString }.count, 1)
        XCTAssertEqual(logAfterReopen.filter { $0.itemKey == e4.id.uuidString }.count, 1)

        let editTaskID = UUID()
        try await reopened.enrollTask(ConversationArchiveTaskIdentity(
            taskID: editTaskID,
            harness: HarnessKind.claudeCode.rawValue,
            enrolledReason: .started
        ))
        _ = try await reopened.syncItems(
            taskID: editTaskID,
            items: ConversationArchiveProjection.records(from: [e1, e2, e3, e4]),
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: base.addingTimeInterval(10)
        )
        try await reopened.recordRevision(
            taskID: editTaskID,
            revision: ConversationArchiveRevision(
                kind: .edit,
                affectedItemKey: e3.id.uuidString,
                droppedCount: 2,
                detail: "Edited message"
            ),
            timestamp: base.addingTimeInterval(11),
            rewoundToKey: e2.id.uuidString
        )
        let e3Edited = TranscriptEntry(id: UUID(), createdAt: base.addingTimeInterval(12), content: .user(text: "Turn two edited"))
        let afterEditSync = try await reopened.syncItems(
            taskID: editTaskID,
            items: ConversationArchiveProjection.records(from: [e1, e2, e3Edited]),
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: base.addingTimeInterval(13)
        )
        XCTAssertEqual(afterEditSync.revisionCount, 0)
        XCTAssertEqual(afterEditSync.insertedCount, 1)

        let reopenedEdit = SQLiteConversationArchiveStore(databaseURL: dbURL)
        let editAfterRestart = try await reopenedEdit.syncItems(
            taskID: editTaskID,
            items: ConversationArchiveProjection.records(from: [e1, e2, e3Edited]),
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: base.addingTimeInterval(14)
        )
        XCTAssertEqual(editAfterRestart.revisionCount, 0)
        let editLog = try await reopenedEdit.loadLog(for: editTaskID)
        let editRevisions = editLog.filter { $0.kind == .revision }
        XCTAssertEqual(editRevisions.count, 1)
        XCTAssertEqual(editRevisions[0].payload.revision?.kind, .edit)
    }

    @MainActor
    func testStreamingSyncsCoalesceUnenrolledFastPathAndCodexHydration() async throws {
        final class SpyArchiveStore: ConversationArchiveStore, @unchecked Sendable {
            let base: SQLiteConversationArchiveStore
            private let lock = NSLock()
            private var _enrollProbeCount = 0
            private var _syncCallCount = 0

            var enrollProbeCount: Int { lock.withLock { _enrollProbeCount } }
            var syncCallCount: Int { lock.withLock { _syncCallCount } }

            init(base: SQLiteConversationArchiveStore) { self.base = base }

            func enrollTask(_ identity: ConversationArchiveTaskIdentity) async throws {
                try await base.enrollTask(identity)
            }

            func isTaskEnrolled(_ taskID: UUID) async throws -> Bool {
                lock.withLock { _enrollProbeCount += 1 }
                return try await base.isTaskEnrolled(taskID)
            }

            func syncItems(
                taskID: UUID,
                items: [ConversationArchiveRecordInput],
                anchorKey: String?,
                droppedFromHead: Int,
                isFullSnapshot: Bool,
                timestamp: Date
            ) async throws -> ConversationArchiveSyncResult {
                lock.withLock { _syncCallCount += 1 }
                return try await base.syncItems(
                    taskID: taskID,
                    items: items,
                    anchorKey: anchorKey,
                    droppedFromHead: droppedFromHead,
                    isFullSnapshot: isFullSnapshot,
                    timestamp: timestamp
                )
            }

            func recordRevision(taskID: UUID, revision: ConversationArchiveRevision, timestamp: Date, rewoundToKey: String?) async throws {
                try await base.recordRevision(taskID: taskID, revision: revision, timestamp: timestamp, rewoundToKey: rewoundToKey)
            }

            func deleteTask(_ taskID: UUID) async throws { try await base.deleteTask(taskID) }
            func loadItems(for taskID: UUID, limit: Int?, afterSequence: Int64?) async throws -> [ConversationArchiveItem] {
                try await base.loadItems(for: taskID, limit: limit, afterSequence: afterSequence)
            }
            func loadLog(for taskID: UUID) async throws -> [ConversationArchiveItem] { try await base.loadLog(for: taskID) }
            func taskMetadata(for taskID: UUID) async throws -> ConversationArchiveTaskMetadata? { try await base.taskMetadata(for: taskID) }
            func search(_ query: ConversationArchiveSearchQuery) async throws -> [ConversationArchiveSearchHit] { try await base.search(query) }
            func flush() { base.flush() }
            func flushed() async { await base.flushed() }
        }

        let spy = SpyArchiveStore(base: SQLiteConversationArchiveStore(databaseURL: makeTempDatabaseURL()))
        let coordinator = ConversationArchiveCoordinator(store: spy, streamingDebounce: .milliseconds(250))

        let unenrolledTask = UUID()
        let entry = TranscriptEntry(content: .user(text: "Unenrolled message"))
        for _ in 0..<20 {
            coordinator.syncTranscript([entry], change: nil, for: unenrolledTask, forceCheckPersistedEnrollment: true)
        }
        await coordinator.flushed()
        for _ in 0..<20 {
            coordinator.syncTranscript([entry], change: nil, for: unenrolledTask, forceCheckPersistedEnrollment: true)
        }
        await coordinator.flushed()
        XCTAssertEqual(spy.enrollProbeCount, 1)
        XCTAssertEqual(spy.syncCallCount, 0)

        let streamingTask = UUID()
        coordinator.enroll(ConversationArchiveTaskIdentity(
            taskID: streamingTask,
            harness: HarnessKind.claudeCode.rawValue,
            enrolledReason: .started
        ))
        let userEntry = TranscriptEntry(id: UUID(), createdAt: Date(), content: .user(text: "Stream test"))
        let assistantID = UUID()
        for step in 1...10 {
            let assistant = TranscriptEntry(
                id: assistantID,
                createdAt: Date(),
                content: .assistant(text: String(repeating: "a", count: step), isStreaming: true)
            )
            coordinator.syncTranscript(
                [userEntry, assistant],
                change: TranscriptChange(dropped: 0, kept: step == 1 ? 0 : 1),
                for: streamingTask
            )
        }
        let settled = TranscriptEntry(
            id: assistantID,
            createdAt: Date(),
            content: .assistant(text: "final settled reply", isStreaming: false)
        )
        coordinator.syncTranscript([userEntry, settled], change: TranscriptChange(dropped: 0, kept: 1), for: streamingTask)
        await coordinator.flushed()
        XCTAssertEqual(spy.syncCallCount, 1)
        let archivedStream = try await coordinator.loadItems(for: streamingTask)
        XCTAssertEqual(archivedStream.count, 2)
        XCTAssertEqual(archivedStream[1].payload.text, "final settled reply")
        XCTAssertTrue(archivedStream[1].isFinal)

        let codexTask = UUID()
        coordinator.enroll(ConversationArchiveTaskIdentity(
            taskID: codexTask,
            harness: HarnessKind.codex.rawValue,
            providerSessionID: "thread-hydrate",
            enrolledReason: .opened
        ))
        let now = Date(timeIntervalSince1970: 1_750_960_000)
        let turn0User = CodexItemState(
            id: "u0",
            lifecycle: .completed,
            startedAt: now,
            completedAt: now,
            content: .userMessage(CodexUserMessageItem(content: [.object(["type": .string("text"), "text": .string("Earlier turn")])], clientID: nil)),
            raw: .null
        )
        let turn1User = CodexItemState(
            id: "u1",
            lifecycle: .completed,
            startedAt: now.addingTimeInterval(10),
            completedAt: now.addingTimeInterval(10),
            content: .userMessage(CodexUserMessageItem(content: [.object(["type": .string("text"), "text": .string("Second turn")])], clientID: nil)),
            raw: .null
        )
        let initialCodex = CodexTaskState(thread: CodexThreadState(
            id: "thread-hydrate",
            preview: "Earlier turn",
            status: .idle,
            turns: [
                CodexTurnState(id: "t0", status: .completed, startedAt: now, completedAt: now, itemsView: .summary, items: [turn0User], raw: .null),
                CodexTurnState(id: "t1", status: .completed, startedAt: now.addingTimeInterval(10), completedAt: now.addingTimeInterval(10), itemsView: .full, items: [turn1User], raw: .null)
            ],
            raw: .null
        ))
        coordinator.syncCodexState(initialCodex, for: codexTask)
        await coordinator.flushed()

        let hydratedReply = CodexItemState(
            id: "a0",
            lifecycle: .completed,
            startedAt: now.addingTimeInterval(2),
            completedAt: now.addingTimeInterval(3),
            content: .agentMessage(CodexAgentMessageItem(text: "Hydrated earlier 외주 answer", phase: .finalAnswer, memoryCitation: nil)),
            raw: .null
        )
        let hydratedCodex = CodexTaskState(thread: CodexThreadState(
            id: "thread-hydrate",
            preview: "Earlier turn",
            status: .idle,
            turns: [
                CodexTurnState(id: "t0", status: .completed, startedAt: now, completedAt: now.addingTimeInterval(3), itemsView: .full, items: [turn0User, hydratedReply], raw: .null),
                CodexTurnState(id: "t1", status: .completed, startedAt: now.addingTimeInterval(10), completedAt: now.addingTimeInterval(10), itemsView: .full, items: [turn1User], raw: .null)
            ],
            raw: .null
        ))
        coordinator.syncCodexState(hydratedCodex, for: codexTask)
        await coordinator.flushed()

        let hydratedHits = try await coordinator.search(ConversationArchiveSearchQuery(query: "외주", scope: .task(codexTask)))
        XCTAssertEqual(hydratedHits.count, 1)
        XCTAssertTrue(hydratedHits[0].snippet.contains("Hydrated earlier"))
    }

    @MainActor
    func testCodexIncrementalBatchWithTrailingEmptyTurnDoesNotEmitSpuriousRewind() async throws {
        let store = SQLiteConversationArchiveStore(databaseURL: makeTempDatabaseURL())
        let coordinator = ConversationArchiveCoordinator(store: store, streamingDebounce: .zero)
        let taskID = UUID()
        coordinator.enroll(ConversationArchiveTaskIdentity(
            taskID: taskID,
            harness: HarnessKind.codex.rawValue,
            providerSessionID: "thread-empty-turn",
            enrolledReason: .started
        ))

        let base = Date(timeIntervalSince1970: 1_750_970_000)
        func userItem(_ id: String, _ text: String, offset: TimeInterval) -> CodexItemState {
            CodexItemState(
                id: id,
                lifecycle: .completed,
                startedAt: base.addingTimeInterval(offset),
                completedAt: base.addingTimeInterval(offset),
                content: .userMessage(CodexUserMessageItem(
                    content: [.object(["type": .string("text"), "text": .string(text)])],
                    clientID: nil
                )),
                raw: .null
            )
        }
        func agentItem(_ id: String, _ text: String, offset: TimeInterval) -> CodexItemState {
            CodexItemState(
                id: id,
                lifecycle: .completed,
                startedAt: base.addingTimeInterval(offset),
                completedAt: base.addingTimeInterval(offset),
                content: .agentMessage(CodexAgentMessageItem(text: text, phase: .finalAnswer, memoryCitation: nil)),
                raw: .null
            )
        }

        let turn0 = CodexTurnState(
            id: "t0", status: .completed, startedAt: base, completedAt: base.addingTimeInterval(1),
            itemsView: .full, items: [userItem("u0", "Turn 0 prompt", offset: 0), agentItem("a0", "Turn 0 reply", offset: 1)], raw: .null
        )
        let turn1 = CodexTurnState(
            id: "t1", status: .completed, startedAt: base.addingTimeInterval(10), completedAt: base.addingTimeInterval(11),
            itemsView: .full, items: [userItem("u1", "Turn 1 외주 prompt", offset: 10), agentItem("a1", "Turn 1 reply", offset: 11)], raw: .null
        )
        let turn2Empty = CodexTurnState(
            id: "t2", status: .completed, startedAt: base.addingTimeInterval(20), completedAt: base.addingTimeInterval(20),
            itemsView: .full, items: [CodexItemState(id: "s2", lifecycle: .completed, startedAt: base.addingTimeInterval(20), completedAt: base.addingTimeInterval(20), content: .sleep(durationMilliseconds: 10), raw: .null)], raw: .null
        )
        let turn3 = CodexTurnState(
            id: "t3", status: .completed, startedAt: base.addingTimeInterval(30), completedAt: base.addingTimeInterval(31),
            itemsView: .full, items: [userItem("u3", "Turn 3 prompt", offset: 30), agentItem("a3", "Turn 3 reply", offset: 31)], raw: .null
        )

        func makeState(_ turns: [CodexTurnState]) -> CodexTaskState {
            CodexTaskState(thread: CodexThreadState(
                id: "thread-empty-turn",
                preview: "Turn 0 prompt",
                status: .idle,
                turns: turns,
                raw: .null
            ))
        }

        coordinator.syncCodexState(makeState([turn0]), for: taskID)
        await coordinator.flushed()

        coordinator.syncCodexState(makeState([turn0, turn1, turn2Empty]), for: taskID)
        await coordinator.flushed()

        coordinator.syncCodexState(makeState([turn0, turn1, turn2Empty, turn3]), for: taskID)
        await coordinator.flushed()

        let log = try await coordinator.loadLog(for: taskID)
        XCTAssertTrue(log.filter { $0.kind == .revision }.isEmpty)
        XCTAssertEqual(log.count, 6)
        XCTAssertEqual(log.map(\.position), [0, 1, 2, 3, 4, 5])
    }

    func testPartialMatchRarityRankingExactPhrasePersonTieBreakerAndRecency() async throws {
        let store = SQLiteConversationArchiveStore(databaseURL: makeTempDatabaseURL())
        let taskID = UUID()
        try await store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: taskID,
            harness: HarnessKind.claudeCode.rawValue,
            enrolledReason: .started
        ))

        let base = Date(timeIntervalSince1970: 1_751_000_000)
        var entries: [TranscriptEntry] = []

        for index in 0..<25 {
            entries.append(TranscriptEntry(
                id: UUID(),
                createdAt: base.addingTimeInterval(Double(index)),
                content: .assistant(text: "Routine update #\(index) with common_word in progress.", isStreaming: false)
            ))
        }

        let rareSingle = TranscriptEntry(
            id: UUID(),
            createdAt: base.addingTimeInterval(100),
            content: .assistant(text: "Mentions only rare_orchid_token once.", isStreaming: false)
        )
        let commonNewer = TranscriptEntry(
            id: UUID(),
            createdAt: base.addingTimeInterval(200),
            content: .user(text: "Very recent note containing common_word alone.")
        )
        let twoTerms = TranscriptEntry(
            id: UUID(),
            createdAt: base.addingTimeInterval(150),
            content: .assistant(text: "Discussed rare_orchid_token and mid_quartz_token together.", isStreaming: false)
        )
        let oneMidTerm = TranscriptEntry(
            id: UUID(),
            createdAt: base.addingTimeInterval(180),
            content: .assistant(text: "Only mid_quartz_token appears here.", isStreaming: false)
        )
        let exactPhraseOlder = TranscriptEntry(
            id: UUID(),
            createdAt: base.addingTimeInterval(50),
            content: .assistant(text: "Exact match: common_word mid_quartz_token rare_orchid_token confirmed.", isStreaming: false)
        )
        let scatteredNewerPerson = TranscriptEntry(
            id: UUID(),
            createdAt: base.addingTimeInterval(300),
            content: .user(text: "rare_orchid_token first, then other words, mid_quartz_token and common_word later.")
        )

        entries.append(contentsOf: [
            rareSingle, commonNewer, twoTerms, oneMidTerm, exactPhraseOlder, scatteredNewerPerson
        ])

        let tiePersonOlder = TranscriptEntry(
            id: UUID(),
            createdAt: base.addingTimeInterval(400),
            content: .user(text: "Direct person choice on tie_beacon_key settlement.")
        )
        let tiePersonNewer = TranscriptEntry(
            id: UUID(),
            createdAt: base.addingTimeInterval(450),
            content: .user(text: "Newer direct person choice on tie_beacon_key settlement.")
        )
        let tieAssistantNewest = TranscriptEntry(
            id: UUID(),
            createdAt: base.addingTimeInterval(500),
            content: .assistant(text: "Assistant reply mentioning tie_beacon_key settlement.", isStreaming: false)
        )
        let delegatedEnvelope = TaskMessage(
            senderID: UUID().uuidString,
            senderName: "Parent",
            body: "Delegated parent task mentioning tie_beacon_key settlement."
        ).text(in: .yardlet)
        let tieDelegatedNewest = TranscriptEntry(
            id: UUID(),
            createdAt: base.addingTimeInterval(550),
            content: .user(text: delegatedEnvelope)
        )
        let tieToolNewest = TranscriptEntry(
            id: UUID(),
            createdAt: base.addingTimeInterval(600),
            content: .activity(
                HarnessActivity(id: "c-tie", kind: "command", title: "bash", input: "echo tie_beacon_key", output: "tie_beacon_key"),
                state: .completed
            )
        )
        entries.append(contentsOf: [
            tiePersonOlder, tiePersonNewer, tieAssistantNewest, tieDelegatedNewest, tieToolNewest
        ])

        _ = try await store.syncItems(
            taskID: taskID,
            items: ConversationArchiveProjection.records(from: entries),
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: base.addingTimeInterval(700)
        )

        let oneOfThree = try await store.search(ConversationArchiveSearchQuery(
            query: "absent_one absent_two rare_orchid_token",
            scope: .task(taskID),
            limit: 10
        ))
        XCTAssertEqual(Set(oneOfThree.map(\.itemKey)), Set([
            rareSingle.id.uuidString, twoTerms.id.uuidString,
            exactPhraseOlder.id.uuidString, scatteredNewerPerson.id.uuidString
        ]))

        let rankedThree = try await store.search(ConversationArchiveSearchQuery(
            query: "common_word mid_quartz_token rare_orchid_token",
            scope: .task(taskID),
            limit: 10
        ))
        let rankedKeys = rankedThree.map(\.itemKey)
        XCTAssertEqual(rankedKeys.first, exactPhraseOlder.id.uuidString)
        let idxScattered = try XCTUnwrap(rankedKeys.firstIndex(of: scatteredNewerPerson.id.uuidString))
        let idxTwo = try XCTUnwrap(rankedKeys.firstIndex(of: twoTerms.id.uuidString))
        let idxRare = try XCTUnwrap(rankedKeys.firstIndex(of: rareSingle.id.uuidString))
        let idxCommon = try XCTUnwrap(rankedKeys.firstIndex(of: commonNewer.id.uuidString))
        XCTAssertLessThan(idxScattered, idxTwo)
        XCTAssertLessThan(idxTwo, idxRare)
        XCTAssertLessThan(idxRare, idxCommon)

        let rareVsCommon = try await store.search(ConversationArchiveSearchQuery(
            query: "common_word rare_orchid_token",
            scope: .task(taskID),
            limit: 10
        ))
        let rvcKeys = rareVsCommon.map(\.itemKey)
        XCTAssertLessThan(
            try XCTUnwrap(rvcKeys.firstIndex(of: rareSingle.id.uuidString)),
            try XCTUnwrap(rvcKeys.firstIndex(of: commonNewer.id.uuidString))
        )

        let tieHits = try await store.search(ConversationArchiveSearchQuery(
            query: "tie_beacon_key",
            scope: .task(taskID),
            limit: 10
        ))
        XCTAssertEqual(tieHits.map(\.itemKey), [
            tiePersonNewer.id.uuidString,
            tiePersonOlder.id.uuidString,
            tieToolNewest.id.uuidString,
            tieDelegatedNewest.id.uuidString,
            tieAssistantNewest.id.uuidString
        ])
        XCTAssertEqual(tieHits[0].speaker, .person)
        XCTAssertEqual(tieHits[1].speaker, .person)
        XCTAssertEqual(tieHits[2].speaker, .tool)
        XCTAssertEqual(tieHits[3].speaker, .task)
        XCTAssertEqual(tieHits[4].speaker, .assistant)
    }

    func testKoreanParticleStemToleranceAndTwoCharTerms() async throws {
        let store = SQLiteConversationArchiveStore(databaseURL: makeTempDatabaseURL())
        let taskID = UUID()
        try await store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: taskID,
            harness: HarnessKind.codex.rawValue,
            enrolledReason: .started
        ))

        let base = Date(timeIntervalSince1970: 1_751_100_000)
        let eExact = TranscriptEntry(id: UUID(), createdAt: base, content: .user(text: "오늘 청구 금액을 확정했습니다."))
        let eSubject = TranscriptEntry(id: UUID(), createdAt: base.addingTimeInterval(10), content: .user(text: "최종 금액이 320만원으로 합의되었습니다."))
        let eTopic = TranscriptEntry(id: UUID(), createdAt: base.addingTimeInterval(20), content: .assistant(text: "수정된 금액은 내일 송금 예정입니다.", isStreaming: false))
        let eBare = TranscriptEntry(id: UUID(), createdAt: base.addingTimeInterval(30), content: .assistant(text: "총 금액 및 결제 일정 공유드립니다.", isStreaming: false))
        let ePastPaid = TranscriptEntry(id: UUID(), createdAt: base.addingTimeInterval(35), content: .user(text: "어제 카드 결제했다."))
        let eContract = TranscriptEntry(id: UUID(), createdAt: base.addingTimeInterval(40), content: .user(text: "계약서를 다시 확인했고 API 호출도 정리했습니다."))
        let eProject = TranscriptEntry(id: UUID(), createdAt: base.addingTimeInterval(50), content: .assistant(text: "백그라운드 프로세스 점검을 마쳤습니다.", isStreaming: false))
        let eTwoCharEn = TranscriptEntry(id: UUID(), createdAt: base.addingTimeInterval(60), content: .user(text: "Check db migration plan."))

        _ = try await store.syncItems(
            taskID: taskID,
            items: ConversationArchiveProjection.records(from: [
                eExact, eSubject, eTopic, eBare, ePastPaid, eContract, eProject, eTwoCharEn
            ]),
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: base.addingTimeInterval(70)
        )

        let hitsFromObjectParticle = try await store.search(ConversationArchiveSearchQuery(
            query: "금액을",
            scope: .task(taskID),
            limit: 10
        ))
        XCTAssertEqual(Set(hitsFromObjectParticle.map(\.itemKey)), Set([
            eExact.id.uuidString, eSubject.id.uuidString, eTopic.id.uuidString, eBare.id.uuidString
        ]))
        XCTAssertEqual(hitsFromObjectParticle.first?.itemKey, eExact.id.uuidString)

        let hitsFromTwoCharParticle = try await store.search(ConversationArchiveSearchQuery(
            query: "금액에서",
            scope: .task(taskID),
            limit: 10
        ))
        XCTAssertEqual(Set(hitsFromTwoCharParticle.map(\.itemKey)), Set([
            eExact.id.uuidString, eSubject.id.uuidString, eTopic.id.uuidString, eBare.id.uuidString
        ]))

        let hitsFromThreeCharParticle = try await store.search(ConversationArchiveSearchQuery(
            query: "계약서에서는",
            scope: .task(taskID),
            limit: 10
        ))
        XCTAssertEqual(hitsFromThreeCharParticle.map(\.itemKey), [eContract.id.uuidString])

        let hitsFromMixedParticle = try await store.search(ConversationArchiveSearchQuery(
            query: "API에서",
            scope: .task(taskID),
            limit: 10
        ))
        XCTAssertEqual(hitsFromMixedParticle.map(\.itemKey), [eContract.id.uuidString])

        let hitsTwoCharKo = try await store.search(ConversationArchiveSearchQuery(
            query: "결제",
            scope: .task(taskID),
            limit: 10
        ))
        XCTAssertEqual(Set(hitsTwoCharKo.map(\.itemKey)), Set([eBare.id.uuidString, ePastPaid.id.uuidString]))

        let hitsThreeCharEnding1 = try await store.search(ConversationArchiveSearchQuery(
            query: "결제합니다",
            scope: .task(taskID),
            limit: 10
        ))
        XCTAssertEqual(Set(hitsThreeCharEnding1.map(\.itemKey)), Set([eBare.id.uuidString, ePastPaid.id.uuidString]))

        let hitsThreeCharEnding2 = try await store.search(ConversationArchiveSearchQuery(
            query: "결제했어요",
            scope: .task(taskID),
            limit: 10
        ))
        XCTAssertEqual(Set(hitsThreeCharEnding2.map(\.itemKey)), Set([eBare.id.uuidString, ePastPaid.id.uuidString]))

        let hitsTwoCharEn = try await store.search(ConversationArchiveSearchQuery(
            query: "db",
            scope: .task(taskID),
            limit: 10
        ))
        XCTAssertEqual(hitsTwoCharEn.map(\.itemKey), [eTwoCharEn.id.uuidString])

        let noFalsePositive = try await store.search(ConversationArchiveSearchQuery(
            query: "프로젝트",
            scope: .task(taskID),
            limit: 10
        ))
        XCTAssertTrue(noFalsePositive.isEmpty)
    }

    func testExpanded600CharContextWindowSpeakerAndRangeNeighborLoading() async throws {
        let store = SQLiteConversationArchiveStore(databaseURL: makeTempDatabaseURL())
        let taskID = UUID()
        try await store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: taskID,
            harness: HarnessKind.claudeCode.rawValue,
            enrolledReason: .started
        ))

        let base = Date(timeIntervalSince1970: 1_751_200_000)
        let prefixText = String(repeating: "앞부분맥락테스트 ", count: 60)
        let suffixText = String(repeating: "뒷부분맥락테스트 ", count: 60)
        let longBody = prefixText + "핵심계약조건_마커 " + suffixText

        let entries = [
            TranscriptEntry(id: UUID(), createdAt: base, content: .user(text: "Neighbor before 2")),
            TranscriptEntry(id: UUID(), createdAt: base.addingTimeInterval(1), content: .assistant(text: "Neighbor before 1", isStreaming: false)),
            TranscriptEntry(id: UUID(), createdAt: base.addingTimeInterval(2), content: .user(text: longBody)),
            TranscriptEntry(id: UUID(), createdAt: base.addingTimeInterval(3), content: .assistant(text: "Neighbor after 1", isStreaming: false)),
            TranscriptEntry(id: UUID(), createdAt: base.addingTimeInterval(4), content: .user(text: "Neighbor after 2"))
        ]
        _ = try await store.syncItems(
            taskID: taskID,
            items: ConversationArchiveProjection.records(from: entries),
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: base.addingTimeInterval(5)
        )

        let hits = try await store.search(ConversationArchiveSearchQuery(
            query: "핵심계약조건_마커",
            scope: .task(taskID),
            limit: 5
        ))
        XCTAssertEqual(hits.count, 1)
        let hit = hits[0]
        XCTAssertEqual(hit.position, 2)
        XCTAssertEqual(hit.speaker, .person)
        XCTAssertTrue(hit.snippet.contains("핵심계약조건_마커"))
        XCTAssertGreaterThanOrEqual(hit.snippet.count, 550)
        XCTAssertLessThanOrEqual(hit.snippet.count, 660)

        let neighbors = try await store.loadItems(for: taskID, range: 1..<4)
        XCTAssertEqual(neighbors.map(\.position), [1, 2, 3])
        XCTAssertEqual(neighbors.map(\.itemKey), [
            entries[1].id.uuidString,
            entries[2].id.uuidString,
            entries[3].id.uuidString
        ])
    }

    func testRankedPartialAndKoreanSearchSpeedOn5000Items() async throws {
        let store = SQLiteConversationArchiveStore(databaseURL: makeTempDatabaseURL())
        let taskID = UUID()
        try await store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: taskID,
            harness: HarnessKind.codex.rawValue,
            enrolledReason: .started
        ))

        let base = Date(timeIntervalSince1970: 1_751_300_000)
        var batch: [ConversationArchiveRecordInput] = []
        batch.reserveCapacity(5_000)
        let targetID = UUID()
        for index in 0..<5_000 {
            let entry: TranscriptEntry
            if index == 12 {
                entry = TranscriptEntry(
                    id: targetID,
                    createdAt: base.addingTimeInterval(Double(index)),
                    content: .user(text: "초기 논의에서 외주 금액이 450만원이고 희귀계약마커_5000 조건으로 확정했습니다.")
                )
            } else if index.isMultiple(of: 2) {
                entry = TranscriptEntry(
                    id: UUID(),
                    createdAt: base.addingTimeInterval(Double(index)),
                    content: .user(text: "일반 진행 상황 확인 #\(index): build stability check.")
                )
            } else {
                entry = TranscriptEntry(
                    id: UUID(),
                    createdAt: base.addingTimeInterval(Double(index)),
                    content: .assistant(text: "일반 응답 #\(index): verified build stability.", isStreaming: false)
                )
            }
            batch.append(ConversationArchiveProjection.record(from: entry))
        }

        _ = try await store.syncItems(
            taskID: taskID,
            items: batch,
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: base.addingTimeInterval(5_000)
        )

        let start = ContinuousClock.now
        let hits = try await store.search(ConversationArchiveSearchQuery(
            query: "build 금액을 희귀계약마커_5000",
            scope: .task(taskID),
            limit: 10
        ))
        let elapsed = start.duration(to: .now)
        let elapsedMs = Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1e15

        XCTAssertEqual(hits.first?.itemKey, targetID.uuidString)
        XCTAssertEqual(hits.first?.position, 12)
        XCTAssertEqual(hits.first?.speaker, .person)
        XCTAssertLessThan(elapsedMs, 500.0, "5,000-item ranked partial+Korean search took \(elapsedMs) ms")
        print("ARCHIVE_RANKED_5000_MS=\(String(format: "%.2f", elapsedMs))")
    }

    func testKindsFilteredSearchFindsOlderMatchBeyondPerTermCap() async throws {
        let store = SQLiteConversationArchiveStore(databaseURL: makeTempDatabaseURL())
        let taskID = UUID()
        try await store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: taskID,
            harness: HarnessKind.claudeCode.rawValue,
            enrolledReason: .started
        ))

        let base = Date(timeIntervalSince1970: 1_751_400_000)
        var entries: [TranscriptEntry] = []
        entries.reserveCapacity(360)

        let olderUser = TranscriptEntry(
            id: UUID(),
            createdAt: base,
            content: .user(text: "Initial milestone_filter_term and budget_filter_term agreement.")
        )
        entries.append(olderUser)

        for index in 1...350 {
            entries.append(TranscriptEntry(
                id: UUID(),
                createdAt: base.addingTimeInterval(Double(index)),
                content: .assistant(
                    text: "Assistant reply #\(index) repeating milestone_filter_term and budget_filter_term.",
                    isStreaming: false
                )
            ))
        }

        _ = try await store.syncItems(
            taskID: taskID,
            items: ConversationArchiveProjection.records(from: entries),
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: base.addingTimeInterval(400)
        )

        let singleTermUserHits = try await store.search(ConversationArchiveSearchQuery(
            query: "milestone_filter_term",
            scope: .task(taskID),
            limit: 10,
            kinds: [.userMessage]
        ))
        XCTAssertEqual(singleTermUserHits.map(\.itemKey), [olderUser.id.uuidString])
        XCTAssertEqual(singleTermUserHits.first?.position, 0)

        let multiTermUserHits = try await store.search(ConversationArchiveSearchQuery(
            query: "milestone_filter_term budget_filter_term",
            scope: .task(taskID),
            limit: 10,
            kinds: [.userMessage]
        ))
        XCTAssertEqual(multiTermUserHits.map(\.itemKey), [olderUser.id.uuidString])
        XCTAssertEqual(multiTermUserHits.first?.position, 0)
    }

    func testSnippetScrubsSecretStraddling600CharBoundary() async throws {
        let secret = ["ghp", "_", String(repeating: "d4", count: 20)].joined()
        let secretHead = String(secret.prefix(12))
        let anchor = "boundary_anchor_token"
        let fillerBetween = String(repeating: "a", count: 335)
        let fillerAfter = String(repeating: "z", count: 200)
        let rawText = "Lead context \(anchor) \(fillerBetween) \(secret) \(fillerAfter)"

        let directSnippet = ConversationArchiveSearch.snippet(
            from: rawText,
            normalizedQuery: anchor,
            preferredAnchor: anchor,
            terms: ConversationArchiveSearch.termSpecs(from: anchor)
        ).snippet
        XCTAssertTrue(directSnippet.contains(anchor))
        XCTAssertTrue(directSnippet.contains(CredentialText.marker), directSnippet)
        XCTAssertFalse(directSnippet.contains(secret), directSnippet)
        XCTAssertFalse(directSnippet.contains(secretHead), directSnippet)

        let store = SQLiteConversationArchiveStore(databaseURL: makeTempDatabaseURL())
        let taskID = UUID()
        try await store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: taskID,
            harness: HarnessKind.claudeCode.rawValue,
            enrolledReason: .started
        ))

        let now = Date(timeIntervalSince1970: 1_751_500_000)
        let unscrubbedRecord = ConversationArchiveRecordInput(
            itemKey: UUID().uuidString,
            kind: .userMessage,
            timestamp: now,
            isFinal: true,
            payload: ConversationArchivePayload(text: rawText),
            searchableText: rawText
        )
        _ = try await store.syncItems(
            taskID: taskID,
            items: [unscrubbedRecord],
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: now
        )

        let hits = try await store.search(ConversationArchiveSearchQuery(
            query: anchor,
            scope: .task(taskID),
            limit: 5
        ))
        XCTAssertEqual(hits.count, 1)
        XCTAssertTrue(hits[0].snippet.contains(CredentialText.marker), hits[0].snippet)
        XCTAssertFalse(hits[0].snippet.contains(secret), hits[0].snippet)
        XCTAssertFalse(hits[0].snippet.contains(secretHead), hits[0].snippet)
    }
}
