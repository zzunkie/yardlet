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

    func testAMessageWaitsForItsAnswerWhileTheNextOneIsWritten() {
        let draft = TaskComposerDraft(), picture = CodexUserInput.localImage(URL(filePath: #"C:\pictures\a.png"#))
        draft.text = "Run the tests"
        draft.startSending("Run the tests")
        let first = draft.messageID()
        XCTAssertTrue(draft.holdsOnly(first))
        draft.text = "Run the tests and th"
        draft.attachments = [picture]
        XCTAssertTrue(draft.awaitsAnswer(to: first))
        XCTAssertFalse(draft.holdsOnly(first))
        let second = draft.messageID()
        XCTAssertNotEqual(second, first, "other words are another message")
        XCTAssertFalse(draft.awaitsAnswer(to: first))
        draft.startSending("Run the tests and th")
        draft.attachments = []
        XCTAssertFalse(draft.awaitsAnswer(to: second), "what was to go with it was taken off")
        let third = draft.messageID()
        draft.text = "Run them"
        XCTAssertFalse(draft.awaitsAnswer(to: third))
    }

    func testAMessageIsSentAgainOnlySoonAfterThePressAndUnchanged() {
        let start = ContinuousClock.now, press = RemoteMessagePress(at: start)
        func next(_ seconds: Int, knows: Bool = true, unchanged: Bool = true, back: Bool = true,
                  comes: Bool = true) -> RemoteMessagePress.Step {
            press.next(at: start + .seconds(seconds), hostKnowsIDs: knows, isUnchanged: unchanged, isBack: back, comesBack: comes)
        }
        XCTAssertEqual(next(12), .sendAgain)
        XCTAssertEqual(next(12, back: false), .wait)
        XCTAssertEqual(next(60), .giveUp, "also when the computer slept meanwhile")
        XCTAssertEqual(next(60, back: false), .giveUp)
        XCTAssertEqual(next(12, unchanged: false), .giveUp)
        XCTAssertEqual(next(12, knows: false), .giveUp, "an older host would take it twice")
        XCTAssertEqual(next(12, back: false, comes: false), .giveUp)
    }

    func testALostAnswerIsAskedForWithTheSameIDAfterTheReconnect() async throws {
        let model = RemoteHostModel(host: RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: []),
                                    clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        let draft = TaskComposerDraft()
        var sent: [String?] = [], loses = true, knowsIDs = true
        model.deliver = { [weak model] id, request in
            await MainActor.run {
                var response = RemoteResponse(re: id)
                if case let .sendMessage(_, _, _, _, _, messageID) = request {
                    sent.append(messageID)
                    if loses { return true }
                }
                if case .snapshot = request { response.clientMessageIds = knowsIDs ? true : nil }
                model?.handle(.response(response))
                return true
            }
        }
        func connect() { model.handle(.state(.connected(.relay, RemoteHandshakeReply(ok: true)))) }
        func settle(_ done: () -> Bool) async throws {
            for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(done())
        }
        func press() -> Task<Bool, Never> {
            let messageID = draft.messageID()
            return Task {
                await model.sendMessage(.sendMessage(taskID: "A", text: draft.text, clientMessageID: messageID)) {
                    draft.messageID() == messageID
                }
            }
        }
        func lose() { model.handle(.state(.waiting(retryAt: Date().addingTimeInterval(5), reason: "Closed"))) }
        connect()
        try await settle { model.isListCurrent }
        draft.text = "Run the tests"
        let first = press()
        try await settle { sent.count == 1 }
        lose()
        loses = false
        connect()
        let isTaken = await first.value
        XCTAssertTrue(isTaken)
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent.first, sent.last)

        (sent, loses) = ([], true)
        let second = press()
        try await settle { sent.count == 1 }
        lose()
        draft.text = "Run the tests twice"
        connect()
        let isSent = await second.value
        XCTAssertFalse(isSent)
        XCTAssertEqual(sent.count, 1, "words changed since are never sent")

        (sent, knowsIDs) = ([], false)
        lose()
        connect()
        try await settle { model.isListCurrent }
        let third = press()
        try await settle { sent.count == 1 }
        lose()
        connect()
        let isSentToOld = await third.value
        XCTAssertFalse(isSentToOld)
        XCTAssertEqual(sent.count, 1)
    }

    func testOnlyAReadIsAskedAgainWhenTheLineIsReplacedUnderIt() async throws {
        let model = RemoteHostModel(host: RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: []),
                                    clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        var asked = 0, answers = false
        model.deliver = { [weak model] id, request in
            await MainActor.run {
                if case .workspaceFiles = request {
                    asked += 1
                    guard answers else { return true }
                }
                model?.handle(.response(RemoteResponse(re: id)))
                return true
            }
        }
        func settle(_ done: () -> Bool) async throws {
            for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(done())
        }
        func connect() { model.handle(.state(.connected(.relay, RemoteHandshakeReply(ok: true)))) }
        connect()
        let read = Task { await model.responseToRead(.workspaceFiles(taskID: "A")) }
        try await settle { asked == 1 }
        answers = true
        connect()
        let isRead = await read.value.ok
        XCTAssertTrue(isRead)
        XCTAssertEqual(asked, 2)

        answers = false
        let lost = Task { await model.responseToRead(.workspaceFiles(taskID: "A")) }
        try await settle { asked == 3 }
        model.handle(.state(.waiting(retryAt: Date().addingTimeInterval(5), reason: "Closed")))
        let error = await lost.value.error
        XCTAssertEqual(error, RemoteHostModel.notConnected)
        XCTAssertEqual(asked, 3, "not while the line is down")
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
