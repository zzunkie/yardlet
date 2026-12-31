import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsSingleCopyTests: XCTestCase {
    private let key = "check \(ProcessInfo.processInfo.processIdentifier) \(Foundation.UUID().uuidString)"

    func testCopiesWithTheSameDataFolderShareAKey() {
        XCTAssertEqual(WindowsSingleCopy.key(forFolder: "C:\\Users\\Dana\\AppData\\Local\\Yardlet\\"), "c:/users/dana/appdata/local/yardlet")
        XCTAssertEqual(WindowsSingleCopy.key(forFolder: "c:/users/dana/appdata/local/yardlet"),
                       WindowsSingleCopy.key(forFolder: "C:\\Users\\Dana\\AppData\\Local\\Yardlet"))
        XCTAssertNotEqual(WindowsSingleCopy.key(forFolder: "C:\\one\\Yardlet"), WindowsSingleCopy.key(forFolder: "C:\\two\\Yardlet"))
        XCTAssertEqual(WindowsSingleCopy.key(forFolder: String(repeating: "a", count: 900)).count, 200)
    }

    func testASecondStartHandsOverToTheCopyThatIsOpen() async throws {
        let claim = try WindowsSingleCopy.Claim(key: key)
        XCTAssertTrue(claim.take(within: 0))
        defer { claim.close() }
        let opened = expectation(description: "opened")
        let received = expectation(description: "link")
        let link = try XCTUnwrap(URL(string: "yardlet-remote://pair?code=1"))
        let receiver = WindowsLinkReceiver(key: key, open: { opened.fulfill() }, receive: {
            XCTAssertEqual($0, link)
            received.fulfill()
        })
        defer { receiver.remove() }

        XCTAssertTrue(WindowsLinkForwarding.forward(nil, key: key))
        XCTAssertTrue(WindowsLinkForwarding.forward(link, key: key))
        XCTAssertFalse(WindowsLinkForwarding.forward(nil, key: key + " other"))
        await fulfillment(of: [opened, received], timeout: 5)

        receiver.remove()
        XCTAssertFalse(WindowsLinkForwarding.isListening(key: key))
        XCTAssertFalse(WindowsLinkForwarding.forward(link, key: key), "a copy that is quitting takes no more links")
    }

    func testAClickOnANotificationReachesTheCopyThatIsOpenAndOnlyOpensItsTask() async throws {
        let claim = try WindowsSingleCopy.Claim(key: key)
        XCTAssertTrue(claim.take(within: 0))
        defer { claim.close() }
        let task = Foundation.UUID()
        let target = SystemNotificationTarget(sessionID: task, requestID: "7")
        var opened = 0, clicks: [SystemNotificationResponse] = []
        let told = expectation(description: "told")
        told.expectedFulfillmentCount = 3
        let receiver = WindowsLinkReceiver(key: key, open: {
            opened += 1
            told.fulfill()
        }, receive: { _ in XCTFail("no link") }, clicked: {
            clicks.append($0)
            told.fulfill()
        })
        defer { receiver.remove() }

        let allowOnce = SystemNotificationResponse(target: target, action: .allowOnce).argument
        XCTAssertTrue(WindowsLinkForwarding.forward(nil, click: allowOnce, key: key))
        XCTAssertTrue(WindowsLinkForwarding.forward(nil, click: "rm -rf", key: key))
        let start = await answering { [key] in await Self.start(key: key, click: allowOnce) }
        XCTAssertEqual(start, .handedOver)
        await fulfillment(of: [told], timeout: 5)
        XCTAssertEqual(opened, 1)
        let open = SystemNotificationResponse(target: target, action: .open)
        XCTAssertEqual(clicks, [open, open], "an answer comes only from a click Yardlet took itself")
    }

    func testAStartWaitsForACopyThatIsClosingAndGivesUpOnOneThatNeverAnswers() async throws {
        let key = key
        let claim = try WindowsSingleCopy.Claim(key: key)
        XCTAssertTrue(claim.take(within: 0))
        let beside = await Self.start(key: key, quietLimit: 0.5)
        XCTAssertEqual(beside, .besideAnother)

        async let next = Self.start(key: key, quietLimit: 20)
        try await Task.sleep(for: .milliseconds(400))
        claim.close()
        let started = await next
        XCTAssertEqual(started, .only)
    }

    func testAStartNeverOpensBesideACopyThatDoesNotAnswer() async throws {
        let key = key
        let claim = try WindowsSingleCopy.Claim(key: key)
        XCTAssertTrue(claim.take(within: 0))
        let (start, questions) = await Self.startAsking(key: key, answers: [true, false])
        XCTAssertEqual(start, .besideAnother)
        XCTAssertFalse(start.opens)
        XCTAssertEqual(questions, Array(repeating: try XCTUnwrap(start.question), count: 2))

        claim.close()
        let (next, none) = await Self.startAsking(key: key, answers: [])
        XCTAssertEqual(next, .only)
        XCTAssertTrue(next.opens)
        XCTAssertEqual(none, [])
    }

    func testAStartGoesOnByItselfOnceTheOtherCopyHasEndedWhileTheQuestionStands() async throws {
        let key = key
        let claim = try WindowsSingleCopy.Claim(key: key)
        XCTAssertTrue(claim.take(within: 0))
        let (standing, asked) = (expectation(description: "the question stands"), Questions())
        async let next = Self.startAsking(key: key) { question, settle in
            if asked.add(question) == 1 {
                if let start = settle() { return .settled(start) }
                standing.fulfill()
            }
            while true {
                if let start = settle() { return .settled(start) }
                Sleep(10)
            }
        }
        await fulfillment(of: [standing], timeout: 20)
        claim.close()
        let started = await next
        XCTAssertEqual(started, .only)
        XCTAssertEqual(asked.count, 1)
    }

    func testAStandingQuestionTellsItsAnswerAndIsClosedOnlyWhileItStands() {
        let mayAnswer = DispatchSemaphore(value: 0)
        let box = WindowsSingleCopy.StandingBox {
            mayAnswer.wait()
            return IDRETRY
        }
        XCTAssertNil(box.answer(within: 0.05))
        mayAnswer.signal()
        XCTAssertEqual(box.answer(within: 20), IDRETRY)
        box.close()
        XCTAssertEqual(box.answer(within: 0), IDRETRY)
    }

    func testAStartWithoutAMutexOpensOnlyWhenNoOtherCopyIsThere() async {
        let alone = await Self.startUnclaimed(key: key)
        XCTAssertEqual(alone, .unclaimed(6))
        XCTAssertTrue(alone.opens)
        XCTAssertNil(alone.question)

        let opened = expectation(description: "opened")
        let receiver = WindowsLinkReceiver(key: key, open: { opened.fulfill() }, receive: { _ in XCTFail("no link") })
        let second = await answering { [key] in await Self.startUnclaimed(key: key) }
        XCTAssertEqual(second, .handedOver)
        await fulfillment(of: [opened], timeout: 5)
        receiver.remove()
    }

    func testAStartOutlastsTheRuntimeOfAnotherCopyBeingInstalled() {
        XCTAssertGreaterThan(WindowsSingleCopy.quietLimit, TimeInterval(WindowsAppRuntimeDeployment.startLimit))
    }

    func testAStartDoesNotOpenBesideACopyItMayNotReach() async throws {
        let key = key
        let mutex = try XCTUnwrap(Self.unreachableMutex(named: WindowsSingleCopy.Claim.name(key: key)))
        let start = await Self.start(key: key, deafLimit: 0.5)
        XCTAssertEqual(start, .administratorsCopy)
        XCTAssertNotNil(start.note)

        async let next = Self.start(key: key, deafLimit: 20)
        try await Task.sleep(for: .milliseconds(400))
        CloseHandle(mutex)
        let started = await next
        XCTAssertEqual(started, .only, "the other copy has ended")
    }

    func testWindowsAsksNothingInABoxForThisProcessAndWhatItStarts() {
        let before = GetErrorMode()
        defer { SetErrorMode(before) }
        SetErrorMode(UINT(SEM_NOGPFAULTERRORBOX))
        XCTAssertFalse(WindowsErrorBoxes.areLeftOut)
        WindowsErrorBoxes.leaveOut()
        XCTAssertTrue(WindowsErrorBoxes.areLeftOut)
        XCTAssertEqual(GetErrorMode() & UINT(SEM_NOGPFAULTERRORBOX), UINT(SEM_NOGPFAULTERRORBOX), "what was set stays")
    }

    func testOnlyTheInstallersOwnStartsComeBeforeTheClaim() {
        XCTAssertTrue(VelopackStart.isHook(["Yardlet.exe", "--veloapp-install", "1.2.3"]))
        XCTAssertTrue(VelopackStart.isHook(["Yardlet.exe", "--veloapp-uninstall", "1.2.3"]))
        XCTAssertFalse(VelopackStart.isHook(["Yardlet.exe"]))
        XCTAssertFalse(VelopackStart.isHook(["Yardlet.exe", "yardlet-remote://pair?code=--veloapp-install"]))
    }

    private func answering<Value: Sendable>(_ start: @escaping @Sendable () async -> Value) async -> Value {
        let answers = Task {
            while !Task.isCancelled {
                var message = MSG()
                while PeekMessageW(&message, nil, 0, 0, UINT(PM_REMOVE)) { DispatchMessageW(&message) }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        defer { answers.cancel() }
        return await start()
    }

    private nonisolated static func start(key: String, click: String? = nil, quietLimit: TimeInterval = 20,
                                          deafLimit: TimeInterval = 10) async -> WindowsSingleCopy.Start {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                continuation.resume(returning: WindowsSingleCopy.start(link: nil, click: { click }, key: key,
                                                                       quietLimit: quietLimit, deafLimit: deafLimit))
            }
        }
    }

    private nonisolated static func startAsking(key: String, answers: [Bool]) async -> (WindowsSingleCopy.Start, [String]) {
        let questions = Questions()
        let start = await startAsking(key: key) { question, _ in
            let count = questions.add(question)
            return count <= answers.count && answers[count - 1] ? .again : .leave
        }
        return (start, questions.all)
    }

    private nonisolated static func startAsking(
        key: String, ask: @escaping @Sendable (String, () -> WindowsSingleCopy.Start?) -> WindowsSingleCopy.Answer
    ) async -> WindowsSingleCopy.Start {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                continuation.resume(returning: WindowsSingleCopy.startAsking(link: nil, key: key, quietLimit: 0.3,
                                                                             deafLimit: 0.3, ask: ask))
            }
        }
    }

    private nonisolated static func startUnclaimed(key: String) async -> WindowsSingleCopy.Start {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                continuation.resume(returning: WindowsSingleCopy.start(nil, refusal: 6, link: nil, click: { nil }, key: key,
                                                                       quietLimit: 0.3, deafLimit: 0.3))
            }
        }
    }

    private static func unreachableMutex(named name: String) -> HANDLE? {
        var nobody = ACL()
        var descriptor = SECURITY_DESCRIPTOR()
        return withUnsafeMutablePointer(to: &nobody) { nobody in
            withUnsafeMutablePointer(to: &descriptor) { descriptor in
                guard InitializeAcl(nobody, DWORD(MemoryLayout<ACL>.size), DWORD(ACL_REVISION)),
                      InitializeSecurityDescriptor(descriptor, DWORD(SECURITY_DESCRIPTOR_REVISION)),
                      SetSecurityDescriptorDacl(descriptor, true, nobody, false) else { return nil }
                var attributes = SECURITY_ATTRIBUTES(nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size),
                                                     lpSecurityDescriptor: descriptor, bInheritHandle: false)
                return name.withCString(encodedAs: UTF16.self) { CreateMutexW(&attributes, false, $0) }
            }
        }
    }
}

private final class Questions: @unchecked Sendable {
    private let lock = NSLock()
    private var words: [String] = []

    var all: [String] { lock.withLock { words } }
    var count: Int { all.count }

    func add(_ question: String) -> Int {
        lock.withLock {
            words.append(question)
            return words.count
        }
    }
}
