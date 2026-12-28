import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsHostComposerTests: XCTestCase {
    private func host() -> RemoteHostModel {
        RemoteHostModel(host: RemoteSavedHost(name: "Studio", hostKey: Data(repeating: 7, count: 32), direct: []),
                        clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
    }

    func testATaskThatIsSendingLeavesTheOthersFree() {
        var tasks = RemoteComposerTasks()
        tasks.begin("A")
        XCTAssertTrue(tasks.isSending("A"))
        XCTAssertFalse(tasks.isSending("B"))
        XCTAssertFalse(tasks.isSending(nil))
        tasks.begin("B")
        tasks.end("A")
        XCTAssertFalse(tasks.isSending("A"))
        XCTAssertTrue(tasks.isSending("B"))
    }

    func testANoticeOfTheHostGoesWithItAlsoWhenAnotherTaskWasShownMeanwhile() {
        var tasks = RemoteComposerTasks()
        XCTAssertEqual(tasks.notice(fromHost: "Paused", for: "A", over: nil), "Paused")
        XCTAssertEqual(tasks.notice(fromHost: nil, for: "B", over: "Mine"), "Mine")
        XCTAssertNil(tasks.notice(fromHost: nil, for: "A", over: "Paused"))
        XCTAssertEqual(tasks.notice(fromHost: "Paused", for: "A", over: nil), "Paused")
        XCTAssertNil(tasks.notice(fromHost: "Paused", for: "A", over: nil), "what was cleared here stays cleared")
        XCTAssertEqual(tasks.notice(fromHost: nil, for: "A", over: "Mine"), "Mine")
    }

    func testOnlyWhatTheHostRefusedStaysWithTheDraft() async {
        let model = host()
        let sent = await model.perform(.sendMessage(taskID: "A", text: "Run the tests"))
        XCTAssertFalse(sent)
        XCTAssertEqual(model.commandError, L10n.format("Can't reach %@ right now.", "Studio"))
        XCTAssertNil(model.refusalForDraft)
        model.commandError = L10n.string("The message is too long.")
        XCTAssertEqual(model.refusalForDraft, L10n.string("The message is too long."))
    }

    func testAStopIsAskedOnceUntilItIsAnswered() async throws {
        let model = host()
        model.stopTurn("A")
        model.stopTurn("A")
        model.stopTurn("B")
        XCTAssertEqual(model.stoppingTasks, ["A", "B"])
        for _ in 0..<200 where !model.stoppingTasks.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.stoppingTasks, [])
    }
}
