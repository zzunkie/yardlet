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

    func testWhatALineShowedWhileItRanIsAskedForAgainOnceItHasEnded() {
        let conversation = RemoteConversationModel(taskID: "task", harness: .codex, hostName: "Host")
        var line = RemoteItem(id: "line", turnId: "turn", kind: .activity)
        line.activity = "command"
        line.status = "running"
        conversation.load([line], cursor: nil, hasOlder: false)
        XCTAssertTrue(conversation.beginLoadingDetail("line"))
        conversation.setDetail(RemoteItemDetail(output: "the first part"), for: "line")
        XCTAssertFalse(conversation.beginLoadingDetail("line"))
        line.title = "Ran a step"
        XCTAssertTrue(conversation.apply([.upsert(line, after: nil)]))
        XCTAssertEqual(conversation.details["line"]?.output, "the first part")

        line.status = "completed"
        XCTAssertTrue(conversation.apply([.upsert(line, after: nil)]))
        XCTAssertNil(conversation.details["line"])
        XCTAssertTrue(conversation.beginLoadingDetail("line"))
        conversation.setDetail(RemoteItemDetail(output: "all of it"), for: "line")
        line.title = "Ran a step again"
        XCTAssertTrue(conversation.apply([.upsert(line, after: nil)]))
        XCTAssertEqual(conversation.details["line"]?.output, "all of it")
    }

    func testWhatWasReadAfterTheEndStaysWhenTheFirstReadingNeverCame() {
        let conversation = RemoteConversationModel(taskID: "task", harness: .codex, hostName: "Host")
        var line = RemoteItem(id: "line", turnId: "turn", kind: .activity)
        line.activity = "command"
        line.status = "running"
        conversation.load([line], cursor: nil, hasOlder: false)
        XCTAssertTrue(conversation.beginLoadingDetail("line"))
        conversation.cancelLoadingDetail("line")
        line.status = "completed"
        XCTAssertTrue(conversation.apply([.upsert(line, after: nil)]))
        XCTAssertTrue(conversation.beginLoadingDetail("line"))
        conversation.setDetail(RemoteItemDetail(output: "all of it"), for: "line")
        line.title = "Ran a step"
        XCTAssertTrue(conversation.apply([.upsert(line, after: nil)]))
        XCTAssertEqual(conversation.details["line"]?.output, "all of it")
    }

    func testAHostWithNothingToShowIsNotTakenForAMissingConnection() {
        XCTAssertNotEqual(RemoteHostModel.notConnected, RemoteError(.unavailable))
        XCTAssertEqual(RemoteHostModel.notConnected.code, .unavailable)
    }
}
