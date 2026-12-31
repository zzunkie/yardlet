import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsHostSendingTests: XCTestCase {
    @MainActor
    private final class Host {
        let model = RemoteHostModel(host: RemoteSavedHost(name: "Studio", hostKey: Data(repeating: 7, count: 32), direct: []),
                                    clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        var asked: [(id: String, request: RemoteRequest)] = []

        init(knowsIDs: Bool = true, knowsStarts: Bool = true) {
            model.deliver = { [weak self] id, request in
                await MainActor.run {
                    guard let self else { return false }
                    self.asked.append((id, request))
                    if case .snapshot = request {
                        var list = RemoteResponse(re: id)
                        list.clientMessageIds = knowsIDs ? true : nil
                        list.clientTaskIds = knowsStarts ? true : nil
                        list.projects = ["A", "B"].map {
                            RemoteProject(id: $0, name: $0, kind: .project, canCreateTask: true)
                        }
                        self.model.handle(.response(list))
                    }
                    return true
                }
            }
            connect()
        }

        var parts: [(id: String, part: RemoteUploadPart)] {
            asked.compactMap { one in
                if case let .uploadFile(part) = one.request { (one.id, part) } else { nil }
            }
        }

        var messages: [String] {
            asked.compactMap { one in if case .sendMessage = one.request { one.id } else { nil } }
        }

        var options: [String] {
            asked.compactMap { one in if case .newTaskOptions = one.request { one.id } else { nil } }
        }

        var starts: [(id: String, start: RemoteTaskStart)] {
            asked.compactMap { one in
                if case let .createTask(start) = one.request { (one.id, start) } else { nil }
            }
        }

        func connect() { model.handle(.state(.connected(.relay, RemoteHandshakeReply(ok: true)))) }

        func lose() { model.handle(.state(.waiting(retryAt: Date().addingTimeInterval(5), reason: "Closed"))) }

        var reads: [(id: String, offset: Int)] {
            asked.compactMap { one in
                if case let .readFile(_, _, offset) = one.request { (one.id, offset) } else { nil }
            }
        }

        func give(_ text: String, of whole: String, changedAt time: Int64 = 1) {
            var response = RemoteResponse(re: reads[reads.count - 1].id)
            response.name = "a.txt"
            response.size = whole.utf8.count
            response.modifiedAt = time
            response.data = Data(text.utf8)
            model.handle(.response(response))
        }

        func take(_ index: Int) {
            var response = RemoteResponse(re: parts[index].id)
            response.received = parts[index].part.offset + parts[index].part.data.count
            model.handle(.response(response))
        }

        func refuse(_ index: Int, _ code: RemoteErrorCode) {
            model.handle(.response(.failure(parts[index].id, RemoteError(code))))
        }
    }

    private var folder = URL(filePath: "")

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "host-sending-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func file(_ name: String, _ data: Data? = nil) throws -> CodexUserInput {
        let url = folder.appending(path: name)
        try (data ?? Data(name.utf8)).write(to: url)
        return .mention(name: name, path: url)
    }

    private func settle(_ done: () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done())
    }

    private func prepare(_ draft: TaskComposerDraft, for host: Host,
                         isAsChosen: @escaping @MainActor () -> Bool = { true },
                         isSeen: @escaping @MainActor () -> Bool = { true }) -> Task<[String]?, Never> {
        draft.startSending(draft.text)
        let sending = RemoteFileSending(draft: draft, messageID: draft.messageID(), isAsChosen: isAsChosen, isSeen: isSeen)
        return Task {
            await RemoteAttachments.prepare(draft.attachments, for: host.model, acceptsImages: false, acceptsFiles: true,
                                            telling: draft, sending: sending)?.files
        }
    }

    func testAPartWithoutAnAnswerIsSentAgainOnceTheLineIsBack() async throws {
        let host = Host(), draft = TaskComposerDraft()
        draft.text = "Read this"
        draft.attachments = [try file("a.txt")]
        let files = prepare(draft, for: host)
        try await settle { host.parts.count == 1 }
        host.lose()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(host.parts.count, 1, "not while the line is down")
        host.connect()
        try await settle { host.parts.count == 2 }
        XCTAssertEqual(host.parts[0].part, host.parts[1].part)
        host.take(1)
        let sent = await files.value
        XCTAssertEqual(sent, [host.parts[0].part.uploadID])
        XCTAssertNil(host.model.commandError)
        XCTAssertNil(draft.notice)
    }

    func testAFetchedFileGoesOnWhereTheLineWasLost() async throws {
        let host = Host(), whole = "one two three"
        let copy = Task { await host.model.files.copy(taskID: "task", path: "a.txt") }
        try await settle { host.reads.count == 1 }
        host.give("one ", of: whole)
        try await settle { host.reads.count == 2 }
        host.lose()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(host.reads.count, 2, "not while the line is down")
        host.connect()
        try await settle { host.reads.count == 3 }
        host.give("two ", of: whole)
        try await settle { host.reads.count == 4 }
        host.give("three", of: whole)
        let file = try await copy.value.get()
        defer { RemoteHostFiles.discard(file) }
        XCTAssertEqual(host.reads.map(\.offset), [0, 4, 4, 8])
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), whole)
    }

    func testAFileThatChangedDuringALossIsFetchedAnewAndNothingIsWaitedForBeforeItsFirstPart() async throws {
        let host = Host(), whole = "one two"
        let copy = Task { await host.model.files.copy(taskID: "task", path: "a.txt") }
        try await settle { host.reads.count == 1 }
        host.give("one ", of: whole)
        try await settle { host.reads.count == 2 }
        host.lose()
        host.connect()
        try await settle { host.reads.count == 3 }
        host.give("TWO", of: whole, changedAt: 2)
        try await settle { host.reads.count == 4 }
        XCTAssertEqual(host.reads.last?.offset, 0)
        host.give("ONE TWO", of: whole, changedAt: 2)
        let file = try await copy.value.get()
        defer { RemoteHostFiles.discard(file) }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "ONE TWO")

        let other = Task { await host.model.files.copy(taskID: "task", path: "a.txt") }
        try await settle { host.reads.count == 5 }
        host.lose()
        let result = await other.value
        XCTAssertEqual(result, .failure(.unavailable(RemoteHostModel.notConnected)))
    }

    func testAFileOfATaskThatWasLeftIsNotSentAfterALossAndTheWordsStay() async throws {
        let host = Host(), draft = TaskComposerDraft()
        draft.text = "Read this"
        draft.attachments = [try file("a.txt")]
        var isSeen = true
        let files = prepare(draft, for: host, isSeen: { isSeen })
        try await settle { host.parts.count == 1 }
        isSeen = false
        host.lose()
        let sent = await files.value
        XCTAssertNil(sent)
        host.connect()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(host.parts.count, 1)
        XCTAssertEqual(draft.notice, L10n.format(
            "The connection to %@ was lost before the files had arrived, so nothing was sent. Send it again.", host.model.name))
        XCTAssertEqual(draft.attachments.count, 1)

        isSeen = true
        let again = prepare(draft, for: host, isSeen: { isSeen })
        try await settle { host.parts.count == 2 }
        XCTAssertNil(draft.notice, "the words go with the next press")
        host.take(1)
        let isSent = await again.value != nil
        XCTAssertTrue(isSent)
    }

    func testAFileIsSentAnewWhenTheHostForgotItsBeginning() async throws {
        let host = Host(), draft = TaskComposerDraft()
        draft.text = "Read this"
        draft.attachments = [try file("a.txt")]
        let files = prepare(draft, for: host)
        try await settle { host.parts.count == 1 }
        host.refuse(0, .notFound)
        try await settle { host.parts.count == 2 }
        XCTAssertEqual(host.parts[1].part.offset, 0)
        XCTAssertNotEqual(host.parts[0].part.uploadID, host.parts[1].part.uploadID)
        host.take(1)
        let sent = await files.value
        XCTAssertEqual(sent, [host.parts[1].part.uploadID])
    }

    func testAFileTakenOffWhileAnotherIsSentIsNotSentNorTheMessage() async throws {
        let host = Host(), draft = TaskComposerDraft()
        draft.text = "Read these"
        draft.attachments = [try file("a.txt"), try file("b.txt")]
        let files = prepare(draft, for: host)
        try await settle { host.parts.count == 1 }
        draft.attachments.removeLast()
        host.take(0)
        let sent = await files.value
        XCTAssertNil(sent)
        XCTAssertEqual(host.parts.count, 1)
        XCTAssertEqual(draft.notice, changed)
        XCTAssertNil(host.model.commandError)
    }

    func testWhatIsWrittenAndAttachedNextDoesNotStopAMessageWhoseFileIsBeingSent() async throws {
        let host = Host(), draft = TaskComposerDraft()
        draft.text = "Read this"
        draft.attachments = [try file("a.txt")]
        let files = prepare(draft, for: host)
        try await settle { host.parts.count == 1 }
        draft.text = "Read this and then"
        draft.attachments.append(try file("b.txt"))
        host.take(0)
        let sent = await files.value
        XCTAssertEqual(sent, [host.parts[0].part.uploadID])
        XCTAssertNil(draft.notice)
        XCTAssertEqual(draft.unsentText(), "and then")
    }

    func testWordsChangedWhileTheLastFileIsSentHoldTheMessageBack() async throws {
        for isEmptied in [false, true] {
            let host = Host(), draft = TaskComposerDraft()
            draft.text = "Read this"
            draft.attachments = [try file("a.txt")]
            let files = prepare(draft, for: host)
            try await settle { host.parts.count == 1 }
            draft.text = isEmptied ? "" : "Read that"
            if isEmptied { draft.attachments = [] }
            host.take(0)
            let sent = await files.value
            XCTAssertNil(sent)
            XCTAssertEqual(draft.notice, isEmptied ? nil : changed)
        }
    }

    func testAChoiceChangedWhileTheFilesAreSentHoldsTheStartBack() async throws {
        let host = Host(), draft = TaskComposerDraft()
        draft.text = "Read this"
        draft.attachments = [try file("a.txt")]
        var isAsChosen = true
        let files = prepare(draft, for: host, isAsChosen: { isAsChosen })
        try await settle { host.parts.count == 1 }
        isAsChosen = false
        host.take(0)
        let sent = await files.value
        XCTAssertNil(sent)
        XCTAssertEqual(draft.notice, changed)
    }

    private var changed: String {
        L10n.string(
            "What you wrote, attached or chose changed while the files were being sent, so nothing was sent. Send it when it is ready.")
    }

    func testAHostWithoutRoomForAFileSaysSo() async throws {
        let host = Host(), draft = TaskComposerDraft()
        draft.text = "Read this"
        draft.attachments = [try file("a.txt")]
        let files = prepare(draft, for: host)
        try await settle { host.parts.count == 1 }
        host.refuse(0, .tooLarge)
        let sent = await files.value
        XCTAssertNil(sent)
        XCTAssertEqual(host.model.commandError,
                       L10n.format("%@ doesn't have enough free disk space for this file.", host.model.name))
    }

    func testAnUnsentStartKeepsItsPlaceAgentAccountAndChoices() async throws {
        let host = Host(), draft = TaskComposerDraft()
        try await settle { host.model.hasSnapshot }
        let first = RemoteNewTaskForm(model: host.model, draft: draft)
        first.appear()
        first.projectID = "B"
        first.chooseHarness("codex")
        first.chooseAccount("work")
        first.pick("model", "b")
        first.worktree = true
        draft.text = "Run the tests"
        first.leave()

        let again = RemoteNewTaskForm(model: host.model, draft: draft)
        again.appear()
        XCTAssertEqual([again.projectID, again.harness, again.accountID], ["B", "codex", "work"])
        XCTAssertEqual(again.picks, ["model": "b"])
        XCTAssertEqual(again.worktree, true)
        again.start()
        try await settle { host.starts.count == 1 }
        XCTAssertEqual(host.starts[0].start.projectID, "B")
        XCTAssertEqual(host.starts[0].start.accountID, "work")
        var response = RemoteResponse(re: host.starts[0].id)
        response.taskId = "new"
        host.model.handle(.response(response))
        try await settle { !again.isStarting }
        draft.text = "Another one"
        let next = RemoteNewTaskForm(model: host.model, draft: draft)
        next.appear()
        XCTAssertEqual(next.projectID, "A")
        XCTAssertNil(next.harness)
    }

    func testAKeptProjectThatIsGoneIsDropped() async throws {
        let host = Host(), draft = TaskComposerDraft()
        try await settle { host.model.hasSnapshot }
        draft.text = "Run the tests"
        draft.startChoices = RemoteStartChoices(projectID: "gone", harness: "codex")
        let form = RemoteNewTaskForm(model: host.model, draft: draft)
        form.appear()
        XCTAssertEqual(form.projectID, "A")
        XCTAssertEqual(form.harness, "codex")
        let chosen = RemoteNewTaskForm(model: host.model, draft: draft)
        XCTAssertTrue(chosen.take(chosenProjectID: "B"))
        XCTAssertEqual([chosen.projectID, chosen.harness], ["B", "codex"])
    }

    func testAPageLeftWithoutWordsStartsAfresh() async throws {
        let host = Host(), draft = TaskComposerDraft()
        try await settle { host.model.hasSnapshot }
        let first = RemoteNewTaskForm(model: host.model, draft: draft)
        first.appear()
        first.projectID = "B"
        first.chooseHarness("codex")
        first.leave()
        draft.text = "Written elsewhere"
        let again = RemoteNewTaskForm(model: host.model, draft: draft)
        again.appear()
        XCTAssertEqual(again.projectID, "A")
        XCTAssertNil(again.harness)
    }

    func testTheChoicesOfAnUnsentStartAreSavedWithItsWords() {
        let drafts = RemoteComposerDrafts()
        drafts.restore(from: folder)
        drafts.newTask.text = "Run the tests"
        let choices = RemoteStartChoices(projectID: "B", harness: "codex", picks: ["model": "b", "effort": "a"],
                                         accountID: "work", worktree: false)
        drafts.newTask.startChoices = choices
        drafts.save()
        let again = RemoteComposerDrafts()
        again.restore(from: folder)
        XCTAssertEqual(again.newTask.text, "Run the tests")
        XCTAssertEqual(again.newTask.startChoices, choices)
        again.newTask.text = ""
        again.save()
        let last = RemoteComposerDrafts()
        last.restore(from: folder)
        XCTAssertNil(last.newTask.startChoices)
    }

    func testChoicesSavedWithOtherWordsAreNotTaken() throws {
        let drafts = RemoteComposerDrafts(), file = folder.appending(path: "drafts.json")
        drafts.restore(from: folder)
        drafts.newTask.text = "Run the tests"
        drafts.newTask.startChoices = RemoteStartChoices(projectID: "B", harness: "codex")
        drafts.save()
        var words = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))
        for (text, isTaken) in [("Write the notes", false), ("Run the tests", true)] {
            words["new-task"] = text
            try JSONEncoder().encode(words).write(to: file)
            let again = RemoteComposerDrafts()
            again.restore(from: folder)
            XCTAssertEqual(again.newTask.text, text)
            XCTAssertEqual(again.newTask.startChoices != nil, isTaken)
        }
        let typedBefore = RemoteComposerDrafts()
        typedBefore.newTask.text = "Something else"
        typedBefore.restore(from: folder)
        XCTAssertEqual(typedBefore.newTask.text, "Something else")
        XCTAssertNil(typedBefore.newTask.startChoices)
    }

    func testAKeptAgentThatIsGoneFallsBackToTheHostsOwn() async throws {
        let host = Host(), draft = TaskComposerDraft()
        draft.text = "Run the tests"
        draft.startChoices = RemoteStartChoices(projectID: "B", harness: "pi", picks: ["model": "b"], accountID: "work")
        let form = RemoteNewTaskForm(model: host.model, draft: draft)
        form.appear()
        let read = Task { await form.readOptions() }
        try await settle { host.options.count == 1 }
        host.model.handle(.response(.failure(host.options[0], RemoteError(.notAllowed, "gone", reason: .harness))))
        try await settle { host.options.count == 2 }
        var described = RemoteResponse(re: host.options[1])
        described.harness = "codex"
        host.model.handle(.response(described))
        await read.value
        XCTAssertEqual(form.harnessID, "codex")
        XCTAssertNil(form.accountID)
        XCTAssertTrue(form.picks.isEmpty)
        XCTAssertEqual(form.projectID, "B")
        XCTAssertNotNil(host.model.commandError)
    }

    func testTheLimitCountsFromTheLastPartThatArrived() async throws {
        let draft = TaskComposerDraft()
        let sending = RemoteFileSending(draft: draft, messageID: draft.messageID()) { true }
        let pressed = sending.press.at
        try await Task.sleep(for: .milliseconds(20))
        sending.arrived()
        XCTAssertGreaterThan(sending.press.at, pressed)
        XCTAssertTrue(sending.goesOnAfterLoss)
        draft.text = "Something else"
        XCTAssertFalse(sending.goesOnAfterLoss)
    }

    func testAMessageThatWasGivenUpSaysThatItMayNotHaveBeenSent() async throws {
        let host = Host(), draft = TaskComposerDraft()
        try await settle { host.model.isListCurrent }
        draft.text = "Read this"
        let messageID = draft.messageID()
        var isSeen = true
        let sending = RemoteFileSending(draft: draft, messageID: messageID) { isSeen }
        let request = RemoteRequest.sendMessage(taskID: "A", text: draft.text, clientMessageID: messageID)
        let sent = Task { await host.model.sendMessage(request, press: sending.press) { sending.goesOnAfterLoss } }
        try await settle { host.messages.count == 1 }
        isSeen = false
        host.lose()
        let isSent = await sent.value
        XCTAssertFalse(isSent)
        XCTAssertTrue(sending.tellUnanswered(by: host.model))
        host.connect()
        XCTAssertEqual(draft.notice, L10n.format(
            "%@ hasn't answered, so this message may not have been sent. Send it again unchanged: it won't be sent twice.",
            host.model.name))
        XCTAssertTrue(draft.awaitsAnswer(to: messageID))
        draft.startSending("Read this")
        draft.text = "Read this and then"
        host.model.commandError = RemoteHostModel.message(for: RemoteHostModel.notConnected, host: host.model.name)
        XCTAssertFalse(sending.tellUnanswered(by: host.model), "sent again, it would be another message")
    }

    private func startWithAFile(_ data: Data? = nil, on host: Host, _ draft: TaskComposerDraft) async throws -> RemoteNewTaskForm {
        try await settle { host.model.isListCurrent }
        draft.text = "Read this"
        draft.attachments = [try file("a.txt", data)]
        let form = RemoteNewTaskForm(model: host.model, draft: draft)
        form.appear()
        let read = Task { await form.readOptions() }
        try await settle { host.options.count == 1 }
        var described = RemoteResponse(re: host.options[0])
        described.harness = "codex"
        described.harnesses = [RemoteHarnessOption(harness: "codex", harnessName: "Codex", acceptsFiles: true)]
        host.model.handle(.response(described))
        await read.value
        form.start()
        try await settle { host.parts.count == 1 }
        XCTAssertTrue(form.isStarting)
        XCTAssertTrue(host.starts.isEmpty, "the file goes first")
        return form
    }

    func testAStartWithAFileSendsTheFileAndThenTheTask() async throws {
        let host = Host(), draft = TaskComposerDraft()
        let form = try await startWithAFile(on: host, draft)
        var opened: [String] = []
        form.openTask = { opened.append($0) }
        host.take(0)
        try await settle { host.starts.count == 1 }
        XCTAssertEqual(host.starts[0].start.files, [host.parts[0].part.uploadID])
        XCTAssertEqual(host.starts[0].start.text, "Read this")
        XCTAssertEqual(host.starts[0].start.projectID, "A")
        var response = RemoteResponse(re: host.starts[0].id)
        response.taskId = "new"
        host.model.handle(.response(response))
        try await settle { !form.isStarting }
        XCTAssertEqual(opened, ["new"])
        XCTAssertEqual(draft.text, "")
        XCTAssertTrue(draft.attachments.isEmpty)
        XCTAssertNil(draft.notice)
    }

    func testAStartGoesOnAfterALossInTheMiddleOfItsFile() async throws {
        let host = Host(), draft = TaskComposerDraft()
        let form = try await startWithAFile(Data(repeating: 7, count: RemoteProtocol.maxUploadPartBytes + 5), on: host, draft)
        host.take(0)
        try await settle { host.parts.count == 2 }
        host.lose()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(host.parts.count, 2, "not while the line is down")
        XCTAssertTrue(form.isStarting)
        host.connect()
        try await settle { host.parts.count == 3 }
        XCTAssertEqual(host.parts[2].part, host.parts[1].part, "only the lost part goes again")
        XCTAssertEqual(host.parts[2].part.offset, RemoteProtocol.maxUploadPartBytes)
        host.take(2)
        try await settle { host.starts.count == 1 }
        XCTAssertEqual(host.starts[0].start.files, [host.parts[0].part.uploadID])
        XCTAssertNil(draft.notice)
        XCTAssertNil(host.model.commandError)
        var response = RemoteResponse(re: host.starts[0].id)
        response.taskId = "new"
        host.model.handle(.response(response))
        try await settle { !form.isStarting }
    }

    func testAStartIsHeldBackWhenAChoiceChangesWhileItsFileIsSent() async throws {
        let host = Host(), draft = TaskComposerDraft()
        let form = try await startWithAFile(on: host, draft)
        form.pick("model", "b")
        host.take(0)
        try await settle { !form.isStarting }
        XCTAssertTrue(host.starts.isEmpty)
        XCTAssertEqual(draft.notice, changed)
        XCTAssertEqual(draft.text, "Read this")
        XCTAssertEqual(draft.attachments.count, 1)
    }

    private var unanswered: String {
        L10n.format("%@ hasn't answered yet. You can start the task again unchanged: it won't start twice.", "Studio")
    }

    private var perhapsStarted: String {
        L10n.format("The connection to %@ was lost before it answered, so the task may have started. Look for it in the task list before you start it again.", "Studio")
    }

    func testAStartWithoutAnAnswerIsAskedForAgainWithTheSameID() async throws {
        let host = Host(), draft = TaskComposerDraft()
        try await settle { host.model.isListCurrent }
        draft.text = "Run the tests"
        let form = RemoteNewTaskForm(model: host.model, draft: draft)
        var opened: [String] = []
        form.openTask = { opened.append($0) }
        form.start()
        try await settle { host.starts.count == 1 }
        host.lose()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(form.isStarting)
        XCTAssertEqual(host.starts.count, 1)
        host.connect()
        try await settle { host.starts.count == 2 }
        XCTAssertNotNil(host.starts[0].start.clientMessageID)
        XCTAssertEqual(host.starts[0].start, host.starts[1].start)
        var response = RemoteResponse(re: host.starts[1].id)
        response.taskId = "new"
        host.model.handle(.response(response))
        try await settle { !form.isStarting }
        XCTAssertEqual(opened, ["new"])
        XCTAssertEqual(draft.text, "")
        XCTAssertNil(host.model.commandError)
    }

    func testAStartThatWaitedGoesWithTheWordsOfItsPress() async throws {
        let host = Host(), draft = TaskComposerDraft()
        try await settle { host.model.isListCurrent }
        draft.text = "Run the tests and th"
        let form = RemoteNewTaskForm(model: host.model, draft: draft, startLimit: .milliseconds(100))
        form.openTask = { _ in }
        form.start(saying: "Run the tests")
        try await settle { host.starts.count == 1 && !form.isStarting }
        XCTAssertEqual(host.starts[0].start.text, "Run the tests")
        XCTAssertEqual(draft.text, "Run the tests and th")
        XCTAssertEqual(host.model.commandError, perhapsStarted, "pressing again would start another one")
        form.start()
        try await settle { host.starts.count == 2 }
        XCTAssertEqual(host.starts[1].start.text, "Run the tests and th")
        XCTAssertNotEqual(host.starts[0].start.clientMessageID, host.starts[1].start.clientMessageID, "other words, another task")
    }

    func testAStartWhoseBoxWasEmptiedMeanwhileStillGoes() async throws {
        let host = Host(), draft = TaskComposerDraft()
        try await settle { host.model.isListCurrent }
        let form = RemoteNewTaskForm(model: host.model, draft: draft)
        XCTAssertFalse(form.canStart)
        form.start(saying: "")
        XCTAssertFalse(form.isStarting)
        form.start(saying: "Run the tests")
        try await settle { host.starts.count == 1 }
        XCTAssertEqual(host.starts[0].start.text, "Run the tests")
    }

    func testOnlyTheWordsOfAStartLeaveTheBox() async throws {
        let host = Host(), draft = TaskComposerDraft()
        try await settle { host.model.isListCurrent }
        draft.text = "Run the tests and th"
        let form = RemoteNewTaskForm(model: host.model, draft: draft)
        form.openTask = { _ in }
        form.start(saying: "Run the tests")
        try await settle { host.starts.count == 1 }
        draft.text = "Run the tests and then"
        var response = RemoteResponse(re: host.starts[0].id)
        response.taskId = "new"
        host.model.handle(.response(response))
        try await settle { !form.isStarting }
        XCTAssertEqual(draft.text, "and then")
    }

    func testAStartIsNotRepeatedOnAnOlderHostNorAfterAChangeNorOnceThePageIsLeft() async throws {
        for step in 0..<3 {
            let host = Host(knowsStarts: step != 0), draft = TaskComposerDraft()
            try await settle { host.model.isListCurrent }
            draft.text = "Run the tests"
            let form = RemoteNewTaskForm(model: host.model, draft: draft)
            form.start()
            try await settle { host.starts.count == 1 }
            host.lose()
            if step == 1 { form.pick("model", "b") }
            if step == 2 { form.leave() }
            try await settle { !form.isStarting }
            XCTAssertEqual(host.model.commandError, step == 2 ? unanswered : perhapsStarted)
            host.connect()
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(host.model.commandError, step == 2 ? unanswered : perhapsStarted)
            XCTAssertEqual(host.starts.count, 1)
            XCTAssertEqual(draft.text, "Run the tests")
        }
    }
}
