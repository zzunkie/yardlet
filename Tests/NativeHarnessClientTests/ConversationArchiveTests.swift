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

        _ = try await store.syncItems(
            taskID: taskID,
            items: ConversationArchiveProjection.records(from: [userEntry, toolEntry]),
            anchorKey: nil,
            droppedFromHead: 0,
            isFullSnapshot: true,
            timestamp: Date(timeIntervalSince1970: 1_750_200_010)
        )

        let items = try await store.loadItems(for: taskID)
        XCTAssertEqual(items.count, 2)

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
        let headSearch = try await store.search(ConversationArchiveSearchQuery(query: "한국어시작", scope: .task(taskID)))
        XCTAssertEqual(headSearch.count, 1)
        let tailSearch = try await store.search(ConversationArchiveSearchQuery(query: "한국어끝", scope: .task(taskID)))
        XCTAssertEqual(tailSearch.count, 1)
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
            let entry = TranscriptEntry(
                id: UUID(uuidString: key) ?? UUID(),
                createdAt: baseDate.addingTimeInterval(Double(index)),
                content: index.isMultiple(of: 2)
                    ? .user(text: text)
                    : .assistant(text: text, isStreaming: false)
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

        let toolHits = try await store.search(ConversationArchiveSearchQuery(query: "금액을", scope: .task(taskID)))
        XCTAssertEqual(toolHits.count, 1)
        XCTAssertEqual(toolHits[0].kind, .toolCall)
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
}
