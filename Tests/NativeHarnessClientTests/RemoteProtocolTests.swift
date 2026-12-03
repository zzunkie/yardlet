import Foundation
import XCTest
@testable import YardletRemote

/// The phone remote's wire contract (docs/REMOTE_PROTOCOL.md) without a connection: requests decode
/// and encode back the same, responses and events are the documented JSON, devices are kept by their
/// public keys in a file only the person reads, Tailscale and LAN addresses are told apart, and a
/// conversation window pages whole turns and describes updates as changes a client can apply.
final class RemoteProtocolTests: XCTestCase {
    func testFileRestoreAndReviewChangesRequireDeviceWritesButReadingDoesNot() {
        for action in [RemoteFileRewindAction.points, .preview, .restore] {
            let request = RemoteRequest.fileRewind(taskID: "T", action: action, pointID: "P", receipt: "R", confirmed: true)
            XCTAssertEqual(request.requiredPermission, action == .restore ? .fileWrites : nil)
            XCTAssertEqual(request.taskID, "T")
            XCTAssertEqual(request.isCommand, action == .restore)
        }
        XCTAssertNil(RemoteRequest.readReview(taskID: "T", query: .init(.diff, target: "unstaged")).requiredPermission)
        for action in RemoteReviewChange.Action.allCases {
            let request = RemoteRequest.writeReview(taskID: "T", change: .init(action, expected: Self.fingerprint),
                                                    confirmed: action == .discard)
            XCTAssertEqual(request.requiredPermission, .fileWrites)
            XCTAssertEqual(request.taskID, "T")
            XCTAssertTrue(request.isCommand)
        }
        // A change names no path or Git expression; what it expects is the hash of the diff the client read.
        XCTAssertEqual(RemoteReviewChange.fingerprint(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        for json in [#"{"id":"1","type":"writeReview","taskId":"T","reviewChange":{"action":"stage","expected":"HEAD"}}"#,
                     #"{"id":"2","type":"writeReview","taskId":"T","reviewChange":{"action":"reset","expected":"\#(Self.fingerprint)"}}"#,
                     #"{"id":"3","type":"writeReview","taskId":"T"}"#] {
            guard case let .failure(failure) = RemoteRequestEnvelope.decode(Data(json.utf8)) else { return XCTFail(json) }
            XCTAssertEqual(failure.error.code, .badRequest, json)
        }
    }

    private static let fingerprint = String(repeating: "0f", count: 32)

    func testSubtaskStopAndAccountCancellationUseCommandRateLimits() {
        XCTAssertFalse(RemoteRequest.subtask(taskID: "T", activityID: "A", stop: false).isCommand)
        XCTAssertTrue(RemoteRequest.subtask(taskID: "T", activityID: "A", stop: true).isCommand)
        XCTAssertTrue(RemoteRequest.cancelAccountMove(taskID: "T").isCommand)
    }

    // MARK: - Requests

    func testEveryRequestDecodesWhatItEncodes() throws {
        let requests: [RemoteRequest] = [
            .fileRewind(taskID: "T1", action: .points, pointID: nil, receipt: nil, confirmed: false),
            .fileRewind(taskID: "T1", action: .preview, pointID: "p", receipt: nil, confirmed: false),
            .fileRewind(taskID: "T1", action: .restore, pointID: nil, receipt: "receipt", confirmed: true),
            .cancelAccountMove(taskID: "T1"),
            .subtask(taskID: "T1", activityID: "agent", stop: false),
            .subtask(taskID: "T1", activityID: "agent", stop: true),
            .nextStep(taskID: "T1", turnID: "turn", action: .implementPlan),
            .nextStep(taskID: "T1", turnID: "turn", action: .answer, text: "A native question reply"),
            .usageReset(taskID: "T1"),
            .useUsageReset(taskID: "T1", token: "receipt", confirmed: true),
            .snapshot,
            .subscribeTask(taskID: "T1"),
            .loadOlder(taskID: "T1", cursor: "t:turn-3"),
            .unsubscribeTask(taskID: "T1"),
            .ping,
            .sendMessage(taskID: "T1", text: "Run the tests again"),
            .answerApproval(taskID: "T1", requestID: "toolu_1", answer: .allowOnce),
            .answerApproval(taskID: "T1", requestID: "toolu_1", answer: .deny),
            .stopTurn(taskID: "T1"),
            .markRead(taskID: "T1"),
            .answerQuestion(taskID: "T1", requestID: "q", answers: [RemoteQuestionAnswer(questionId: "a", options: ["Grid"]),
                                                                     RemoteQuestionAnswer(questionId: "b", skipped: true)]),
            .reviewPlan(taskID: "T1", requestID: "p", decision: .keepPlanning, reason: "Smaller steps"),
            .createTask(RemoteTaskStart(projectID: "P", text: "Add a toggle")),
            .createTask(RemoteTaskStart(projectID: "P", text: "", harness: "codex", settings: ["model": "gpt-6"], worktree: true,
                                        images: [RemoteImage(type: "image/png", data: Data([0x89, 0x50, 0x4E, 0x47]))])),
            .sendMessage(taskID: "T1", text: "Like this", images: [RemoteImage(type: "image/jpeg", data: Data([0xFF, 0xD8, 0xFF]))],
                         followUp: .queue),
            .answerApproval(taskID: "T1", requestID: "toolu_1", answer: .allowForSession),
            .answerApproval(taskID: "T1", requestID: "toolu_1", answer: .deny, note: "Run only the unit tests"),
            .newTaskOptions(projectID: "P", harness: nil),
            .newTaskOptions(projectID: "P", harness: "codex", accountID: "account", composer: true, readCommands: true),
            .createTask(RemoteTaskStart(projectID: "P", text: "Run", accountID: "account", confirmed: true)),
            .newTaskOptions(projectID: "P", harness: "antigravity-cli", settings: ["model": "gemini-3-pro"]),
            .limitAccounts(taskID: "T1"),
            .continueWithAccount(taskID: "T1", accountID: "conn-2"),
            .setAutoContinue(taskID: "T1", enabled: true),
            .actOnQueued(taskID: "T1", itemID: "queued:1", action: .stopAndSend),
            .answerHandoff(taskID: "T1", requestID: "h", answer: .decline),
            .chooseAnswer(taskID: "T1", requestID: "r", choice: "1"),
            .chooseAnswer(taskID: "T1", requestID: "r", choice: "0", note: "Not now",
                          values: ["repo": .text("acme/web"), "private": .flag(true), "count": .number(3), "teams": .list(["web"])]),
            .uploadFile(RemoteUploadPart(uploadID: "6F9619FF-8B86-D011-B42D-00C04FC964FF", name: "a.pdf", mediaType: "application/pdf",
                                         size: 3, offset: 0, data: Data([1, 2, 3]))),
            .sendMessage(taskID: "T1", text: "", files: ["6F9619FF-8B86-D011-B42D-00C04FC964FF"]),
            .registerPush(provider: "fcm", token: "t"),
            .unregisterPush,
            .forgetDevice,
            .itemDetail(taskID: "T1", itemID: "i:1"),
            .actOnSuggestion(taskID: "T1", suggestionID: "task_1", action: .start),
            .actOnSuggestion(taskID: "T1", suggestionID: "task_1", action: .start, start: RemoteSuggestionStart(
                harness: "codex", settings: ["model": "gpt-6"], projectID: "P1", worktree: true, accountID: "account-1",
                confirmed: true)),
            .suggestionOptions(taskID: "T1", suggestionID: "task_1", harness: "codex", settings: ["model": "gpt-6"],
                               projectID: "P1", accountID: "account-1", composer: true),
            .setPinned(taskID: "T1", pinned: false),
            .archiveTask(taskID: "T1"),
            .answerLink(requestID: "L", approve: true),
            .revealLink(nonce: Data(repeating: 9, count: 32)),
            .scheduledTaskOptions(projectID: "P", harness: "claude-code", settings: ["permissionMode": "bypassPermissions"], scheduleID: "S", accountID: "account-1"),
            .saveScheduledTask(scheduleID: nil, definition: Data("{}".utf8), settings: [:], confirmed: false),
            .saveScheduledTask(scheduleID: "S", definition: Data("{}".utf8), settings: ["model": "opus"], confirmed: true),
            .deleteScheduledTasks(scheduleIDs: ["S", "S2"], completedOnly: true, confirmed: true),
            .scheduledTasks,
            .runScheduledTask(scheduleID: "S"),
            .setScheduledTaskEnabled(scheduleID: "S", enabled: false),
            .taskOutputs(taskID: "T1"),
            .workspaceFiles(taskID: "T1"),
            .projectWorkspaceFiles(projectID: "P1"),
            .readFile(taskID: "T1", path: "reports/crash-notes.txt", offset: 4_194_304),
            .taskSettings(taskID: "T1"),
            .taskSettings(taskID: "T1", prepare: true),
            .taskSettings(taskID: "T1", modelsOnly: true),
            .taskSettings(taskID: "T1", prepare: true, modelsOnly: true),
            .setTaskSetting(taskID: "T1", setting: "model", value: "opus"),
            .setTaskSetting(taskID: "T1", setting: "permissionMode", value: "bypassPermissions", confirmed: true),
            .composerState(taskID: "T1"),
            .composerAction(taskID: "T1", action: "edit", itemID: "queued:1", value: String(repeating: "Edited ", count: 500)),
            .composerAction(taskID: "T1", action: "connector", itemID: "connector-id", value: "off"),
            .composerCommands(taskID: "T1"),
            .runComposerCommand(taskID: "T1", command: "compact"),
            .runComposerCommand(taskID: "T1", command: "compact", arguments: "Keep the API notes"),
            .editMessage(taskID: "T1", turnID: "turn-3", text: "Run only the unit tests"),
            .forkTask(taskID: "T1", turnID: "turn-3"),
            .forkTask(taskID: "T1", turnID: nil),
            .watchTab(taskID: "T1", tabID: nil, maxWidth: nil, maxHeight: nil),
            .watchTab(taskID: "T1", tabID: "K", maxWidth: 1080, maxHeight: 2000),
            .watchTab(taskID: "T1", tabID: nil, maxWidth: nil, maxHeight: nil, listOnly: true),
            .unwatchTab(taskID: "T1"),
            .tabFrameAck(taskID: "T1", tabID: "K", frame: 3),
            .tabInput(taskID: "T1", tabID: "K", input: .click(x: 412.5, y: 236, clickCount: 2)),
            .tabInput(taskID: "T1", tabID: "K", input: RemoteTabInput(kind: .scroll, x: 10, y: 20, deltaY: -120)),
            .tabInput(taskID: "T1", tabID: "K", input: .text("안녕하세요")),
            .openTab(taskID: "T1", tabID: nil, address: "http://localhost:3000"),
            .openTab(taskID: "T1", tabID: "K", address: "https://example.com"),
            .closeTab(taskID: "T1", tabID: "K"),
            .answerTabPermission(taskID: "T1", tabID: "K", prompt: (1 << 62) | 7, answer: .allow),
            .takeTabControl(taskID: "T1", tabID: "K"),
            .hostSettings(watching: true),
            .hostSettings(watching: false),
            .setHostSetting(setting: "follow_up_behavior", value: "steer", confirmed: true),
            .saveHostInstructions(text: "Keep tests fast."),
            .hostCLIUpdate(action: "check", harness: "codex"),
            .hostCLIUpdate(action: "checkAll"),
            .openTerminal(taskID: "T1"),
            .openTerminal(taskID: "T1", columns: 132, rows: 40),
            .openTerminal(taskID: "T1", keepRunning: true, terminalID: "term-1"),
            .openTerminal(taskID: "T1", keepRunning: true, resume: true),
            .terminalInput(taskID: "T1", terminalID: "term-1", data: Data("ls\r".utf8)),
            .terminalResize(taskID: "T1", terminalID: "term-1", columns: 100, rows: 30),
            .terminalStatus(taskID: "T1", terminalID: "term-1"),
            .closeTerminal(taskID: "T1", terminalID: "term-1"),
            .terminalOutputAck(taskID: "T1", terminalID: "term-1", sequence: 7),
            .hostAccounts(),
            .hostAccounts(watching: false, refreshHarnesses: ["codex", "claude-code"]),
            .setHostAccount(harness: "codex", accountID: "account-1"),
            .setHostAccount(harness: "codex", automaticAssignment: true),
            .setHostAccount(settingID: "move_tasks_with_room", enabled: false),
            .setHostHarnessRuntime(harness: "codex", choiceID: "choice-1"),
            .setHostConnector(id: "connector-id", enabled: true),
            .connectorSetup(.init(action: .start, operationID: "00000000-0000-4000-8000-000000000001",
                                  draft: .init(presetID: "github", token: "input-token"))),
            .mailCalendarState(),
            .mailCalendarState(watching: false),
            .mailCalendarV2State(),
            .mailCalendarV2State(watching: false),
            .mailCalendarV2(.init(action: .listThreads, folder: .unread, limit: 20)),
            .mailCalendarV2(.init(action: .readThread, accountId: "6D3B0A6E-1F7A-4C52-9C55-6A2B8F0D1E01", threadId: "t-1")),
            .mailCalendarV2(.init(action: .updateMessage, accountId: "6D3B0A6E-1F7A-4C52-9C55-6A2B8F0D1E01", threadId: "t-1", messageAction: .markRead)),
            .mailCalendarV2(.init(action: .listEvents, startMs: 1_763_856_000_000, endMs: 1_764_460_800_000)),
            .mailCalendarV2(.init(action: .respondEvent, calendarId: "primary", eventId: "evt-1", response: .accepted)),
            .calendar(action: "accounts", data: nil),
            .calendar(action: "events", data: Data(#"{"accountID":"6D3B0A6E-1F7A-4C52-9C55-6A2B8F0D1E01"}"#.utf8)),
            .mail(action: "inbox", data: Data(#"{"accountID":"6D3B0A6E-1F7A-4C52-9C55-6A2B8F0D1E01"}"#.utf8)),
            .mail(action: "saveDraft", data: Data("{}".utf8), files: ["8A1C2D3E-0000-4000-8000-000000000001"]),
            .taskRail(taskID: "T1"),
            .taskRail(taskID: "T1", watching: false),
            .railAction(taskID: "T1", action: "stop"),
            .railAction(taskID: "T1", action: "stop", targetID: "agent-1", confirmed: true),
            .taskAction(taskID: "T1", action: RemoteTaskAction(.rename, value: "A better title")),
            .taskAction(taskID: "T1", action: RemoteTaskAction(.delete, confirmed: true)),
            .projectAction(projectID: "P", pinned: true, archive: false),
            .projectAction(projectID: "P", pinned: nil, archive: true),
            .readReview(taskID: "T1", query: RemoteReviewQuery(.diff, repository: "/tmp/repo", target: "staged",
                                                               path: "README.md")),
            .writeReview(taskID: "T1", change: RemoteReviewChange(.stage, expected: Self.fingerprint), confirmed: false),
            .writeReview(taskID: "T1", change: RemoteReviewChange(.discard, repository: "/tmp/repo", expected: Self.fingerprint),
                         confirmed: true),
            .writeFile(taskID: "T1", path: "Sources/main.swift", data: Data("let x = 1\n".utf8),
                       sha256: String(repeating: "a", count: 64)),
            .presence(active: true),
            .archivedTasks(cursor: nil),
            .archivedTasks(cursor: "40"),
            .taskAccounts(taskID: "T1"),
            .taskAccounts(taskID: "T1", refresh: true),
            .openOriginalConversation(taskID: "T1")
        ]
        for (index, request) in requests.enumerated() {
            let envelope = RemoteRequestEnvelope(id: "\(index)", request: request)
            XCTAssertEqual(try RemoteRequestEnvelope.decode(envelope.encoded()).get(), envelope, "\(request)")
        }
        // "Every": a case added to `RemoteRequest` fails here until the list above has a request of it.
        let covered = Set(requests.map { Mirror(reflecting: $0).children.first?.label ?? "\($0)" })
        let declared = try Self.declaredRequestCases()
        XCTAssertEqual(declared.subtracting(covered).sorted(), [], "Requests this test does not encode and decode")
        XCTAssertEqual(covered.subtracting(declared).sorted(), [], "Requests the declaration was not read for")
    }

    /// The names of `RemoteRequest`'s cases, read from its declaration: an enum whose cases carry values
    /// cannot list them itself.
    private static func declaredRequestCases() throws -> Set<String> {
        let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/YardletRemote/RemoteProtocol.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "public enum RemoteRequest"))
        let end = try XCTUnwrap(source.range(of: "public var type: String", range: start.upperBound..<source.endIndex))
        let cases = try NSRegularExpression(pattern: #"^\s*case (\w+)"#, options: .anchorsMatchLines)
        let declaration = String(source[start.upperBound..<end.lowerBound])
        return Set(cases.matches(in: declaration, range: NSRange(declaration.startIndex..., in: declaration)).compactMap {
            Range($0.range(at: 1), in: declaration).map { String(declaration[$0]) }
        })
    }

    func testConnectorSetupBoundsCredentialsAndKeepsBrowserRepliesOutOfAuditTargets() throws {
        let operationID = UUID().uuidString
        let stepID = UUID().uuidString
        let callback = "http://127.0.0.1:47823/callback?state=private-state&code=private-code"
        let requests: [RemoteConnectorSetupRequest] = [
            .init(action: .start, operationID: operationID,
                  draft: .init(name: "Custom", serverURL: "https://example.com/mcp", token: "private-token",
                               tokenHeader: "X-API-Key", clientID: "client", clientSecret: "private-client-secret")),
            .init(action: .start, operationID: operationID, connectorID: UUID().uuidString),
            .init(action: .start, operationID: operationID, draft: .init(token: "corrected-token"),
                  connectorID: UUID().uuidString),
            .init(action: .start, operationID: operationID,
                  draft: .init(clientID: "corrected-client", clientSecret: "corrected-secret"), connectorID: UUID().uuidString),
            .init(action: .poll, operationID: operationID),
            .init(action: .answer, operationID: operationID, reply: .init(stepID: stepID, value: callback)),
            .init(action: .answer, operationID: operationID, reply: .init(stepID: stepID, accepted: false)),
            .init(action: .cancel, operationID: operationID)
        ]
        for setup in requests {
            let request = RemoteRequest.connectorSetup(setup)
            let envelope = RemoteRequestEnvelope(id: "setup", request: request)
            XCTAssertEqual(try RemoteRequestEnvelope.decode(envelope.encoded()).get(), envelope)
            XCTAssertEqual(request.requiredPermission, .settings)
            XCTAssertEqual(request.isCommand, setup.action != .poll)
            XCTAssertEqual(request.auditTarget, operationID)
            XCTAssertNil(request.taskID)
            XCTAssertNil(request.settingID)
        }
        let invalid: [RemoteConnectorSetupRequest] = [
            .init(action: .start, operationID: "private-token", draft: .init(presetID: "github")),
            .init(action: .start, operationID: operationID),
            .init(action: .start, operationID: operationID, draft: .init()),
            .init(action: .start, operationID: operationID, draft: .init(presetID: "github"), connectorID: UUID().uuidString),
            .init(action: .start, operationID: operationID, draft: .init(serverURL: "https://other.example/mcp"),
                  connectorID: UUID().uuidString),
            .init(action: .start, operationID: operationID, draft: .init(name: "Retargeted"), connectorID: UUID().uuidString),
            .init(action: .poll, operationID: operationID, draft: .init(presetID: "github")),
            .init(action: .cancel, operationID: operationID, reply: .init(stepID: stepID, accepted: true)),
            .init(action: .answer, operationID: operationID),
            .init(action: .answer, operationID: operationID, reply: .init(stepID: "not-a-step", accepted: true)),
            .init(action: .answer, operationID: operationID, reply: .init(stepID: stepID, value: callback, accepted: true)),
            .init(action: .start, operationID: operationID, draft: .init(presetID: "github", token: String(repeating: "x", count: 16_385))),
            .init(action: .answer, operationID: operationID, reply: .init(stepID: stepID, value: String(repeating: "x", count: 16_385)))
        ]
        for setup in invalid {
            let envelope = RemoteRequestEnvelope(id: "setup", request: .connectorSetup(setup))
            guard case let .failure(failure) = RemoteRequestEnvelope.decode(envelope.encoded()) else {
                XCTFail("Invalid setup was accepted")
                continue
            }
            XCTAssertTrue([.badRequest, .tooLarge].contains(failure.error.code))
            XCTAssertFalse(failure.error.message.contains("private-token"))
        }
        var response = RemoteResponse(re: "setup")
        response.connectorSetup = .init(operationID: operationID,
                                       step: .init(id: stepID, kind: .listen, port: 47823, state: "private-state"))
        XCTAssertEqual(try JSONDecoder().decode(RemoteResponse.self, from: JSONEncoder().encode(response)), response)
    }

    func testTheDocumentedRequestsDecode() throws {
        let markRead = try decode(#"{"id": "17", "type": "markRead", "taskId": "4C1F"}"#)
        XCTAssertEqual(markRead, RemoteRequestEnvelope(id: "17", request: .markRead(taskID: "4C1F")))
        // §15.9: a Start with the chip's Options carries its choices; a Start with none, or another action, carries none.
        let options = try decode(#"{"id": "41", "type": "actOnSuggestion", "taskId": "4C1F", "suggestionId": "task_1a2b3c4d", "action": "start", "harness": "codex", "settings": {"model": "gpt-6", "reasoningEffort": "high"}, "worktree": false}"#)
        XCTAssertEqual(options.request, .actOnSuggestion(taskID: "4C1F", suggestionID: "task_1a2b3c4d", action: .start,
            start: RemoteSuggestionStart(harness: "codex", settings: ["model": "gpt-6", "reasoningEffort": "high"], worktree: false)))
        let plain = try decode(#"{"id": "19", "type": "actOnSuggestion", "taskId": "4C1F", "suggestionId": "task_1a2b3c4d", "action": "start"}"#)
        XCTAssertEqual(plain.request, .actOnSuggestion(taskID: "4C1F", suggestionID: "task_1a2b3c4d", action: .start))
        let here = try decode(#"{"id": "20", "type": "actOnSuggestion", "taskId": "4C1F", "suggestionId": "task_1a2b3c4d", "action": "here", "harness": "codex"}"#)
        XCTAssertEqual(here.request, .actOnSuggestion(taskID: "4C1F", suggestionID: "task_1a2b3c4d", action: .here))
        let read = try decode(#"{"id": "40", "type": "suggestionOptions", "taskId": "4C1F", "suggestionId": "task_1a2b3c4d", "harness": "codex"}"#)
        XCTAssertEqual(read.request, .suggestionOptions(taskID: "4C1F", suggestionID: "task_1a2b3c4d", harness: "codex"))
        let answer = try decode(#"{"id":"8","type":"answerApproval","taskId":"T","requestId":"toolu_01","answer":"allowOnce","extra":true}"#)
        XCTAssertEqual(answer.request, .answerApproval(taskID: "T", requestID: "toolu_01", answer: .allowOnce))
        let reveal = try decode(#"{"id":"1","type":"revealLink","nonce":"\#(RemoteEncoding.base64url(Data(repeating: 1, count: 32)))"}"#)
        XCTAssertEqual(reveal.request, .revealLink(nonce: Data(repeating: 1, count: 32)))

        // §15.21's requests decode as written and encode back to the same JSON.
        let schedules: [(String, RemoteRequest)] = [
            (#"{"id": "31", "type": "scheduledTasks"}"#, .scheduledTasks),
            (#"{"id": "32", "type": "runScheduledTask", "scheduleId": "6B0E…"}"#, .runScheduledTask(scheduleID: "6B0E…")),
            (#"{"id": "33", "type": "setScheduledTaskEnabled", "scheduleId": "6B0E…", "enabled": false}"#,
             .setScheduledTaskEnabled(scheduleID: "6B0E…", enabled: false))
        ]
        for (json, request) in schedules {
            let envelope = try decode(json)
            XCTAssertEqual(envelope.request, request)
            XCTAssertTrue(envelope.request.isCommand == (request != .scheduledTasks), json)
            let written = try XCTUnwrap(JSONSerialization.jsonObject(with: envelope.encoded()) as? NSDictionary)
            XCTAssertEqual(written, try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary))
        }
        XCTAssertEqual(try? RemoteRequestEnvelope.decode(Data(#"{"id":"34","type":"setScheduledTaskEnabled","scheduleId":"S"}"#.utf8)).get(),
                       nil, "enabled is required")
    }

    func testTheDocumentedScheduleListDecodes() throws {
        let json = #"""
        {"re": "31", "ok": true, "schedules": [
          {"id": "6B0E…", "name": "Morning check", "when": "Every day at 9:00 AM", "enabled": true, "running": false,
           "nextRunAt": 1792200000000, "status": "Next run tomorrow at 9:00 AM", "projectName": "acme-web",
           "harnessName": "Codex",
           "lastRun": {"at": 1792158000000, "outcome": "started", "taskId": "4C1F…", "line": "Last run today at 9:00 AM"}}]}
        """#
        let response = try JSONDecoder().decode(RemoteResponse.self, from: Data(json.utf8))
        let schedule = try XCTUnwrap(response.schedules?.first)
        XCTAssertEqual(schedule, RemoteSchedule(
            id: "6B0E…", name: "Morning check", when: "Every day at 9:00 AM", enabled: true, running: false,
            nextRunAt: 1_792_200_000_000, status: "Next run tomorrow at 9:00 AM", projectName: "acme-web", harnessName: "Codex",
            lastRun: RemoteSchedule.Run(at: 1_792_158_000_000, outcome: .started, taskId: "4C1F…", line: "Last run today at 9:00 AM")))
        // Written back, it is the same JSON.
        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: RemoteJSON.encoder.encode(response)) as? NSDictionary)
        XCTAssertEqual(written, try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary))
        for outcome in [RemoteSchedule.Run.Outcome.deferred, .expired] {
            let run = RemoteSchedule.Run(at: 1, outcome: outcome, line: "Pending or expired")
            XCTAssertEqual(try JSONDecoder().decode(RemoteSchedule.Run.self, from: RemoteJSON.encoder.encode(run)), run)
        }
        // An outcome a later Mac adds reads as a failure.
        let later = try JSONDecoder().decode(RemoteSchedule.Run.self, from: Data(#"{"at": 1, "outcome": "futureOutcome", "line": "x"}"#.utf8))
        XCTAssertEqual(later.outcome, .failed)
    }

    /// §15.25 as the contract writes it: its requests and events read and write back the same JSON, none is a command,
    /// and they have a rate of their own; an input that lacks what its kind needs is refused before it reaches a tab.
    func testTheDocumentedBrowserTabRequestsDecode() throws {
        let requests: [(String, RemoteRequest)] = [
            (#"{"id": "40", "type": "watchTab", "taskId": "4C1F…", "maxWidth": 1080, "maxHeight": 2000}"#,
             .watchTab(taskID: "4C1F…", tabID: nil, maxWidth: 1080, maxHeight: 2000)),
            (#"{"id": "41", "type": "tabInput", "taskId": "4C1F…", "tabId": "9B21…", "input": {"kind": "click", "x": 412.5, "y": 236}}"#,
             .tabInput(taskID: "4C1F…", tabID: "9B21…", input: .click(x: 412.5, y: 236))),
            (#"{"id": "42", "type": "tabFrameAck", "taskId": "4C1F…", "tabId": "9B21…", "frame": 3}"#,
             .tabFrameAck(taskID: "4C1F…", tabID: "9B21…", frame: 3)),
            (#"{"id": "43", "type": "unwatchTab", "taskId": "4C1F…"}"#, .unwatchTab(taskID: "4C1F…")),
            (#"{"id": "49", "type": "watchTab", "taskId": "4C1F…", "maxWidth": 1170, "viewport": {"width": 390, "height": 844, "mobile": true}}"#,
             .watchTab(taskID: "4C1F…", tabID: nil, maxWidth: 1170, maxHeight: nil,
                       viewport: RemoteTabViewport(width: 390, height: 844, mobile: true))),
            (#"{"id": "52", "type": "watchTab", "taskId": "4C1F…", "listOnly": true}"#,
             .watchTab(taskID: "4C1F…", tabID: nil, maxWidth: nil, maxHeight: nil, listOnly: true)),
            (#"{"id": "54", "type": "watchTab", "taskId": "4C1F…", "maxWidth": 1170, "framesInFlight": 2}"#,
             .watchTab(taskID: "4C1F…", tabID: nil, maxWidth: 1170, maxHeight: nil, framesInFlight: 2))
        ]
        for (json, request) in requests {
            let envelope = try decode(json)
            XCTAssertEqual(envelope.request, request)
            XCTAssertFalse(envelope.request.isCommand, json)
            XCTAssertTrue(envelope.request.isTabTraffic, json)
            XCTAssertEqual(envelope.request.taskID, "4C1F…")
            let written = try XCTUnwrap(JSONSerialization.jsonObject(with: envelope.encoded()) as? NSDictionary)
            XCTAssertEqual(written, try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary))
        }
        for json in [#"{"id":"44","type":"watchTab"}"#, #"{"id":"45","type":"watchTab","taskId":"T","maxWidth":5000}"#,
                     #"{"id":"46","type":"tabFrameAck","taskId":"T","tabId":"K"}"#,
                     #"{"id":"47","type":"tabInput","taskId":"T","tabId":"K"}"#,
                     #"{"id":"48","type":"tabInput","taskId":"T","tabId":"K","input":{"kind":"swipe"}}"#,
                     #"{"id":"50","type":"watchTab","taskId":"T","viewport":{"width":120,"height":844}}"#,
                     #"{"id":"51","type":"watchTab","taskId":"T","viewport":{"width":390,"height":9000}}"#,
                     #"{"id":"53","type":"watchTab","taskId":"T","tabId":"K","listOnly":true}"#,
                     #"{"id":"55","type":"watchTab","taskId":"T","framesInFlight":3}"#,
                     #"{"id":"56","type":"watchTab","taskId":"T","framesInFlight":0}"#] {
            guard case let .failure(failure) = RemoteRequestEnvelope.decode(Data(json.utf8)) else { return XCTFail(json) }
            XCTAssertEqual(failure.error.code, .badRequest, json)
        }
        let problems: [(RemoteTabInput, RemoteErrorCode?)] = [
            (.click(x: 1, y: 2), nil), (RemoteTabInput(kind: .click), .badRequest),
            (.click(x: .nan, y: 2), .badRequest), (.click(x: 1, y: 2, button: "fourth"), .badRequest),
            (RemoteTabInput(kind: .mouse, x: 1, y: 2, action: "down"), nil), (RemoteTabInput(kind: .mouse, x: 1, y: 2), .badRequest),
            (RemoteTabInput(kind: .scroll, x: 1, y: 2), .badRequest), (RemoteTabInput(kind: .scroll, x: 1, y: 2, deltaX: 3), nil),
            (.text(""), .badRequest), (.text(String(repeating: "a", count: 4_001)), .tooLarge), (.key(""), .badRequest),
            // Under 4,000 characters, but each a family of several scalars: past the bytes.
            (.text(String(repeating: "👨‍👩‍👧‍👦", count: 1_000)), .tooLarge),
            // One character with a mark combined onto it many times: a key name of one character, past its bytes.
            (.key("e" + String(repeating: "\u{301}", count: 40)), .badRequest), (.key("Shift+ArrowLeft"), nil),
            (RemoteTabInput(kind: .navigate, action: "home"), .badRequest), (RemoteTabInput(kind: .navigate, action: "back"), nil),
            (RemoteTabInput(kind: .click, x: 1, y: 2, modifiers: ["hyper"]), .badRequest),
            // A field its kind does not take, such as text riding on a click, is refused.
            (RemoteTabInput(kind: .click, x: 1, y: 2, text: String(repeating: "a", count: 3_000)), .badRequest),
            (RemoteTabInput(kind: .text, x: 1, text: "a"), .badRequest), (RemoteTabInput(kind: .key, text: "a", key: "a"), .badRequest),
            (RemoteTabInput(kind: .navigate, x: 1, action: "back"), .badRequest)
        ]
        for (input, code) in problems { XCTAssertEqual(input.problem?.code, code, "\(input)") }

        let frame = #"""
        {"event": "tabFrame", "seq": 51, "taskId": "4C1F…", "tabId": "9B21…", "frame": 3, "image": "SlBFRw==",
         "mediaType": "image/jpeg", "width": 1080, "height": 675, "viewportWidth": 1280, "viewportHeight": 800}
        """#
        let event = try JSONDecoder().decode(RemoteEvent.self, from: Data(frame.utf8))
        XCTAssertEqual(event.image, Data("JPEG".utf8))
        XCTAssertEqual([event.width, event.height], [1080, 675])
        XCTAssertEqual(event.viewportWidth, 1280)
        let tabs = #"""
        {"re": "40", "ok": true, "taskId": "4C1F…", "tabId": "9B21…",
         "tabs": [{"tabId": "9B21…", "title": "Sign in to GitHub", "url": "https://github.com/login", "active": true,
                   "waiting": "handoff", "requestId": "h", "reason": "Sign in", "passwordField": true,
                   "editableField": true, "inputMode": "password", "editableFocusCount": 2}]}
        """#
        let watching = try JSONDecoder().decode(RemoteResponse.self, from: Data(tabs.utf8))
        XCTAssertEqual(watching.tabs, [RemoteBrowserTab(tabId: "9B21…", title: "Sign in to GitHub", url: "https://github.com/login",
                                                        active: true, waiting: "handoff", requestId: "h", reason: "Sign in",
                                                        passwordField: true, editableField: true, inputMode: "password",
                                                        editableFocusCount: 2)])
        // An older Mac's tab, with none of the focused field's words, still decodes.
        let older = try JSONDecoder().decode(RemoteBrowserTab.self, from: Data(#"{"tabId": "9B21…", "passwordField": true}"#.utf8))
        XCTAssertNil(older.editableField)
        XCTAssertNil(older.editableFocusCount)
        // The agent's mark and hold: absent from an older Mac, and from a tab the agent neither drives nor holds.
        XCTAssertNil(older.agentDriving)
        XCTAssertNil(older.agentHolding)
        let held = String(decoding: try JSONEncoder().encode(RemoteBrowserTab(tabId: "K", agentDriving: true, agentHolding: true)),
                          as: UTF8.self)
        XCTAssertTrue(held.contains(#""agentHolding":true"#) && held.contains(#""agentDriving":true"#), held)
        let free = String(decoding: try JSONEncoder().encode(RemoteBrowserTab(tabId: "K")), as: UTF8.self)
        XCTAssertFalse(free.contains("agent"), free)
    }

    /// §15.25 "What a phone needs": the keyboard comes up when a text field takes focus, again when the count goes up,
    /// and goes down when the field loses focus; where the Mac says nothing of the field, the person's keyboard stays.
    func testAPhonesKeyboardFollowsTheWatchedTabsFocusedField() {
        func state(_ tab: String = "a", editable: Bool?, count: Int? = nil) -> RemoteTabKeyboard {
            RemoteTabKeyboard(RemoteBrowserTab(tabId: tab, editableField: editable, editableFocusCount: count))
        }
        let change = RemoteTabKeyboard.change
        XCTAssertEqual(change(state(editable: nil), state(editable: true, count: 1)), .raise)
        XCTAssertEqual(change(nil, state(editable: true, count: 4)), .raise, "a tab first seen with a focused field")
        XCTAssertNil(change(state(editable: true, count: 1), state(editable: true, count: 1)), "the same focus")
        XCTAssertEqual(change(state(editable: true, count: 1), state(editable: true, count: 2)), .raise,
                       "another field, or a tap in the same one, after the person put the keyboard away")
        XCTAssertEqual(change(state(editable: true, count: 2), state(editable: nil)), .dismiss)
        XCTAssertNil(change(state(editable: nil), state(editable: nil)), "an older Mac: the keyboard stays as the person left it")
        XCTAssertEqual(change(state("a", editable: true, count: 3), state("b", editable: true, count: 1)), .raise)
        XCTAssertEqual(change(state("a", editable: true, count: 3), state("b", editable: nil)), .dismiss)
        XCTAssertEqual(change(state(editable: true, count: 3), nil), .dismiss)
    }

    /// §15.22 and §15.27 as the contract writes them: the reads read and write back the same JSON and are not commands,
    /// and both answers decode and encode back the same, the part's bytes as base64. A save is a command that takes the
    /// device's Write files, with its bytes in strict base64 and the SHA-256 of what was read.
    func testTheDocumentedTaskFilesDecode() throws {
        let requests: [(String, RemoteRequest)] = [
            (#"{"id": "34", "type": "taskOutputs", "taskId": "4C1F…"}"#, .taskOutputs(taskID: "4C1F…")),
            (#"{"id": "35", "type": "readFile", "taskId": "4C1F…", "path": "/Users/example/Desktop/report.pdf", "offset": 0}"#,
             .readFile(taskID: "4C1F…", path: "/Users/example/Desktop/report.pdf", offset: 0))
        ]
        for (json, request) in requests {
            let envelope = try decode(json)
            XCTAssertEqual(envelope.request, request)
            XCTAssertFalse(envelope.request.isCommand, json)
            XCTAssertEqual(envelope.request.taskID, "4C1F…")
            let written = try XCTUnwrap(JSONSerialization.jsonObject(with: envelope.encoded()) as? NSDictionary)
            XCTAssertEqual(written, try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary))
        }
        for json in [#"{"id":"36","type":"readFile","taskId":"T","offset":0}"#,
                     #"{"id":"37","type":"readFile","taskId":"T","path":"","offset":0}"#,
                     #"{"id":"38","type":"readFile","taskId":"T","path":"a.txt"}"#,
                     #"{"id":"39","type":"readFile","taskId":"T","path":"a.txt","offset":-1}"#,
                     #"{"id":"40","type":"taskOutputs"}"#] {
            guard case let .failure(failure) = RemoteRequestEnvelope.decode(Data(json.utf8)) else { return XCTFail(json) }
            XCTAssertEqual(failure.error.code, .badRequest, json)
        }

        let text = Data("struct App {}\n".utf8)
        let digest = String(repeating: "0f", count: 32)
        let save = #"{"id": "files-2", "type": "writeFile", "taskId": "T", "path": "Sources/App.swift", "data": "<base64 of at most 4 MiB>", "sha256": "<64 lowercase hex digits>"}"#
            .replacingOccurrences(of: "<base64 of at most 4 MiB>", with: text.base64EncodedString())
            .replacingOccurrences(of: "<64 lowercase hex digits>", with: digest)
        let envelope = try decode(save)
        XCTAssertEqual(envelope.request, .writeFile(taskID: "T", path: "Sources/App.swift", data: text, sha256: digest))
        XCTAssertTrue(envelope.request.isCommand)
        XCTAssertEqual(envelope.request.requiredPermission, .fileWrites)
        XCTAssertEqual(envelope.request.taskID, "T")
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: envelope.encoded()) as? NSDictionary)
        XCTAssertEqual(encoded, try XCTUnwrap(JSONSerialization.jsonObject(with: Data(save.utf8)) as? NSDictionary))
        func saving(_ fields: String) -> RemoteErrorCode? {
            let json = #"{"id":"41","type":"writeFile","taskId":"T","path":"a.txt""# + fields + "}"
            guard case let .failure(failure) = RemoteRequestEnvelope.decode(Data(json.utf8)) else { return nil }
            return failure.error.code
        }
        XCTAssertNil(saving(#","data":"","sha256":"\#(digest)""#), "An empty file")
        for fields in [#","sha256":"\#(digest)""#, #","data":"eA==""#, #","data":"eA==","sha256":"\#(digest.uppercased())""#,
                       #","data":"eA==","sha256":"\#(digest.dropLast())""#, #","data":"e A==","sha256":"\#(digest)""#] {
            XCTAssertEqual(saving(fields), .badRequest, fields)
        }
        let over = Data(count: RemoteProtocol.maxWriteFileBytes + 1).base64EncodedString()
        XCTAssertEqual(saving(#","data":"\#(over)","sha256":"\#(digest)""#), .tooLarge)
        let largest = Data(count: RemoteProtocol.maxWriteFileBytes).base64EncodedString()
        XCTAssertNil(saving(#","data":"\#(largest)","sha256":"\#(digest)""#))

        let outputs = #"""
        {"re": "34", "ok": true, "outputs": [
          {"path": "/Users/example/Desktop/report.pdf", "name": "report.pdf", "size": 482113, "writtenAt": 1792158000000}]}
        """#
        let listing = try JSONDecoder().decode(RemoteResponse.self, from: Data(outputs.utf8))
        XCTAssertEqual(listing.outputs, [RemoteOutput(path: "/Users/example/Desktop/report.pdf", name: "report.pdf",
                                                      size: 482_113, writtenAt: 1_792_158_000_000)])
        let listed = try XCTUnwrap(JSONSerialization.jsonObject(with: RemoteJSON.encoder.encode(listing)) as? NSDictionary)
        XCTAssertEqual(listed, try XCTUnwrap(JSONSerialization.jsonObject(with: Data(outputs.utf8)) as? NSDictionary))

        // The contract's placeholder stands for the part's bytes in base64.
        let bytes = Data("%PDF-1.4\n".utf8)
        let part = #"""
        {"re": "35", "ok": true, "path": "/Users/example/Desktop/report.pdf", "name": "report.pdf",
         "mediaType": "application/pdf", "size": 482113, "offset": 0, "data": "<base64 of up to 4 MiB>",
         "modifiedAt": 1792158000000}
        """#.replacingOccurrences(of: "<base64 of up to 4 MiB>", with: bytes.base64EncodedString())
        let read = try JSONDecoder().decode(RemoteResponse.self, from: Data(part.utf8))
        XCTAssertEqual(read.path, "/Users/example/Desktop/report.pdf")
        XCTAssertEqual(read.name, "report.pdf")
        XCTAssertEqual(read.mediaType, "application/pdf")
        XCTAssertEqual(read.size, 482_113)
        XCTAssertEqual(read.offset, 0)
        XCTAssertEqual(read.data, bytes)
        XCTAssertEqual(read.modifiedAt, 1_792_158_000_000)
        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: RemoteJSON.encoder.encode(read)) as? NSDictionary)
        XCTAssertEqual(written, try XCTUnwrap(JSONSerialization.jsonObject(with: Data(part.utf8)) as? NSDictionary))
    }

    /// §15.23 as the contract writes it: the requests read and write back the same JSON, the reads are not commands and
    /// the changes are, and the settings and commands answers decode and encode back the same.
    func testTheDocumentedTaskControlsDecode() throws {
        let requests: [(String, RemoteRequest)] = [
            (#"{"id": "40", "type": "taskSettings", "taskId": "4C1F…"}"#, .taskSettings(taskID: "4C1F…")),
            (#"{"id": "40", "type": "taskSettings", "taskId": "4C1F…", "prepare": true}"#, .taskSettings(taskID: "4C1F…", prepare: true)),
            (#"{"id": "40", "type": "taskSettings", "taskId": "4C1F…", "prepare": true, "modelsOnly": true}"#, .taskSettings(taskID: "4C1F…", prepare: true, modelsOnly: true)),
            (#"{"id": "41", "type": "setTaskSetting", "taskId": "4C1F…", "setting": "permissionMode", "value": "bypassPermissions", "confirmed": true}"#,
             .setTaskSetting(taskID: "4C1F…", setting: "permissionMode", value: "bypassPermissions", confirmed: true)),
            (#"{"id": "42", "type": "composerCommands", "taskId": "4C1F…"}"#, .composerCommands(taskID: "4C1F…")),
            (#"{"id": "43", "type": "runComposerCommand", "taskId": "4C1F…", "command": "compact", "arguments": "Keep the API notes"}"#,
             .runComposerCommand(taskID: "4C1F…", command: "compact", arguments: "Keep the API notes")),
            (#"{"id": "44", "type": "editMessage", "taskId": "4C1F…", "turnId": "3F2A…", "text": "Run only the unit tests"}"#,
             .editMessage(taskID: "4C1F…", turnID: "3F2A…", text: "Run only the unit tests")),
            (#"{"id": "45", "type": "forkTask", "taskId": "4C1F…", "turnId": "3F2A…"}"#, .forkTask(taskID: "4C1F…", turnID: "3F2A…"))
        ]
        for (json, request) in requests {
            let envelope = try decode(json)
            XCTAssertEqual(envelope.request, request)
            XCTAssertEqual(envelope.request.isCommand, !["taskSettings", "composerCommands"].contains(request.type), json)
            XCTAssertEqual(envelope.request.taskID, "4C1F…")
            let written = try XCTUnwrap(JSONSerialization.jsonObject(with: envelope.encoded()) as? NSDictionary)
            XCTAssertEqual(written, try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary))
        }
        for json in [#"{"id":"46","type":"setTaskSetting","taskId":"T","value":"opus"}"#,
                     #"{"id":"47","type":"runComposerCommand","taskId":"T"}"#,
                     #"{"id":"48","type":"editMessage","taskId":"T","text":"x"}"#,
                     #"{"id":"49","type":"forkTask"}"#] {
            guard case let .failure(failure) = RemoteRequestEnvelope.decode(Data(json.utf8)) else { return XCTFail(json) }
            XCTAssertEqual(failure.error.code, .badRequest, json)
        }

        let settings = #"""
        {"re": "40", "ok": true, "taskId": "4C1F…", "settings": [
          {"id": "permissionMode", "name": "Permission mode", "role": "permission", "value": "default",
           "choices": [{"value": "default", "name": "Manual"}, {"value": "acceptEdits", "name": "Accept edits"},
                       {"value": "bypassPermissions", "name": "Bypass permissions",
                        "confirm": {"title": "Bypass permission checks?",
                                    "message": "Claude Code will change files and run commands without asking.",
                                    "button": "Use bypass permissions"}}]},
          {"id": "model", "name": "Model", "role": "model", "value": "opus",
           "choices": [{"value": "opus", "name": "Opus 5.5"}, {"value": "sonnet", "name": "Sonnet 5.5"}]},
          {"id": "effort", "name": "Effort", "role": "effort", "value": "high",
           "choices": [{"value": "medium", "name": "Medium"}, {"value": "high", "name": "High"}]}]}
        """#
        let read = try JSONDecoder().decode(RemoteResponse.self, from: Data(settings.utf8))
        XCTAssertEqual(read.settings?.map(\.role), ["permission", "model", "effort"])
        XCTAssertEqual(read.settings?.first?.choices.last?.confirm?.button, "Use bypass permissions")
        let rewritten = try XCTUnwrap(JSONSerialization.jsonObject(with: RemoteJSON.encoder.encode(read)) as? NSDictionary)
        XCTAssertEqual(rewritten, try XCTUnwrap(JSONSerialization.jsonObject(with: Data(settings.utf8)) as? NSDictionary))

        let commands = #"""
        {"re": "42", "ok": true, "taskId": "4C1F…", "commands": [
          {"name": "compact", "description": "Clear conversation history but keep a summary in context",
           "argumentHint": "<optional custom summarization instructions>"},
          {"name": "clear", "description": "Start a new conversation and keep this chat."}]}
        """#
        let listed = try JSONDecoder().decode(RemoteResponse.self, from: Data(commands.utf8))
        XCTAssertEqual(listed.commands?.map(\.name), ["compact", "clear"])
        let relisted = try XCTUnwrap(JSONSerialization.jsonObject(with: RemoteJSON.encoder.encode(listed)) as? NSDictionary)
        XCTAssertEqual(relisted, try XCTUnwrap(JSONSerialization.jsonObject(with: Data(commands.utf8)) as? NSDictionary))
    }

    func testRequestsThatCannotBeReadSayWhy() {
        func failure(_ json: String) -> RemoteRequestEnvelope.DecodingFailure? {
            guard case let .failure(failure) = RemoteRequestEnvelope.decode(Data(json.utf8)) else { return nil }
            return failure
        }
        XCTAssertEqual(failure("[1, 2]")?.error.code, .badRequest)
        XCTAssertEqual(failure("not json")?.error.code, .badRequest)
        XCTAssertEqual(failure(#"{"type":"snapshot"}"#)?.error.code, .badRequest)
        XCTAssertEqual(failure(#"{"id":"3","type":"launchMissiles"}"#), .init(id: "3", error: RemoteError(.unknownType, "Unknown type launchMissiles")))
        XCTAssertEqual(failure(#"{"id":"4","type":"markRead"}"#)?.error.code, .badRequest)
        XCTAssertEqual(failure(#"{"id":"5","type":"answerApproval","taskId":"T","requestId":"r","answer":"allowAlways"}"#)?.error.code, .badRequest)
        XCTAssertEqual(failure(#"{"id":6,"type":"ping"}"#)?.error.code, .badRequest)
        // Protocol 1's requests are gone.
        XCTAssertEqual(failure(#"{"id":"7","type":"hello","token":"x"}"#), .init(id: "7", error: RemoteError(.unknownType, "Unknown type hello")))
        XCTAssertEqual(failure(#"{"id":"8","type":"revealLink","nonce":"AAAA"}"#)?.error.code, .badRequest)
        // An ID longer than any the Mac makes, whatever the request (§7).
        let task = String(repeating: "T", count: RemoteProtocol.maxOwnIDBytes)
        XCTAssertNil(failure(#"{"id":"9","type":"readFile","taskId":"\#(task)","path":"a.txt","offset":0}"#))
        XCTAssertEqual(failure(#"{"id":"9","type":"readFile","taskId":"\#(task)X","path":"a.txt","offset":0}"#)?.error,
                       RemoteError(.badRequest, "taskId is too long"))
        let request = String(repeating: "r", count: RemoteProtocol.maxProviderIDBytes + 1)
        XCTAssertEqual(failure(#"{"id":"10","type":"answerApproval","taskId":"T","requestId":"\#(request)","answer":"deny"}"#)?.error,
                       RemoteError(.badRequest, "requestId is too long"))
        XCTAssertEqual(failure(#"{"id":"11","type":"snapshot","scheduleId":"\#(task)X"}"#)?.error.code, .badRequest)
    }

    // MARK: - Responses and events

    func testResponsesAndEventsAreTheDocumentedJSON() throws {
        XCTAssertEqual(RemoteJSON.string(RemoteResponse(re: "17")), #"{"ok":true,"re":"17"}"#)
        XCTAssertEqual(RemoteJSON.string(RemoteResponse.failure("18", RemoteError(.notFound, "No task"))),
                       #"{"error":{"code":"notFound","message":"No task"},"ok":false,"re":"18"}"#)
        var settingsEvent = RemoteEvent(.taskSettingsChanged)
        settingsEvent.taskId = "T"
        XCTAssertEqual(RemoteJSON.string(settingsEvent), #"{"event":"taskSettingsChanged","taskId":"T"}"#)
        settingsEvent.composerChanged = true
        XCTAssertEqual(RemoteJSON.string(settingsEvent), #"{"composerChanged":true,"event":"taskSettingsChanged","taskId":"T"}"#)
        XCTAssertEqual(try JSONDecoder().decode(RemoteEvent.self, from: RemoteJSON.encoder.encode(settingsEvent)), settingsEvent)
        var event = RemoteEvent(.conversation)
        event.seq = 5
        event.taskId = "T"
        var item = RemoteItem(id: "i:91AA", turnId: "3F2A", kind: .assistant)
        item.role = "answer"
        item.text = "All **12** tests pass."
        item.streaming = true
        event.changes = [.remove("req:toolu_01"), .upsert(item, after: "i:5D0C")]
        XCTAssertEqual(RemoteJSON.string(event), #"{"changes":[{"id":"req:toolu_01","op":"remove"},{"after":"i:5D0C","item":{"id":"i:91AA","kind":"assistant","role":"answer","streaming":true,"text":"All **12** tests pass.","turnId":"3F2A"},"op":"upsert"}],"event":"conversation","seq":5,"taskId":"T"}"#)

        let task = RemoteTask(id: "T", title: "Approve", harness: "claude-code", harnessName: "Claude Code", projectId: "P",
                              attention: .waiting, indicator: .awaitingApproval, pendingRequest: .approval,
                              running: true, lastActivityAt: 1_792_158_000_000, parentTaskId: "Q")
        var snapshot = RemoteResponse(re: "2")
        snapshot.projects = [RemoteProject(id: "chats", name: "Chats", kind: .chats)]
        snapshot.tasks = [task]
        let data = try RemoteJSON.encoder.encode(snapshot)
        XCTAssertEqual(try JSONDecoder().decode(RemoteResponse.self, from: data), snapshot)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let first = try XCTUnwrap((object["tasks"] as? [[String: Any]])?.first)
        XCTAssertEqual(first["attention"] as? String, "waiting")
        XCTAssertEqual(first["indicator"] as? String, "awaitingApproval")
        XCTAssertEqual(first["lastActivityAt"] as? Int64, 1_792_158_000_000)
        XCTAssertEqual(first["unread"] as? Bool, false)
    }

    func testEveryErrorCodeIsDocumented() throws {
        let document = try String(contentsOf: Self.protocolDocument, encoding: .utf8)
        for code in RemoteErrorCode.allCases {
            XCTAssertTrue(document.contains("| `\(code.rawValue)` |"), "\(code.rawValue) is missing from the error table")
        }
        // A client words a refusal by its reason (§2), so every reason is in the reasons table.
        for reason in RemoteRefusal.allCases {
            XCTAssertTrue(document.contains("| `\(reason.rawValue)` |"), "\(reason.rawValue) is missing from the reasons table")
        }
        for name in ["tasksChanged", "attention", "conversation", "conversationReset", "conversationEnded", "revoked", "closing",
                     "linked", "linkRefused", "linkRequest", "linkResolved", "schedulesChanged"] {
            XCTAssertTrue(document.contains("\"event\": \"\(name)\""), name)
        }
        XCTAssertTrue(document.contains("port **\(RemoteProtocol.securePort)**"))
        XCTAssertTrue(document.contains("prologue the 16 ASCII bytes `\(String(decoding: RemoteNoise.prologue, as: UTF8.self))`"))
    }

    // MARK: - Pairing

    func testDevicesAreKeptByPublicKeyInAFileOnlyThePersonReads() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "remote-devices-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "devices.json")
        let store = RemoteDeviceStore(fileURL: file)
        let key = Data(repeating: 4, count: 32)
        let device = await store.addSecure(name: "Pixel 9", publicKey: key, platform: "android")
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)

        let reopened = RemoteDeviceStore(fileURL: file)
        let known = await reopened.authenticate(publicKey: key, name: nil)
        XCTAssertEqual(known?.id, device.id)
        let stranger = await reopened.authenticate(publicKey: Data(repeating: 5, count: 32), name: nil)
        XCTAssertNil(stranger)
        try await reopened.remove(device.id)
        let removed = await reopened.authenticate(publicKey: key, name: nil)
        XCTAssertNil(removed)
    }

    // MARK: - Addresses

    func testTailscaleAndLANAddressesAreToldApart() {
        XCTAssertTrue(RemoteAddressSelection.isTailscale("100.64.0.0"))
        XCTAssertTrue(RemoteAddressSelection.isTailscale("100.127.255.255"))
        XCTAssertTrue(RemoteAddressSelection.isTailscale("fd7a:115c:a1e0::1234"))
        // Outside Tailscale's ranges: CGNAT's neighbours, another ULA, a malformed address.
        XCTAssertFalse(RemoteAddressSelection.isTailscale("100.128.0.1"))
        XCTAssertFalse(RemoteAddressSelection.isTailscale("100.63.255.255"))
        XCTAssertFalse(RemoteAddressSelection.isTailscale("fd7a:115c:a1e1::1"))
        XCTAssertFalse(RemoteAddressSelection.isTailscale("100.100.100.100.1"))
        XCTAssertTrue(RemoteAddressSelection.isPrivateLAN("192.168.0.12"))
        XCTAssertTrue(RemoteAddressSelection.isPrivateLAN("10.0.0.4"))
        XCTAssertFalse(RemoteAddressSelection.isPrivateLAN("100.64.12.34"))
    }

    func testTheSystemInterfacesIncludeLoopback() {
        // Reads only; nothing binds.
        XCTAssertTrue(RemoteAddressSelection.systemInterfaces().contains { $0.address == "127.0.0.1" })
    }

    // MARK: - Messages and limits

    func testAFilesNameKeepsNoPathAndNoHiddenStart() {
        XCTAssertEqual(RemoteUploadStore.safeName("../../etc/passwd"), "passwd")
        XCTAssertEqual(RemoteUploadStore.safeName("C:\\Users\\me\\..\\report.pdf"), "report.pdf")
        XCTAssertEqual(RemoteUploadStore.safeName(".zshrc"), "zshrc")
        XCTAssertEqual(RemoteUploadStore.safeName("a:b\u{0007}.txt"), "ab.txt")
        XCTAssertEqual(RemoteUploadStore.safeName("..."), "file")
        let long = RemoteUploadStore.safeName(String(repeating: "x", count: 200) + ".pdf")
        XCTAssertEqual(long.count, 120)
        XCTAssertTrue(long.hasSuffix(".pdf"))
        let combining = RemoteUploadStore.safeName("e" + String(repeating: "\u{0301}", count: 1_000) + ".txt")
        XCTAssertLessThanOrEqual(combining.utf8.count, 200, "A file system name holds 255 bytes")
        XCTAssertTrue(combining.hasSuffix(".txt"))
    }

    func testAnUploadIDIsNeverReusedAndWhatNoMessageTookGoesAtTheNextStart() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "remote-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var store = RemoteUploadStore(directory: directory)
        let now = Date()
        let taken = UUID().uuidString, left = UUID().uuidString
        for id in [taken, left] {
            XCTAssertEqual(try store.receive(RemoteUploadPart(uploadID: id, name: "a.txt", size: 2, offset: 0, data: Data("hi".utf8)),
                                             from: "phone", now: now).get(), 2)
        }
        let file = try store.claim([taken], from: "phone").get()[0]
        XCTAssertEqual(store.claim([taken], from: "other").map { _ in true }, .failure(RemoteError(.notFound, "An upload is not finished or has expired")))
        store.release([taken])
        // The same ID again, from any device, is refused and leaves the taken file alone.
        let reuse = store.receive(RemoteUploadPart(uploadID: taken, name: "a.txt", size: 2, offset: 0, data: Data("no".utf8)),
                                  from: "other", now: now)
        XCTAssertEqual((try? reuse.get()), nil)
        XCTAssertEqual(try String(contentsOf: file.url, encoding: .utf8), "hi")
        // A new run keeps what a message took and removes the rest.
        _ = RemoteUploadStore(directory: directory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appending(path: left).path))
    }

    /// A phone that gave up on files (removed them, or started them again under new IDs) leaves them unfinished: a
    /// fifth upload drops the one that went longest without a part instead of every later file being busy.
    func testAFifthUploadMakesRoomByDroppingTheStalestUnfinishedOne() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "remote-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var store = RemoteUploadStore(directory: directory)
        let start = Date()
        let ids = (0..<6).map { _ in UUID().uuidString }
        func first(_ id: String, at seconds: TimeInterval, device: String = "phone") -> Result<Int, RemoteError> {
            store.receive(RemoteUploadPart(uploadID: id, name: "a.bin", size: 10, offset: 0, data: Data("hi".utf8)),
                          from: device, now: start.addingTimeInterval(seconds))
        }
        for (index, id) in ids.prefix(4).enumerated() { XCTAssertEqual(try first(id, at: Double(index)).get(), 2) }
        // The first one goes on, so the second is the stalest.
        XCTAssertEqual(try store.receive(RemoteUploadPart(uploadID: ids[0], offset: 2, data: Data("ab".utf8)), from: "phone",
                                         now: start.addingTimeInterval(10)).get(), 4)
        XCTAssertEqual(try first(ids[4], at: 11).get(), 2)
        XCTAssertNil(store.uploads[ids[1]])
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appending(path: ids[1]).path))
        let dropped = store.receive(RemoteUploadPart(uploadID: ids[1], offset: 2, data: Data("ab".utf8)), from: "phone",
                                    now: start.addingTimeInterval(12))
        guard case let .failure(error) = dropped else { return XCTFail("The dropped upload took a part") }
        XCTAssertEqual(error.code, .notFound)
        // Another device's uploads are not its to drop.
        XCTAssertEqual(try first(ids[5], at: 13, device: "other").get(), 2)
        XCTAssertEqual(store.uploads.values.filter { $0.deviceID == "phone" }.count, 4)
    }

    /// Finished files no message took are limited as well, past what one message can carry, and the stalest makes room.
    /// A file a message claimed stays through that, and through the idle limit, until the message went or failed.
    func testFinishedFilesAreLimitedAndAClaimedOneStaysUntilItsMessageEnds() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "remote-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var store = RemoteUploadStore(directory: directory)
        let start = Date()
        func finished(_ device: String = "phone", at seconds: TimeInterval) throws -> String {
            let id = UUID().uuidString
            XCTAssertEqual(try store.receive(RemoteUploadPart(uploadID: id, name: "a.txt", size: 2, offset: 0, data: Data("hi".utf8)),
                                             from: device, now: start.addingTimeInterval(seconds)).get(), 2)
            return id
        }
        XCTAssertGreaterThan(RemoteUploadStore.finishedPerDevice, RemoteProtocol.maxFiles)
        let claimed = try finished(at: 0)
        let stalest = try finished(at: 1)
        let another = try finished("other", at: 2)
        XCTAssertEqual(try store.claim([claimed], from: "phone").get().count, 1)
        var ids: [String] = []
        for index in 0..<RemoteUploadStore.finishedPerDevice { ids.append(try finished(at: Double(3 + index))) }
        XCTAssertNil(store.uploads[stalest], "The last file made room")
        XCTAssertEqual(ids.filter { store.uploads[$0] != nil }.count, RemoteUploadStore.finishedPerDevice)
        XCTAssertNotNil(store.uploads[claimed])
        XCTAssertNotNil(store.uploads[another], "Another device's files are not its to drop")

        guard case let .failure(busy) = store.claim([claimed], from: "phone") else { return XCTFail("Claimed twice") }
        XCTAssertEqual(busy.code, .busy)
        let name = try XCTUnwrap(store.uploads[claimed]).file.path(percentEncoded: false)
        store.sweep(now: start.addingTimeInterval(RemoteUploadStore.idleLimit + 3600))
        XCTAssertTrue(FileManager.default.fileExists(atPath: name), "A message on its way keeps its file")
        XCTAssertEqual(store.uploads.keys.sorted(), [claimed])

        // Its message failed: the file waits for the next one, for a whole idle time.
        let failed = start.addingTimeInterval(RemoteUploadStore.idleLimit + 3700)
        store.unclaim([claimed], now: failed)
        store.sweep(now: failed.addingTimeInterval(RemoteUploadStore.idleLimit - 1))
        XCTAssertEqual(try store.claim([claimed], from: "phone").get().count, 1)
    }

    func testMessagesTheMacWouldNotSendAreRefused() {
        XCTAssertEqual(RemoteServer.validateMessage("   ")?.code, .emptyMessage)
        XCTAssertEqual(RemoteServer.validateMessage(String(repeating: "a", count: 32_001))?.code, .tooLarge)
        XCTAssertEqual(RemoteServer.validateMessage("/clear")?.code, .unsupportedCommand)
        XCTAssertEqual(RemoteServer.validateMessage("  /model gpt-5 ")?.code, .unsupportedCommand)
        XCTAssertEqual(RemoteServer.validateMessage("/review:pr 12")?.code, .unsupportedCommand)
        XCTAssertNil(RemoteServer.validateMessage("/Users/me/project/README.md is outdated"))
        XCTAssertNil(RemoteServer.validateMessage("Run the tests again"))
        XCTAssertNil(RemoteServer.validateMessage("/ alone"))
    }

    func testRatesRefillAndCommandsHaveTheirOwnBucket() {
        let start = Date(timeIntervalSince1970: 0)
        var limiter = RemoteRateLimiter(now: start)
        for _ in 0..<10 { XCTAssertTrue(limiter.admit(isCommand: true, now: start)) }
        XCTAssertFalse(limiter.admit(isCommand: true, now: start))
        XCTAssertTrue(limiter.admit(isCommand: false, now: start))
        XCTAssertTrue(limiter.admit(isCommand: true, now: start.addingTimeInterval(3.1)))
        var reads = RemoteRateLimiter(now: start)
        for _ in 0..<30 { XCTAssertTrue(reads.admit(isCommand: false, now: start)) }
        XCTAssertFalse(reads.admit(isCommand: false, now: start))
        XCTAssertEqual(reads.refusedInARow, 1)
        XCTAssertTrue(reads.admit(isCommand: false, now: start.addingTimeInterval(0.2)))
        XCTAssertEqual(reads.refusedInARow, 0)
    }

    func testTheAuditLogKeepsTypesAndTasksAndTrims() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "remote-audit-\(UUID().uuidString)/audit.log")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let log = RemoteAuditLog(fileURL: file, keptLines: 8)
        for index in 0..<30 { log.record(device: "D", type: "markRead", task: "T\(index)", result: "ok") }
        let entries = log.entries()
        XCTAssertLessThanOrEqual(entries.count, 10)
        XCTAssertEqual(entries.last?.task, "T29")
        XCTAssertEqual(entries.last?.type, "markRead")
    }

    // MARK: - Summaries

    func testASummaryIsOneShortLineWithSecretsMasked() {
        XCTAssertEqual(RemoteSummary.line(["Bash", "Run the migration tests"]), "Bash: Run the migration tests")
        XCTAssertEqual(RemoteSummary.line(["Question", nil, "Which layout?\nGrid or list"]), "Question: Which layout?")
        XCTAssertEqual(RemoteSummary.line(["Bash", "Bash"]), "Bash")
        XCTAssertNil(RemoteSummary.line([nil, "  "]))
        let long = RemoteSummary.line(["Bash", String(repeating: "echo hello ", count: 40)])
        XCTAssertEqual(long?.count, RemoteSummary.limit)
        XCTAssertEqual(long?.last, "…")

        let masked = RemoteSummary.line(["Bash", #"curl -H "Authorization: Bearer sk-live-4f9a8b7c6d5e" https://deploy:hunter2@example.test/api"#])
        XCTAssertNotNil(masked)
        XCTAssertFalse(masked!.contains("sk-live-4f9a8b7c6d5e"), masked!)
        XCTAssertFalse(masked!.contains("hunter2"), masked!)
        let assignments = RemoteSummary.masked("export GITHUB_TOKEN=ghp_abc123 API_KEY: \"s3cr3t\" --password hunter2 ls")
        XCTAssertFalse(assignments.contains("ghp_abc123") || assignments.contains("s3cr3t") || assignments.contains("hunter2"), assignments)
        XCTAssertTrue(assignments.hasSuffix("ls"))
        // A scheme or a name joined to what precedes it is still found.
        XCTAssertEqual(RemoteSummary.masked(#"1git+ssh://deploy:hunter2@host my.db_password="a"next_token=b"#),
                       #"1git+ssh://•••@host my.db_password=•••next_token=•••"#)
        XCTAssertEqual(RemoteSummary.masked("key 9f8e7d6c5b4a39281706f5e4d3c2b1a0ffeeddcc"), "key •••")
        XCTAssertEqual(RemoteSummary.masked("swift test --filter RemoteServerTests"), "swift test --filter RemoteServerTests")
        XCTAssertEqual(RemoteSummary.masked("cat /Users/me/project2/Sources/Remote/RemoteServer.swift"),
                       "cat /Users/me/project2/Sources/Remote/RemoteServer.swift")
    }

    // MARK: - Conversation window

    func testAPageIsWholeTurnsFromTheLatestAndOlderPagesComeBefore() {
        let conversation = RemoteConversation(turns: (1...25).map { Self.turn("t\($0)", items: 3) })
        var window = RemoteConversationWindow(limits: .init(maxTurns: 10, maxItems: 1_000))
        let page = window.open(conversation)
        XCTAssertEqual(Set(page.items.map(\.turnId)).count, 10)
        XCTAssertEqual(page.items.first?.turnId, "t16")
        XCTAssertEqual(page.items.last?.turnId, "t25")
        XCTAssertEqual(page.cursor, "t:t16")
        XCTAssertTrue(page.hasOlder)

        guard case let .page(older) = window.older("t:t16", in: conversation) else { return XCTFail() }
        XCTAssertEqual(older.items.first?.turnId, "t6")
        XCTAssertEqual(older.items.last?.turnId, "t15")
        guard case let .page(oldest) = window.older("t:t6", in: conversation) else { return XCTFail() }
        XCTAssertEqual(oldest.items.first?.turnId, "t1")
        XCTAssertFalse(oldest.hasOlder)
        XCTAssertNil(oldest.cursor)
        XCTAssertEqual(window.older("t:t16", in: conversation), .invalidCursor)
        XCTAssertEqual(window.sent.count, 75)
    }

    func testNextStepMetadataCountsTowardThePageBudget() {
        for plans in [true, false] {
            let turns = ["a", "b"].map { id in
                var item = RemoteItem(id: id, turnId: id, kind: .turn)
                if plans { item.planToImplement = String(repeating: "p", count: 200_000) }
                else {
                    item.nextQuestions = (0..<32).map { index in
                        RemoteNextQuestion(title: "Choose", options: Array(repeating: String(repeating: "q", count: 200), count: 32),
                                           itemID: "question-\(index)")
                    }
                }
                return RemoteTurn(id: id, items: [item])
            }
            var window = RemoteConversationWindow()
            let page = window.open(RemoteConversation(turns: turns))
            XCTAssertEqual(page.items.map(\.id), ["b"])
            XCTAssertTrue(page.hasOlder)
        }
    }

    func testAPageStopsAtItsItemLimitButKeepsOneTurnWhole() {
        let conversation = RemoteConversation(turns: [Self.turn("a", items: 5), Self.turn("b", items: 300)], hasEarlier: true)
        var window = RemoteConversationWindow(limits: .init(maxTurns: 10, maxItems: 120))
        let page = window.open(conversation)
        XCTAssertEqual(page.items.count, 300)
        XCTAssertEqual(page.cursor, "t:b")
        guard case let .page(older) = window.older("t:b", in: conversation) else { return XCTFail() }
        XCTAssertEqual(older.items.count, 5)
        XCTAssertTrue(older.hasOlder)
        XCTAssertEqual(window.older("t:a", in: conversation), .needsProvider)
    }

    func testATurnTooLargeForAMessageSendsItsOldestWorkAsTheBasicDetail() throws {
        // A full-detail turn of 300 lines with 64 KB bodies each (base64 written out by commands), about 19 MiB.
        func turn(lines: Int) -> RemoteTurn {
            var prompt = RemoteItem(id: "i:prompt", turnId: "big", kind: .user)
            prompt.text = "Fix the art"
            var work: [RemoteItem] = (0..<lines).map { index in
                var line = RemoteItem(id: "i:line-\(index)", turnId: "big", kind: .activity)
                line.inWork = true
                line.title = "Ran echo"
                line.hasDetail = true
                var body = RemoteConversationBody()
                body.command = "echo '" + String(repeating: "A", count: 64_000) + "'"
                line.body = body
                return line
            }
            var answer = RemoteItem(id: "i:answer", turnId: "big", kind: .assistant)
            answer.role = "answer"
            answer.text = "Done"
            work.append(answer)
            return RemoteTurn(id: "big", items: [prompt, RemoteItem(id: "turn:big", turnId: "big", kind: .turn)] + work)
        }
        var window = RemoteConversationWindow()
        let page = window.open(RemoteConversation(turns: [turn(lines: 300)]))
        var response = RemoteResponse(re: "3")
        response.items = page.items
        let bytes = RemoteJSON.string(response).utf8.count
        XCTAssertLessThan(bytes, 3 * 1024 * 1024)
        // Every line is there, in order; the oldest without its body, which `itemDetail` reads, the newest whole.
        XCTAssertEqual(page.items.map(\.id), turn(lines: 300).items.map(\.id))
        XCTAssertNil(page.items[2].body)
        XCTAssertEqual(page.items[2].hasDetail, true)
        XCTAssertNotNil(page.items[301].body)
        XCTAssertEqual(page.items.last?.text, "Done")

        // Each update reads the same: no change sends the window again, and a new line sends the few it moves.
        XCTAssertEqual(window.update(RemoteConversation(turns: [turn(lines: 300)])), .unchanged)
        guard case let .changes(changes) = window.update(RemoteConversation(turns: [turn(lines: 301)])) else { return XCTFail() }
        XCTAssertLessThan(changes.count, 10)
        XCTAssertEqual(Self.strictlyApplying(changes, to: page.items), window.sent)

        // Lines too many even so leave out the oldest work, never what was sent or answered.
        var lines = RemoteConversationWindow(limits: .init(maxTurnBytes: 20_000))
        let kept = lines.open(RemoteConversation(turns: [turn(lines: 300)])).items
        XCTAssertLessThan(kept.reduce(0) { $0 + RemoteConversationWindow.estimatedBytes($1) }, 20_000)
        XCTAssertEqual(kept.prefix(2).map(\.id), ["i:prompt", "turn:big"])
        XCTAssertEqual(kept.suffix(2).map(\.id), ["i:line-299", "i:answer"])
    }

    func testUpdatesAreChangesThatReproduceTheConversation() throws {
        var turns = (1...4).map { Self.turn("t\($0)", items: 3) }
        var window = RemoteConversationWindow()
        var client = window.open(RemoteConversation(turns: turns)).items

        // Streaming: an item changes in place, a new one arrives, a request moves into the work.
        turns[3].items[1].text = "streamed further"
        var answer = RemoteItem(id: "i:t4-answer", turnId: "t4", kind: .assistant)
        answer.text = "Done"
        turns[3].items.append(answer)
        let moved = turns[3].items.remove(at: 2)
        turns[3].items.insert(moved, at: 0)
        turns.append(Self.turn("t5", items: 2))
        guard case let .changes(changes) = window.update(RemoteConversation(turns: turns)) else { return XCTFail() }
        client = Self.strictlyApplying(changes, to: client)
        XCTAssertEqual(client, turns.flatMap(\.items))
        XCTAssertTrue(changes.contains { $0.op == .upsert && $0.item?.id == "i:t4-1" && $0.after == "i:t4-0" })

        XCTAssertEqual(window.update(RemoteConversation(turns: turns)), .unchanged)

        // An item goes away.
        turns[1].items.remove(at: 1)
        guard case let .changes(removal) = window.update(RemoteConversation(turns: turns)) else { return XCTFail() }
        XCTAssertEqual(removal, [.remove("i:t2-1")])
        client = client.applying(removal)
        XCTAssertEqual(client, turns.flatMap(\.items))
    }

    func testAWindowWhoseStartIsGoneIsSentAgainWhole() {
        let turns = (1...3).map { Self.turn("t\($0)", items: 2) }
        var window = RemoteConversationWindow()
        _ = window.open(RemoteConversation(turns: turns))
        let reread = (1...3).map { Self.turn("r\($0)", items: 2) }
        guard case let .reset(page) = window.update(RemoteConversation(turns: reread)) else { return XCTFail() }
        XCTAssertEqual(page.items, reread.flatMap(\.items))
    }

    func testTheLongestRunInOrderStaysPut() {
        XCTAssertEqual(RemoteConversationWindow.longestIncreasingRun([3, 0, 1, 4, 2, 5]), [0, 1, 2, 5])
        XCTAssertEqual(RemoteConversationWindow.longestIncreasingRun([]), [])
        XCTAssertNil(RemoteConversationWindow.changes(from: [Self.item("a"), Self.item("a")], to: []))
    }

    // MARK: - Helpers

    static func turn(_ id: String, items count: Int) -> RemoteTurn {
        RemoteTurn(id: id, items: (0..<count).map { index in
            var item = RemoteItem(id: "i:\(id)-\(index)", turnId: id, kind: index == 0 ? .user : .activity)
            item.text = "\(id) item \(index)"
            return item
        })
    }

    static func item(_ id: String) -> RemoteItem { RemoteItem(id: id, turnId: "t", kind: .notice) }

    /// The changes applied as §5.3 says, failing when an `upsert` names an `after` the client does
    /// not hold: the server must never send one.
    static func strictlyApplying(_ changes: [RemoteChange], to items: [RemoteItem],
                                 file: StaticString = #filePath, line: UInt = #line) -> [RemoteItem] {
        var items = items
        for change in changes {
            // An item new to the client goes after one it holds once the changes before are applied.
            if change.op == .upsert, let item = change.item, !items.contains(where: { $0.id == item.id }),
               let after = change.after {
                XCTAssertTrue(items.contains { $0.id == after },
                              "after \(after) names an item the client does not hold", file: file, line: line)
            }
            items = items.applying([change])
        }
        return items
    }

    static let protocolDocument = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "docs/REMOTE_PROTOCOL.md")

    private func decode(_ json: String) throws -> RemoteRequestEnvelope {
        try RemoteRequestEnvelope.decode(Data(json.utf8)).get()
    }
}
