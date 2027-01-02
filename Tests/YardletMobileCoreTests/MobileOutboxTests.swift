import Foundation
import XCTest
import YardletMobileCore
import YardletRemote

@MainActor
private final class FakeLink: MobileOutboxLink {
    var connections: [String: MobileOutboxConnection] = [:]
    var outcomes: [MobileOutboxSendOutcome] = []
    var sent: [(mac: String, message: MobileQueuedMessage)] = []
    var holdsSends = false
    var repeats = true
    var repeatAsks: [String] = []
    private var parked: [CheckedContinuation<Void, Never>] = []

    func connect(_ mac: String, number: Int = 1, safe: Bool? = true) {
        connections[mac] = MobileOutboxConnection(id: AnyHashableSendable("\(mac)#\(number)"), resendsSafely: safe)
    }

    func connection(to macID: String) -> MobileOutboxConnection? { connections[macID] }

    func send(_ message: MobileQueuedMessage, on connection: MobileOutboxConnection,
              to macID: String) async -> MobileOutboxSendOutcome {
        sent.append((macID, message))
        if holdsSends { await withCheckedContinuation { parked.append($0) } }
        return outcomes.isEmpty ? .sent : outcomes.removeFirst()
    }

    func mayRepeat(_ message: MobileQueuedMessage, to macID: String) async -> Bool {
        repeatAsks.append(message.id)
        return repeats
    }

    var parkedCount: Int { parked.count }

    func release() {
        holdsSends = false
        let waiting = parked
        parked = []
        for continuation in waiting { continuation.resume() }
    }
}

@MainActor
private final class MemoryStore: MobileOutboxStoring {
    var queues: [String: [MobileQueuedMessage]] = [:]
    func load(macID: String) -> [MobileQueuedMessage] { queues[macID] ?? [] }
    func save(_ messages: [MobileQueuedMessage], macID: String) { queues[macID] = messages.isEmpty ? nil : messages }
    func clear(macID: String) { queues[macID] = nil }
    func keepOnly(_ macIDs: Set<String>) { queues = queues.filter { macIDs.contains($0.key) } }
}

@MainActor
final class MobileOutboxTests: XCTestCase {
    private var link: FakeLink!
    private var store: MemoryStore!
    private var outbox: MobileOutbox!
    private var time = Date(timeIntervalSince1970: 1_800_000_000)
    private var ids = 0

    override func setUp() async throws {
        link = FakeLink()
        store = MemoryStore()
        outbox = MobileOutbox(store: store, link: link, now: { [unowned self] in time }, newID: { [unowned self] in
            ids += 1
            return "id-\(ids)"
        })
    }

    private func settle(_ condition: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let end = ContinuousClock.now + .seconds(5)
        while !condition() {
            if ContinuousClock.now > end { return XCTFail("timed out", file: file, line: line) }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func idle() async {
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(20))
    }

    func testSendsAtOnceWithItsIDWhenConnected() async {
        link.connect("A")
        outbox.switchMac("A")
        let outcome = await outbox.submit(macID: "A", taskID: "t", text: "  hello  ").outcome
        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(link.sent.map(\.message.text), ["hello"])
        XCTAssertEqual(link.sent.first?.message.request,
                       .sendMessage(taskID: "t", text: "hello", followUp: nil, clientMessageID: "id-1"))
        XCTAssertTrue(outbox.messages.isEmpty)
        XCTAssertNil(store.queues["A"])
    }

    func testWaitsWhileOfflineAndGoesOnceTheSnapshotCame() async {
        outbox.switchMac("A")
        let outcome = await outbox.submit(macID: "A", taskID: "t", text: "later").outcome
        XCTAssertEqual(outcome, .queued)
        XCTAssertEqual(outbox.rows(for: "t").map(\.phase), [.waiting])
        XCTAssertEqual(store.queues["A"]?.count, 1)
        link.connect("A", safe: nil)
        outbox.kick()
        await idle()
        XCTAssertTrue(link.sent.isEmpty)
        link.connect("A", safe: true)
        outbox.kick()
        await settle { self.outbox.messages.isEmpty }
        XCTAssertEqual(link.sent.map(\.message.id), ["id-1"])
    }

    func testUntilTriedWaitsForTheMacAndATimeoutLeavesItQueued() async {
        outbox.switchMac("A")
        let first = Task { await self.outbox.submit(macID: "A", taskID: "t", text: "now", untilTried: true).outcome }
        await idle()
        link.connect("A")
        outbox.kick()
        let sent = await first.value
        XCTAssertEqual(sent, .sent)
        link.connections = [:]
        let late = await MobileDeadline.first(within: .milliseconds(50)) {
            await self.outbox.submit(macID: "A", taskID: "t", text: "later", untilTried: true).outcome
        }
        XCTAssertNil(late)
        XCTAssertEqual(outbox.messages.map(\.text), ["later"])
        link.outcomes = [.sent, .refused(RemoteError(.notFound))]
        link.connect("A", number: 2)
        let refused = await outbox.submit(macID: "A", taskID: "u", text: "no", untilTried: true).outcome
        XCTAssertEqual(refused, .refused(RemoteError(.notFound)))
    }

    func testUntilTriedDoesNotWaitBehindAStuckMessage() async {
        link.connect("A")
        outbox.switchMac("A")
        link.outcomes = [.refused(RemoteError(.notFound))]
        _ = await outbox.submit(macID: "A", taskID: "t", text: "refused")
        let start = ContinuousClock.now
        let outcome = await outbox.submit(macID: "A", taskID: "t", text: "behind", untilTried: true).outcome
        XCTAssertEqual(outcome, .queued)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
        XCTAssertEqual(outbox.messages.map(\.text), ["refused", "behind"])
    }

    func testEmptyWordsAreNotQueued() async {
        outbox.switchMac("A")
        let outcome = await outbox.submit(macID: "A", taskID: "t", text: " \n ").outcome
        XCTAssertEqual(outcome, .refused(RemoteError(.emptyMessage)))
        XCTAssertTrue(outbox.messages.isEmpty)
    }

    func testNoAnswerResendsTheSameIDOnlyToAMacThatDeduplicates() async {
        link.connect("A")
        outbox.switchMac("A")
        link.outcomes = [.unknown]
        _ = await outbox.submit(macID: "A", taskID: "t", text: "once")
        XCTAssertEqual(outbox.rows(for: "t").map(\.phase), [.sending])
        XCTAssertEqual(outbox.rows(for: "t").map(\.editable), [false])
        link.connect("A", number: 2)
        outbox.kick()
        await settle { self.outbox.messages.isEmpty }
        XCTAssertEqual(link.sent.map(\.message.id), ["id-1", "id-1"])
    }

    func testNoAnswerIsNotRepeatedWhileTheMacSaysASwitchWaits() async {
        link.connect("A")
        outbox.switchMac("A")
        link.outcomes = [.unknown]
        _ = await outbox.submit(macID: "A", taskID: "t", text: "once")
        XCTAssertEqual(link.repeatAsks, [])
        link.repeats = false
        link.connect("A", number: 2)
        outbox.kick()
        await settle { self.outbox.rows(for: "t").map(\.phase) == [.unsure] }
        XCTAssertEqual(link.sent.map(\.message.id), ["id-1"])
        XCTAssertEqual(link.repeatAsks, ["id-1"])
        XCTAssertEqual(store.queues["A"]?.first?.state, .unsure)
        outbox.sendNow("id-1")
        await settle { self.outbox.messages.isEmpty }
        XCTAssertEqual(link.sent.count, 2)
        XCTAssertEqual(link.repeatAsks, ["id-1"])
    }

    func testOlderMacMakesAnUnansweredMessageUnsureAndNeverResendsIt() async {
        link.connect("A", safe: false)
        outbox.switchMac("A")
        link.outcomes = [.unknown]
        _ = await outbox.submit(macID: "A", taskID: "t", text: "maybe there")
        XCTAssertEqual(outbox.rows(for: "t").map(\.phase), [.unsure])
        link.connect("A", number: 2, safe: false)
        outbox.kick()
        await idle()
        XCTAssertEqual(link.sent.count, 1)
        XCTAssertEqual(outbox.rows(for: "t").first?.editable, true)
        outbox.sendNow("id-1")
        await settle { self.outbox.messages.isEmpty }
        XCTAssertEqual(link.sent.count, 2)
    }

    func testTriedMessageTurnsUnsureWhenTheNextMacTurnsOutOlder() async {
        store.queues["A"] = [MobileQueuedMessage(id: "m", taskID: "t", text: "x", writtenAt: time, tried: true)]
        link.connect("A", safe: false)
        outbox.switchMac("A")
        await idle()
        XCTAssertTrue(link.sent.isEmpty)
        XCTAssertEqual(outbox.rows(for: "t").map(\.phase), [.unsure])
        XCTAssertEqual(store.queues["A"]?.first?.state, .unsure)
    }

    func testOldMessagesAskBeforeGoingAndHoldLaterOnesOfTheirTask() async {
        store.queues["A"] = [
            MobileQueuedMessage(id: "old", taskID: "t", text: "old", writtenAt: time.addingTimeInterval(-12 * 3600)),
            MobileQueuedMessage(id: "next", taskID: "t", text: "next", writtenAt: time),
            MobileQueuedMessage(id: "other", taskID: "u", text: "other", writtenAt: time)
        ]
        link.connect("A")
        outbox.switchMac("A")
        await settle { self.outbox.messages.count == 2 }
        await idle()
        XCTAssertEqual(link.sent.map(\.message.id), ["other"])
        XCTAssertEqual(outbox.rows(for: "t").map(\.phase), [.stale, .waiting])
        outbox.sendNow("old")
        await settle { self.outbox.messages.isEmpty }
        XCTAssertEqual(link.sent.map(\.message.id), ["other", "old", "next"])
    }

    func testRefusalFailsTheMessageWithoutRetrying() async {
        link.connect("A")
        outbox.switchMac("A")
        link.outcomes = [.refused(RemoteError(.notFound))]
        let outcome = await outbox.submit(macID: "A", taskID: "t", text: "to a gone task").outcome
        XCTAssertEqual(outcome, .refused(RemoteError(.notFound)))
        XCTAssertEqual(outbox.rows(for: "t").map(\.phase), [.failed])
        XCTAssertEqual(outbox.messages.first?.failure?.code, .notFound)
        outbox.kick()
        await idle()
        XCTAssertEqual(link.sent.count, 1)
        XCTAssertTrue(outbox.edit("id-1", text: "fixed"))
        await settle { self.outbox.messages.isEmpty }
        XCTAssertEqual(link.sent.last?.message.id, "id-2")
        XCTAssertEqual(link.sent.last?.message.text, "fixed")
    }

    func testRateLimitWaitsAndGoesAgain() async {
        link.connect("A")
        outbox.switchMac("A")
        link.outcomes = [.refused(RemoteError(.rateLimited))]
        let outcome = await outbox.submit(macID: "A", taskID: "t", text: "burst").outcome
        XCTAssertEqual(outcome, .queued)
        XCTAssertEqual(outbox.rows(for: "t").map(\.phase), [.waiting])
        await settle { self.outbox.messages.isEmpty }
        XCTAssertEqual(link.sent.map(\.message.id), ["id-1", "id-1"])
    }

    func testAgeComesFromTheQueuesOwnClock() async {
        time = Date(timeIntervalSince1970: 4_000_000_000)
        outbox = MobileOutbox(store: store, link: link, now: { [unowned self] in time }, newID: { "fresh" })
        outbox.switchMac("A")
        outbox.enqueue(macID: "A", taskID: "t", text: "now")
        time = Date(timeIntervalSince1970: 1_000_000_000)
        outbox.kick()
        XCTAssertEqual(outbox.rows(for: "t").map(\.phase), [.waiting])
        time = Date(timeIntervalSince1970: 4_000_000_000 + 12 * 3600)
        outbox.kick()
        XCTAssertEqual(outbox.rows(for: "t").map(\.phase), [.stale])
    }

    func testCancelAndEditOnlyWhatHasNotGone() async {
        outbox.switchMac("A")
        outbox.enqueue(macID: "A", taskID: "t", text: "first")
        outbox.enqueue(macID: "A", taskID: "t", text: "second")
        XCTAssertTrue(outbox.edit("id-1", text: "first, fixed"))
        XCTAssertEqual(outbox.messages.map(\.id), ["id-3", "id-2"])
        XCTAssertFalse(outbox.edit("id-3", text: "  "))
        outbox.cancel("id-2")
        XCTAssertEqual(outbox.messages.map(\.text), ["first, fixed"])
        XCTAssertEqual(store.queues["A"]?.map(\.text), ["first, fixed"])
    }

    func testMessageOnItsWayCannotBeEdited() async {
        link.connect("A")
        link.holdsSends = true
        outbox.switchMac("A")
        outbox.enqueue(macID: "A", taskID: "t", text: "going")
        await settle { self.link.parkedCount == 1 }
        XCTAssertEqual(outbox.rows(for: "t").map(\.phase), [.sending])
        XCTAssertFalse(outbox.edit("id-1", text: "changed"))
        link.release()
        await settle { self.outbox.messages.isEmpty }
        XCTAssertEqual(link.sent.map(\.message.text), ["going"])
    }

    func testSwitchingMacsMidSendKeepsEachQueueToItsMac() async {
        link.connect("A")
        link.connect("B")
        link.holdsSends = true
        link.outcomes = [.refused(RemoteError(.notFound))]
        outbox.switchMac("A")
        outbox.enqueue(macID: "A", taskID: "t", text: "for A")
        await settle { self.link.parkedCount == 1 }
        store.queues["B"] = [MobileQueuedMessage(id: "b", taskID: "u", text: "for B", writtenAt: time)]
        outbox.switchMac("B")
        XCTAssertEqual(outbox.messages.map(\.id), ["b"])
        link.release()
        await settle { self.outbox.messages.isEmpty }
        XCTAssertEqual(link.sent.map(\.mac), ["A", "B"])
        XCTAssertEqual(link.sent.map(\.message.id), ["id-1", "b"])
        XCTAssertEqual(store.queues["A"]?.map(\.state), [.failed])
        XCTAssertNil(store.queues["B"])
    }

    func testNeverSendsOnAnotherMacsConnection() async {
        link.connect("B")
        outbox.switchMac("A")
        outbox.enqueue(macID: "A", taskID: "t", text: "only A")
        await idle()
        XCTAssertTrue(link.sent.isEmpty)
    }

    func testEnqueueForAnotherMacGoesToItsStoredQueue() async {
        link.connect("A")
        outbox.switchMac("A")
        let outcome = await outbox.submit(macID: "B", taskID: "u", text: "reply").outcome
        XCTAssertEqual(outcome, .queued)
        XCTAssertTrue(outbox.messages.isEmpty)
        XCTAssertEqual(store.queues["B"]?.map(\.text), ["reply"])
        XCTAssertTrue(link.sent.isEmpty)
    }

    func testForgettingAMacWipesItsQueue() async {
        outbox.switchMac("A")
        outbox.enqueue(macID: "A", taskID: "t", text: "a")
        store.queues["B"] = [MobileQueuedMessage(id: "b", taskID: "u", text: "b", writtenAt: time)]
        store.queues["C"] = [MobileQueuedMessage(id: "c", taskID: "u", text: "c", writtenAt: time)]
        outbox.forgetMac("A")
        XCTAssertNil(outbox.macID)
        XCTAssertTrue(outbox.messages.isEmpty)
        XCTAssertNil(store.queues["A"])
        outbox.keepOnly(["B"])
        XCTAssertEqual(Set(store.queues.keys), ["B"])
        outbox.enqueue(macID: "A", taskID: "t", text: "late")
        XCTAssertNil(store.queues["A"]?.first { $0.text == "a" })
    }

    func testRulesKeepOrderAndClassifyResponses() {
        let ended = RemoteResponse.failure("1", RemoteError(.unavailable))
        XCTAssertEqual(MobileOutboxRules.outcome(of: RemoteResponse(re: "1"), connectionEnded: true, wentOut: true), .sent)
        XCTAssertEqual(MobileOutboxRules.outcome(of: ended, connectionEnded: true, wentOut: true), .unknown)
        XCTAssertEqual(MobileOutboxRules.outcome(of: ended, connectionEnded: true, wentOut: false), .notSent)
        XCTAssertEqual(MobileOutboxRules.outcome(of: ended, connectionEnded: false, wentOut: true),
                       .refused(RemoteError(.unavailable)))
    }

    func testSealedStoreRoundTripsAndStaysOutOfBackups() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "outbox-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var key: Data? = MobileOutboxCodec.newKey()
        let store = MobileOutboxFileStore(folder: folder, key: { key })
        let message = MobileQueuedMessage(id: "m", taskID: "t", text: "secret words", followUp: .steer,
                                          writtenAt: Date(timeIntervalSince1970: 1_800_000_000.5), tried: true,
                                          state: .failed, failure: RemoteError(.notFound, "gone"))
        store.save([message], macID: "A")
        let raw = try Data(contentsOf: store.fileURL(macID: "A"))
        XCTAssertNil(raw.range(of: Data("secret".utf8)))
        XCTAssertEqual(store.load(macID: "A"), [message])
        XCTAssertNotEqual(store.fileURL(macID: "A"), store.fileURL(macID: "B"))
        XCTAssertEqual(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        store.save([message], macID: "B")
        store.keepOnly(["B"])
        XCTAssertEqual(store.load(macID: "A"), [])
        XCTAssertEqual(store.load(macID: "B").count, 1)
        let sealedB = try Data(contentsOf: store.fileURL(macID: "B"))
        try sealedB.write(to: store.fileURL(macID: "A"))
        XCTAssertEqual(store.load(macID: "A"), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(macID: "A").path))
        let unlockedKey = key
        key = nil
        XCTAssertEqual(store.load(macID: "B"), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.fileURL(macID: "B").path))
        key = unlockedKey
        XCTAssertEqual(store.load(macID: "B").count, 1)
        key = MobileOutboxCodec.newKey()
        XCTAssertEqual(store.load(macID: "B"), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(macID: "B").path))
        store.save([], macID: "B")
        store.clear(macID: "B")
    }

    func testStoredMessagesWithUnknownFieldsStillLoad() throws {
        let json = #"[{"id":"m","taskID":"t","text":"x","writtenAt":1800000000000,"state":"waiting","failure":{"code":"someday","message":"?"}}]"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let messages = try decoder.decode([MobileQueuedMessage].self, from: Data(json.utf8))
        XCTAssertEqual(messages.first?.state, .waiting)
        XCTAssertNil(messages.first?.failure)
    }
}
