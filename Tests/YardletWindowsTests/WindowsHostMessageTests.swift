import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

@MainActor
final class WindowsHostMessageTests: XCTestCase {
    func testAMessageSentAgainIsTheSameUntilItIsEdited() {
        let draft = TaskComposerDraft()
        draft.text = "Run the tests"
        let first = draft.messageID()
        XCTAssertEqual(draft.messageID(), first, "a host that took it before the connection went doesn't take it twice")
        draft.text = "Run the tests"
        XCTAssertEqual(draft.messageID(), first)

        draft.text = ""
        draft.text = "Run the tests"
        let typedAgain = draft.messageID()
        XCTAssertNotEqual(typedAgain, first, "the same words written anew are a new message")
        draft.attachments = [.localImage(URL(filePath: #"C:\pictures\a.png"#))]
        let withPicture = draft.messageID()
        XCTAssertNotEqual(withPicture, typedAgain)
        draft.hostMentions = [WorkspaceFileMatch(root: URL(filePath: #"C:\work"#), relativePath: "a.txt", isDirectory: false)]
        XCTAssertNotEqual(draft.messageID(), withPicture)
    }

    func testANewTaskStartedAgainIsTheSameUntilAnotherChoiceIsMade() {
        func choices(_ picks: [String: String], project: String = "P", worktree: Bool? = nil) -> [String] {
            RemoteNewTaskForm.choices(projectID: project, harness: "codex", picks: picks, accountID: nil, worktree: worktree)
        }
        let draft = TaskComposerDraft()
        draft.text = "Add a toggle"
        let picks = ["model": "a", "effort": "high", "mode": "plan"]
        let first = draft.messageID(with: choices(picks))
        XCTAssertEqual(draft.messageID(with: choices(["mode": "plan", "effort": "high", "model": "a"])), first)
        let otherModel = draft.messageID(with: choices(["model": "b", "effort": "high", "mode": "plan"]))
        XCTAssertNotEqual(otherModel, first)
        let otherProject = draft.messageID(with: choices(picks, project: "Q"))
        XCTAssertNotEqual(otherProject, first)
        XCTAssertNotEqual(draft.messageID(with: choices(picks, project: "Q", worktree: true)), otherProject)
        let last = draft.messageID(with: choices(picks))
        draft.text = "Add two toggles"
        XCTAssertNotEqual(draft.messageID(with: choices(picks)), last)
    }

    func testAForkPressedTwiceIsAskedOnceAndALostAnswerIsAskedForAgain() throws {
        var asks = RemoteForkAsks()
        let place = RemoteForkAsks.Place(taskID: "A", turnID: "t1")
        let first = try XCTUnwrap(asks.begin(place))
        XCTAssertNil(asks.begin(place))
        XCTAssertNil(asks.begin(RemoteForkAsks.Place(taskID: "A", turnID: "t2")))
        XCTAssertNotNil(asks.begin(RemoteForkAsks.Place(taskID: "B")))
        asks.end(place, isAnswered: false)
        XCTAssertEqual(asks.begin(place), first)
        asks.end(place, isAnswered: true)
        XCTAssertNotEqual(asks.begin(place), first, "a fork that was opened is followed by another one")
    }

    func testTheHostRemembersWhichTaskAnIDMadeAlsoAfterARestart() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "made-tasks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "sent-messages.json")
        let now = Date(timeIntervalSince1970: 1_792_158_000)
        let start = RemoteSentMessages.Key.start("m1", device: "pc")
        let message = RemoteSentMessages.Key(device: "pc", task: "A", message: "m1")
        var sent = RemoteSentMessages(fileURL: file)
        sent.record(start, made: "NEW", now: now)
        sent.record(message, now: now)

        var restarted = RemoteSentMessages(fileURL: file)
        XCTAssertEqual(restarted.made(by: start, now: now), "NEW")
        XCTAssertTrue(restarted.contains(message, now: now))
        XCTAssertNil(restarted.made(by: message, now: now))
        XCTAssertNil(restarted.made(by: .start("m1", device: "phone"), now: now))
        XCTAssertNil(restarted.made(by: .fork(of: "A", "m1", device: "pc"), now: now))
        XCTAssertNil(restarted.made(by: start, now: now.addingTimeInterval(RemoteSentMessages.lifetime)))

        let earlier = #"{"messages":[{"device":"pc","task":"A","message":"m0","at":1792158000000}]}"#
        try Data(earlier.utf8).write(to: file)
        var updated = RemoteSentMessages(fileURL: file)
        XCTAssertTrue(updated.contains(.init(device: "pc", task: "A", message: "m0"), now: now))
    }

    func testStartsAndForksCarryTheirIDAndOlderClientsSendNone() throws {
        func decode(_ data: Data) throws -> RemoteRequest { try RemoteRequestEnvelope.decode(data).get().request }
        for request in [RemoteRequest.createTask(RemoteTaskStart(projectID: "P", text: "Run", clientMessageID: "m1")),
                        .forkTask(taskID: "A", turnID: "t1", clientMessageID: "m1")] {
            XCTAssertEqual(try decode(RemoteRequestEnvelope(id: "1", request: request).encoded()), request)
        }
        XCTAssertEqual(try decode(Data(#"{"id":"1","type":"createTask","projectId":"P","text":"Run"}"#.utf8)),
                       .createTask(RemoteTaskStart(projectID: "P", text: "Run")))
        XCTAssertEqual(try decode(Data(#"{"id":"1","type":"forkTask","taskId":"A"}"#.utf8)), .forkTask(taskID: "A", turnID: nil))
    }
}
