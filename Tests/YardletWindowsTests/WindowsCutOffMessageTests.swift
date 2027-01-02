import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsCutOffMessageTests: XCTestCase {
    private let task = UUID()

    func testAMessageWaitsForTheSettingsThatWereChangedBeforeIt() async {
        let store = FollowUpQueueStore(repository: SavedQueues())
        for succeeds in [true, false] {
            let gate = WorkUnderWay(), work = gate.begin()
            var hasBegun = false, settled: [String] = []
            let change = Task { @MainActor in
                await store.changeSettings(of: task) {
                    hasBegun = true
                    return await gate.settled()
                }
            }
            while !hasBegun { await Task.yield() }
            let messages = ["first", "second"].map { words in
                Task { @MainActor in
                    let areSettled = await store.settingsAreSettled(for: task)
                    settled.append(words)
                    return areSettled
                }
            }
            for _ in 0..<20 { await Task.yield() }
            XCTAssertEqual(settled, [])
            let elsewhere = await store.settingsAreSettled(for: UUID())
            XCTAssertTrue(elsewhere)
            gate.end(work, succeeded: succeeds)
            for message in messages {
                let areSettled = await message.value
                XCTAssertEqual(areSettled, succeeds)
            }
            let hasChanged = await change.value
            XCTAssertEqual(hasChanged, succeeds)
            XCTAssertEqual(settled, ["first", "second"])
            let afterwards = await store.settingsAreSettled(for: task)
            XCTAssertTrue(afterwards, "a failure is told once")
        }
    }

    func testMessagesThatWaitedGoOnInTheOrderTheyCame() async {
        let words = ["first", "second", "third"]
        for round in 0..<400 {
            let works = WorkUnderWay(), work = works.begin(), stretch = works.current
            var begun = 0, settled: [String] = []
            let messages = words.map { one in
                Task { @MainActor in
                    begun += 1
                    let succeeded = await stretch?.settled()
                    settled.append(one)
                    return succeeded
                }
            }
            while begun < words.count { await Task.yield() }
            works.end(work, succeeded: false)
            let late = await stretch?.settled()
            XCTAssertEqual(settled, words, "round \(round)")
            XCTAssertEqual(late, false)
            for message in messages {
                let succeeded = await message.value
                XCTAssertEqual(succeeded, false)
            }
        }
    }

    func testAMessageNotYetHandedOverGoesOutItselfAfterTheRestart() {
        let disk = SavedQueues()
        let before = FollowUpQueueStore(repository: disk)
        before.append(QueuedFollowUp(draft: CodexComposerDraft("Later")), to: task)
        let picture = CodexUserInput.localImage(URL(filePath: "C:/work/화면.png"), detail: .auto)
        let message = QueuedFollowUp(draft: CodexComposerDraft(inputs: [.text("안녕하세요"), picture]), unstartedEntryID: UUID())
        before.startSending(message, in: task)

        let after = FollowUpQueueStore(repository: disk)
        after.load(for: [task])
        XCTAssertEqual(after.queue(for: task).map(\.draft.text), ["안녕하세요", "Later"])
        XCTAssertEqual(after.queue(for: task).first?.draft, message.draft)
        XCTAssertEqual(after.queue(for: task).first?.state, .pending)
        XCTAssertEqual(after.queue(for: task).first?.unstartedEntryID, message.unstartedEntryID)
        XCTAssertEqual(after.unsentSessionIDs, [task])

        let closedAgain = FollowUpQueueStore(repository: disk)
        closedAgain.load(for: [task])
        closedAgain.settledMessagesTakenBack()
        let next = FollowUpQueueStore(repository: disk)
        next.load(for: [task])
        XCTAssertEqual(next.queue(for: task).map(\.draft.text), ["안녕하세요", "Later"])
        XCTAssertEqual(next.unsentSessionIDs, [task], "It is known until it goes out")
        XCTAssertEqual(next.takeUnsent(task), message.id)
        XCTAssertNil(next.takeUnsent(task))
        XCTAssertTrue(next.takeUnsure().isEmpty)

        let last = FollowUpQueueStore(repository: disk)
        last.load(for: [task])
        XCTAssertEqual(last.queue(for: task).count, 2)
        XCTAssertTrue(last.unsentSessionIDs.isEmpty)
    }

    func testOneSavedMessageThatCannotBeReadDoesNotTakeTheOthersWithIt() throws {
        let suite = "YardletTests.queue.\(UUID().uuidString)", key = "queue." + task.uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let saved = UserDefaultsCodexQueueRepository(defaults: defaults, keyPrefix: "queue.")
        saved.save(["First", "Second", "Third"].map { QueuedFollowUp(draft: CodexComposerDraft($0)) }, for: task)
        XCTAssertEqual(saved.load(for: task).count, 3)
        let list = try JSONSerialization.jsonObject(with: XCTUnwrap(defaults.data(forKey: key)))
        var entries = try XCTUnwrap(list as? [[String: Any]])
        entries[1]["state"] = "of a later version"
        defaults.set(try JSONSerialization.data(withJSONObject: entries), forKey: key)
        XCTAssertEqual(saved.load(for: task).map(\.draft.text), ["First", "Third"])
        defaults.set(Data("no list".utf8), forKey: key)
        XCTAssertTrue(saved.load(for: task).isEmpty)
    }

    func testAMessageLeftForMoreThanADayWaitsForThePerson() {
        let disk = SavedQueues(), now = Date()
        let message = QueuedFollowUp(draft: CodexComposerDraft("Build it"), enqueuedAt: now)
        FollowUpQueueStore(repository: disk).startSending(message, in: task)
        let after = FollowUpQueueStore(repository: disk)
        after.load(for: [task], now: now.addingTimeInterval(RestartResumePolicy.maxAge))
        XCTAssertEqual(after.queue(for: task).map(\.state), [.failed])
        XCTAssertTrue(after.unsentSessionIDs.isEmpty)
        XCTAssertTrue(after.takeUnsure().isEmpty)
    }

    func testAMessageThatFailedOrWaitsInAPausedQueueIsLeftToThePerson() {
        let disk = SavedQueues()
        let message = QueuedFollowUp(draft: CodexComposerDraft("Build it"))
        FollowUpQueueStore(repository: disk).startSending(message, in: task)
        let paused = FollowUpQueueStore(repository: disk)
        paused.load(for: [task])
        XCTAssertTrue(paused.pause(task))
        XCTAssertTrue(paused.unsentSessionIDs.isEmpty)
        let next = FollowUpQueueStore(repository: disk)
        next.load(for: [task])
        XCTAssertEqual(next.queue(for: task).map(\.id), [message.id])
        XCTAssertTrue(next.unsentSessionIDs.isEmpty)

        let other = UUID(), failing = QueuedFollowUp(draft: CodexComposerDraft("Test it"))
        FollowUpQueueStore(repository: disk).startSending(failing, in: other)
        let failed = FollowUpQueueStore(repository: disk)
        failed.load(for: [other])
        XCTAssertTrue(failed.markFailed(failing.id, message: "No picture", in: other))
        let again = FollowUpQueueStore(repository: disk)
        again.load(for: [other])
        XCTAssertEqual(again.queue(for: other).map(\.state), [.failed])
        XCTAssertEqual(again.queue(for: other).map(\.failureMessage), ["No picture"])
        XCTAssertTrue(again.unsentSessionIDs.isEmpty)
    }

    func testAMessageTakenOffTheQueueDoesNotComeBack() {
        let disk = SavedQueues()
        let message = QueuedFollowUp(draft: CodexComposerDraft("Build it"))
        FollowUpQueueStore(repository: disk).startSending(message, in: task)
        let after = FollowUpQueueStore(repository: disk)
        after.load(for: [task])
        after.remove(message.id, from: task)
        let again = FollowUpQueueStore(repository: disk)
        again.load(for: [task])
        XCTAssertTrue(again.queue(for: task).isEmpty)
        XCTAssertTrue(again.unsentSessionIDs.isEmpty)
        XCTAssertTrue(disk.loadOutgoing(for: task).isEmpty)
    }

    func testAMessageThatMayHaveArrivedIsShownAndNotSentByItself() async {
        let disk = SavedQueues()
        let before = FollowUpQueueStore(repository: disk)
        let message = QueuedFollowUp(draft: CodexComposerDraft("Build it"))
        before.append(message, to: task)
        let isHandedOver = await before.handOver(message, in: task)
        XCTAssertTrue(isHandedOver)
        XCTAssertEqual(disk.settled, 1)

        let after = FollowUpQueueStore(repository: disk)
        after.load(for: [task])
        XCTAssertEqual(after.queue(for: task).map(\.id), [message.id])
        XCTAssertEqual(after.queue(for: task).first?.state, .failed)
        XCTAssertEqual(after.queue(for: task).first?.failureMessage, FollowUpPolicy.unsureMessage)
        XCTAssertTrue(after.unsentSessionIDs.isEmpty)

        let closedAgain = FollowUpQueueStore(repository: disk)
        closedAgain.load(for: [task])
        XCTAssertEqual(closedAgain.queue(for: task).map(\.state), [.failed])
        XCTAssertEqual(closedAgain.takeUnsure()[task]?.map(\.item.id), [message.id])
        XCTAssertTrue(closedAgain.takeUnsure().isEmpty)
        closedAgain.settledMessagesTakenBack()
        XCTAssertTrue(disk.loadOutgoing(for: task).isEmpty)
        let last = FollowUpQueueStore(repository: disk)
        last.load(for: [task])
        XCTAssertEqual(last.queue(for: task).map(\.id), [message.id])
        XCTAssertTrue(last.takeUnsure().isEmpty)
    }

    func testAMessageThatArrivedLeavesNothingBehind() async {
        let disk = SavedQueues()
        let queue = FollowUpQueueStore(repository: disk)
        let message = QueuedFollowUp(draft: CodexComposerDraft("Build it"))
        queue.startSending(message, in: task)
        _ = await queue.handOver(message, in: task)
        queue.doneSending(message.id, in: task)
        XCTAssertTrue(disk.loadOutgoing(for: task).isEmpty)
        queue.startSending(message, in: task)
        queue.discard(task)
        XCTAssertTrue(disk.loadOutgoing(for: task).isEmpty)
    }

    func testNothingIsHandedOverOnceYardletQuits() async {
        let disk = SavedQueues()
        let queue = FollowUpQueueStore(repository: disk)
        let first = QueuedFollowUp(draft: CodexComposerDraft("One"))
        queue.startSending(first, in: task)
        disk.onSettle = { queue.stopForQuit() }
        let isFirstHandedOver = await queue.handOver(first, in: task)
        XCTAssertFalse(isFirstHandedOver)
        XCTAssertNil(disk.loadOutgoing(for: task).first?.handedAt)
        let isHandedOver = await queue.handOver(first, in: task)
        XCTAssertFalse(isHandedOver)
        XCTAssertEqual(disk.loadOutgoing(for: task).map(\.item.id), [first.id])
        XCTAssertEqual(disk.settled, 1)
    }

    func testTheMessageReplacesTheContinuationOfTheTurnBeforeIt() throws {
        let now = Date()
        let sessions = (0..<4).map { _ in Self.session() }
        let entries = sessions.prefix(3).map(Self.entry)
        let record = RestartResumeRecord(trigger: .update, recordedAt: now, entries: Array(entries))
        let messages = CutOffMessages(arrived: [sessions[2].id, sessions[3].id], unsure: [sessions[1].id])
        let applied = try XCTUnwrap(messages.applied(to: record, unsent: [sessions[0].id], sessions: sessions, now: now))
        XCTAssertEqual(applied.entries.map(\.sessionID), [sessions[2].id, sessions[3].id])
        XCTAssertEqual(applied.trigger, .update)
        XCTAssertNil(CutOffMessages().applied(to: nil, unsent: [], sessions: sessions, now: now))
        XCTAssertEqual(CutOffMessages().applied(to: record, unsent: [], sessions: sessions, now: now), record)
    }

    func testClaudesTranscriptTellsWhetherAMessageArrived() throws {
        let config = FileManager.default.temporaryDirectory
            .appending(path: "yardlet 전달 \(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: config) }
        let project = config.appending(path: "projects/C--work", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let conversation = UUID().uuidString.lowercased()
        let handedAt = Date(timeIntervalSince1970: 1_700_000_000)
        func line(_ content: JSONValue, at date: Date, isMeta: Bool = false) throws -> Data {
            try JSONEncoder().encode(JSONValue.object([
                "type": .string("user"), "uuid": .string(UUID().uuidString), "sessionId": .string(conversation),
                "timestamp": .string(date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))),
                "isMeta": .bool(isMeta), "message": .object(["role": .string("user"), "content": content])
            ])) + Data([10])
        }
        let result = JSONValue.array([.object(["type": .string("tool_result"), "content": .string("Done")])])
        let blocks = JSONValue.array([.object(["type": .string("text"), "text": .string("새 메시지")])])
        let lines = [try line(.string("Before"), at: handedAt.addingTimeInterval(-5)),
                     try line(blocks, at: handedAt.addingTimeInterval(1)),
                     try line(result, at: handedAt.addingTimeInterval(2)),
                     try line(.string("Notice"), at: handedAt.addingTimeInterval(3), isMeta: true)]
        try lines.reduce(Data(), +).write(to: project.appending(path: "\(conversation).jsonl"))
        let reader = ClaudeSubagentTranscriptReader(configDirectory: config)
        XCTAssertEqual(try reader.requestTexts(since: handedAt, sessionID: conversation), ["새 메시지"])
        XCTAssertEqual(try reader.requestTexts(since: handedAt, sessionID: UUID().uuidString.lowercased()), [])
    }

    func testOnlyATurnThatWasCutOffIsContinued() {
        let now = Date()
        let cut = Self.session(), ended = Self.session(.completed), stopped = Self.session(.none), queued = Self.session(.completed)
        let sessions = [cut, ended, stopped, queued]
        let record = RestartResumeRecord(trigger: .quit, recordedAt: now, entries: sessions.map(Self.entry))
        let plan = RestartResumePolicy.plan(for: record, sessions: sessions, sendingQueue: [queued.id], now: now, isOn: true)
        XCTAssertEqual(Set(plan.atLaunch), [cut.id, queued.id])
        XCTAssertEqual(Set(plan.entries.keys), [cut.id])
        XCTAssertTrue(plan.whenOpened.isEmpty)
    }

    func testAStoreReadAfterACrashTellsACutOffTurnFromAnEndedOne() async throws {
        var running = Self.session(.none), ended = Self.session(.completed)
        running.status = .running
        ended.status = .ready
        let store = SessionStore(repository: InMemorySessionRepository(sessions: [running, ended]))
        try await store.restore()
        XCTAssertEqual(store.sessions.first { $0.id == running.id }?.completionState, .interrupted)
        XCTAssertEqual(store.sessions.first { $0.id == ended.id }?.completionState, .completed)
    }

    func testShellOutputLeftOverIsDueForADay() throws {
        let now = Date()
        let left = ClaudeShellDelivery(entryID: UUID(), text: "output", finishedAt: now.addingTimeInterval(-60))
        XCTAssertTrue(left.isDue(afterRestartAt: now))
        XCTAssertFalse(left.isDue(afterRestartAt: now.addingTimeInterval(RestartResumePolicy.maxAge)))
        let earlier = try JSONDecoder().decode(ClaudeShellDelivery.self, from: Data(
            #"{"entryID":"\#(UUID().uuidString)","text":"output"}"#.utf8))
        XCTAssertFalse(earlier.isDue(afterRestartAt: now))
        XCTAssertEqual(try JSONDecoder().decode(ClaudeShellDelivery.self, from: JSONEncoder().encode(left)).entryID, left.entryID)
    }

    static func session(_ completionState: SessionCompletionState = .interrupted) -> SessionRecord {
        SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "C:/work", directoryHint: .isDirectory),
                      runtimeExecutableURL: URL(filePath: "C:/tools/agent.exe"), title: "Task", status: .ready,
                      providerSessionID: UUID().uuidString, completionState: completionState)
    }

    static func entry(_ session: SessionRecord) -> RestartResumeRecord.Entry {
        RestartResumeRecord.Entry(sessionID: session.id, harness: session.harness,
            providerSessionID: session.providerSessionID ?? "", connection: session.connection, wasWaitingForApproval: false)
    }
}

private final class SavedQueues: CodexQueueRepository {
    private var queues: [UUID: [QueuedFollowUp]] = [:]
    private var outgoing: [UUID: [OutgoingMessage]] = [:]
    private var paused = Set<UUID>()
    private(set) var settled = 0
    var onSettle: (@MainActor () -> Void)?

    func load(for sessionID: UUID) -> [QueuedFollowUp] { queues[sessionID] ?? [] }
    func save(_ queue: [QueuedFollowUp], for sessionID: UUID) { queues[sessionID] = queue }
    func remove(for sessionID: UUID) { queues[sessionID] = nil }
    func isPaused(for sessionID: UUID) -> Bool { paused.contains(sessionID) }
    func setPaused(_ isPaused: Bool, for sessionID: UUID) {
        if isPaused { paused.insert(sessionID) } else { paused.remove(sessionID) }
    }
    func loadShellDeliveries(for sessionID: UUID) -> [ClaudeShellDelivery] { [] }
    func saveShellDeliveries(_ deliveries: [ClaudeShellDelivery], for sessionID: UUID) {}
    func loadOutgoing(for sessionID: UUID) -> [OutgoingMessage] { outgoing[sessionID] ?? [] }
    func saveOutgoing(_ messages: [OutgoingMessage], for sessionID: UUID) { outgoing[sessionID] = messages }

    @MainActor
    func settle() async {
        settled += 1
        onSettle?()
    }
}
