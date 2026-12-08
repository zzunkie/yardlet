import Foundation
import XCTest
import YardletMobileCore
import YardletRemote

@MainActor
private final class FakePort: MobileNoticeActionPort {
    var appLockOn = false
    var selectedMacID: String? = "A"
    var paired: Set<String> = ["A", "B"]
    var holds = 0
    var released = 0
    var submitted: [(mac: String, task: String, text: String, untilTried: Bool)] = []
    var replyOutcome: MobileOutboxFirstOutcome? = .sent
    var connected = true
    var denials: [MobileNoticeDenyOutcome] = []
    var denied: [(mac: String, task: String, request: String)] = []

    func isPaired(_ macID: String) -> Bool { paired.contains(macID) }

    func hold(_ macID: String) -> () -> Void {
        holds += 1
        return { [weak self] in self?.released += 1 }
    }

    func submitReply(macID: String, taskID: String, text: String, untilTried: Bool) async -> MobileOutboxSubmission {
        submitted.append((macID, taskID, text, untilTried))
        if let replyOutcome { return MobileOutboxSubmission(id: "m", outcome: replyOutcome) }
        while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
        return MobileOutboxSubmission(id: "m", outcome: .queued)
    }

    func awaitConnection(_ macID: String) async {
        while !connected, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func deny(macID: String, taskID: String, requestID: String) async -> MobileNoticeDenyOutcome {
        denied.append((macID, taskID, requestID))
        return denials.isEmpty ? .ok : denials.removeFirst()
    }
}

@MainActor
final class MobileNoticeActionsTests: XCTestCase {
    private var port: FakePort!
    private var handler: MobileNoticeActionHandler!

    override func setUp() async throws {
        port = FakePort()
        handler = MobileNoticeActionHandler(port: port, budget: .milliseconds(600))
    }

    func testActionsFollowTheNoticeAndAllAskForUnlock() {
        func kinds(_ approval: Bool, _ ended: Bool, answers: Bool = true) -> [MobileNoticeActionKind] {
            MobileNoticeActions.actions(approvalRequest: approval, turnEnded: ended, answers: answers, appLock: false).map(\.kind)
        }
        XCTAssertEqual(kinds(true, false), [.allowOnce, .deny, .reply])
        XCTAssertEqual(kinds(false, true), [.reply])
        XCTAssertEqual(kinds(false, false), [])
        XCTAssertEqual(kinds(true, false, answers: false), [.allowOnce])
        XCTAssertEqual(kinds(false, true, answers: false), [])
        let unlocked = MobileNoticeActions.actions(approvalRequest: true, turnEnded: false, answers: true, appLock: false)
        XCTAssertEqual(unlocked.map(\.opensApp), [true, false, false])
        let locked = MobileNoticeActions.actions(approvalRequest: true, turnEnded: false, answers: true, appLock: true)
        XCTAssertEqual(locked.map(\.opensApp), [true, true, true])
        XCTAssertTrue((unlocked + locked).allSatisfy(\.requiresUnlock))
    }

    func testReplyIgnoresBlankAndUnpairedAndWaitsForAppLock() async {
        let blank = await handler.reply(macID: "A", taskID: "t", text: " \n ")
        XCTAssertEqual(blank, .ignored)
        let gone = await handler.reply(macID: "Z", taskID: "t", text: "hi")
        XCTAssertEqual(gone, .done)
        port.appLockOn = true
        let locked = await handler.reply(macID: "A", taskID: "t", text: "  hi  ")
        XCTAssertEqual(locked, .unlock("hi"))
        XCTAssertTrue(port.submitted.isEmpty)
        XCTAssertEqual(port.holds, 0)
    }

    func testReplyHoldsTheSelectedMacUntilItsFirstTry() async {
        let sent = await handler.reply(macID: "A", taskID: "t", text: " hi ")
        XCTAssertEqual(sent, .done)
        XCTAssertEqual(port.submitted.map(\.text), ["hi"])
        XCTAssertEqual(port.submitted.map(\.untilTried), [true])
        port.replyOutcome = .refused(RemoteError(.notFound))
        let refused = await handler.reply(macID: "A", taskID: "t", text: "no")
        XCTAssertEqual(refused, .refused(RemoteError(.notFound)))
        port.replyOutcome = nil
        let start = ContinuousClock.now
        let late = await handler.reply(macID: "A", taskID: "t", text: "late")
        XCTAssertEqual(late, .queued)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
        XCTAssertEqual(port.holds, 3)
        XCTAssertEqual(port.released, 3)
    }

    func testReplyToAnotherMacOnlyQueuesThere() async {
        port.replyOutcome = .queued
        let queued = await handler.reply(macID: "B", taskID: "u", text: "later")
        XCTAssertEqual(queued, .queued)
        XCTAssertEqual(port.submitted.map(\.mac), ["B"])
        XCTAssertEqual(port.submitted.map(\.untilTried), [false])
        XCTAssertEqual(port.holds, 0)
    }

    func testDenyNeverQueuesAndOpensTheCardWhenItCannotGo() async {
        let gone = await handler.deny(macID: "Z", taskID: "t", requestID: "r")
        XCTAssertEqual(gone, .done)
        let other = await handler.deny(macID: "B", taskID: "t", requestID: "r")
        XCTAssertEqual(other, .openCard)
        port.appLockOn = true
        let locked = await handler.deny(macID: "A", taskID: "t", requestID: "r")
        XCTAssertEqual(locked, .openCard)
        XCTAssertTrue(port.denied.isEmpty)
        XCTAssertEqual(port.holds, 0)
        port.appLockOn = false
        port.connected = false
        let offline = await handler.deny(macID: "A", taskID: "t", requestID: "r")
        XCTAssertEqual(offline, .openCard)
        XCTAssertTrue(port.denied.isEmpty)
        XCTAssertTrue(port.submitted.isEmpty)
    }

    func testDenyRetriesADroppedConnectionAndTreatsAnAnsweredRequestAsDone() async {
        port.denials = [.notConnected, .ok]
        let retried = await handler.deny(macID: "A", taskID: "t", requestID: "r")
        XCTAssertEqual(retried, .done)
        XCTAssertEqual(port.denied.count, 2)
        port.denials = [.failed(RemoteError(.requestNotFound))]
        let answered = await handler.deny(macID: "A", taskID: "t", requestID: "r")
        XCTAssertEqual(answered, .done)
        port.denials = [.failed(RemoteError(.unavailable))]
        let failed = await handler.deny(macID: "A", taskID: "t", requestID: "r")
        XCTAssertEqual(failed, .openCard)
        XCTAssertEqual(port.holds, 3)
        XCTAssertEqual(port.released, 3)
    }

    func testAMacRemovedWhileAnsweringIsNotReportedAsWaiting() async {
        port.replyOutcome = nil
        let removal = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            self.port.paired = []
        }
        let result = await handler.reply(macID: "A", taskID: "t", text: "hi")
        await removal.value
        XCTAssertEqual(result, .done)
        XCTAssertEqual(port.released, 1)
    }

    func testDeadlineEndsAtOnceWhenItsCallerIsCancelled() async {
        var workerCancelled = false
        let caller = Task { @MainActor in
            await MobileDeadline.first(within: .seconds(30)) { () -> Int in
                while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
                workerCancelled = true
                return 1
            }
        }
        try? await Task.sleep(for: .milliseconds(30))
        let start = ContinuousClock.now
        caller.cancel()
        let value = await caller.value
        XCTAssertNil(value)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
        let end = ContinuousClock.now + .seconds(2)
        while !workerCancelled, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(workerCancelled)
        let already = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await MobileDeadline.first(within: .seconds(30)) { 1 }
        }
        let none = await already.value
        XCTAssertNil(none)
    }

    func testHeldRepliesAreSealedTakenOnceAndGoWithTheirMac() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "held-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = MobileOutboxCodec.newKey()
        let store = MobileOutboxFileStore(folder: folder, key: { key })
        let held = MobileHeldReplies(store: store)
        XCTAssertNil(held.hold(macID: "A", taskID: "t", text: "  \n "))
        let id = held.hold(macID: "A", taskID: "t", text: "  secret reply  ")
        XCTAssertNotNil(id)
        held.hold(macID: "B", taskID: "u", text: "other")
        held.hold(macID: "C", taskID: "v", text: "gone")
        let raw = try Data(contentsOf: store.fileURL(macID: "A"))
        XCTAssertNil(raw.range(of: Data("secret".utf8)))
        XCTAssertEqual(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        let taken = held.take(macID: "A")
        XCTAssertEqual(taken.map(\.text), ["secret reply"])
        XCTAssertEqual(taken.map(\.id), [id!])
        XCTAssertTrue(held.take(macID: "A").isEmpty)
        held.forgetMac("B")
        XCTAssertTrue(held.take(macID: "B").isEmpty)
        held.keepOnly(["A"])
        XCTAssertTrue(held.take(macID: "C").isEmpty)
    }

    func testHeldReplyIsNotClaimedWhenItCannotBeKept() {
        let folder = FileManager.default.temporaryDirectory.appending(path: "held-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let held = MobileHeldReplies(store: MobileOutboxFileStore(folder: folder, key: { nil }))
        XCTAssertNil(held.hold(macID: "A", taskID: "t", text: "words"))
        XCTAssertTrue(held.take(macID: "A").isEmpty)
        let key = MobileOutboxCodec.newKey()
        let kept = MobileHeldReplies(store: MobileOutboxFileStore(folder: folder, key: { key }))
        let id = kept.hold(macID: "A", taskID: "t", text: "words")
        XCTAssertTrue(kept.contains(macID: "A", id: id ?? ""))
    }
}
