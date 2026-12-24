import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsRemoteDetailTests: XCTestCase {
    func testDetailsMissedWhileAHostWasAwayAreAskedForOnce() {
        let conversation = RemoteConversationModel(taskID: "task", harness: .codex, hostName: "Host")
        XCTAssertTrue(conversation.beginLoadingDetail("line"))
        XCTAssertFalse(conversation.beginLoadingDetail("line"))
        XCTAssertTrue(conversation.takeMissedDetails().isEmpty)
        conversation.cancelLoadingDetail("line")
        XCTAssertEqual(conversation.takeMissedDetails(), ["line"])
        XCTAssertTrue(conversation.takeMissedDetails().isEmpty)
        XCTAssertTrue(conversation.beginLoadingDetail("line"))
    }

    func testAHostWithNothingToShowIsNotTakenForAMissingConnection() {
        XCTAssertNotEqual(RemoteHostModel.notConnected, RemoteError(.unavailable))
        XCTAssertEqual(RemoteHostModel.notConnected.code, .unavailable)
    }
}
