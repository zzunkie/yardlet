import UWP
import WindowsFoundation
import XCTest
@testable import NativeHarnessClient

final class WindowsHelloTests: XCTestCase {
    func testOnlyAPersonsOwnAnswerPassesWithoutWords() {
        for answer in [UserConsentVerificationResult.verified, .canceled] {
            XCTAssertTrue(WindowsHelloQuestion.couldAsk(answer))
        }
        for answer in [UserConsentVerificationResult.deviceBusy, .disabledByPolicy, .notConfiguredForUser, nil] {
            XCTAssertFalse(WindowsHelloQuestion.couldAsk(answer))
        }
    }

    func testAskingWhetherWindowsHelloIsSetUpNeedsNothingOfTheThread() async {
        let answers = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<4 { group.addTask { await WindowsHelloKey.isSupported() } }
            return await group.reduce(into: Set<Bool>()) { $0.insert($1) }
        }
        XCTAssertEqual(answers.count, 1)
    }

    @MainActor
    func testTwoQuestionsAreAskedOneAfterTheOther() async {
        var log: [String] = []
        let questions = WindowsHelloQueue { reason in
            log.append("ask \(reason)")
            for _ in 0..<5 { await Task.yield() }
            log.append("answer \(reason)")
            return reason != "b"
        }
        let a = Task { @MainActor in await questions.confirm("a") }
        while log.isEmpty { await Task.yield() }
        let b = Task { @MainActor in await questions.confirm("b") }, c = Task { @MainActor in await questions.confirm("c") }
        for _ in 0..<2 { await Task.yield() }
        c.cancel()
        let answers = await [a.value, b.value, c.value]
        XCTAssertEqual(answers, [true, false, false])
        XCTAssertEqual(log, ["ask a", "answer a", "ask b", "answer b"])
        let later = await questions.confirm("d")
        XCTAssertTrue(later)
    }

    func testTheQuestionCanBelongToAWindow() throws {
        XCTAssertTrue(WindowsComponents.stayLoaded)
        guard let verifier: WindowsFoundation.IInspectable = try? RoGetActivationFactory(WindowsHelloQuestion.name) else {
            throw XCTSkip("This Windows has no Windows Hello")
        }
        let owned: WindowsHelloQuestion.Verifier? = try? verifier.QueryInterface()
        XCTAssertNotNil(owned)
    }

    func testTheKeysQuestionCanBelongToAWindowSinceWindows1124H2() throws {
        XCTAssertTrue(WindowsComponents.stayLoaded)
        guard ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: 10, minorVersion: 0, patchVersion: 26_100)),
              let manager: WindowsFoundation.IInspectable = try? RoGetActivationFactory(WindowsHelloWindow.manager) else {
            throw XCTSkip("This Windows takes no window for the key's question")
        }
        let creator: WindowsHelloWindow.Creator? = try? manager.QueryInterface()
        XCTAssertNotNil(creator)
    }
}
