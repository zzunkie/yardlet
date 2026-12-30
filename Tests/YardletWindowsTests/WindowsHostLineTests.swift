import Foundation
import XCTest
@testable import YardletRemote

final class WindowsHostLineTests: XCTestCase {
    func testASlowReadDoesNotHoldUpAMessageAndAStop() async throws {
        let line = try await HostLine()
        let device = try await line.device()
        await line.bridge.gate.hold("rail A")
        await line.send(.taskRail(taskID: "A"), id: "rail", on: device)
        try await line.until { await line.bridge.gate.waiting == ["rail A"] }
        await line.send(.sendMessage(taskID: "A", text: "Run the tests"), id: "send", on: device)
        await line.send(.stopTurn(taskID: "A"), id: "stop", on: device)
        await line.send(.stopTurn(taskID: "B"), id: "other", on: device)
        for id in ["send", "stop", "other"] { try await line.answered(id, on: device) }
        XCTAssertFalse(device.answers.contains("rail"))
        let commands = await line.bridge.commands
        XCTAssertEqual(commands.filter { $0.hasSuffix("A") }, ["send A", "stop A"], "a Stop follows the message before it")

        await line.bridge.gate.release("rail A")
        try await line.answered("rail", on: device)
        XCTAssertEqual(device.answers.filter { $0 == "rail" }.count, 1)
    }

    func testCommandsOfOneTaskKeepTheirOrderAndDoNotHoldUpAnother() async throws {
        let line = try await HostLine()
        let device = try await line.device()
        await line.bridge.gate.hold("send A")
        await line.send(.sendMessage(taskID: "A", text: "Run the tests"), id: "send", on: device)
        await line.send(.stopTurn(taskID: "A"), id: "stop", on: device)
        await line.send(.stopTurn(taskID: "B"), id: "other", on: device)
        try await line.answered("other", on: device)
        XCTAssertEqual(device.answers.filter { ["send", "stop"].contains($0) }, [])
        await line.bridge.gate.release("send A")
        try await line.answered("stop", on: device)
        let commands = await line.bridge.commands
        XCTAssertEqual(commands, ["stop B", "send A", "stop A"])
        XCTAssertEqual(device.answers.filter { ["send", "stop"].contains($0) }, ["send", "stop"])
    }

    func testWhatStillWaitsIsDroppedWithTheConnectionAndWhatRunsIsWrittenDown() async throws {
        let line = try await HostLine()
        let device = try await line.device()
        await line.bridge.gate.hold("send A")
        await line.send(.sendMessage(taskID: "A", text: "Run the tests"), id: "send", on: device)
        await line.send(.stopTurn(taskID: "A"), id: "stop", on: device)
        try await line.until { await line.bridge.gate.waiting == ["send A"] }
        try await line.beside(2, on: device)
        await line.server.closed(device.id)
        await line.bridge.gate.release("send A")
        try await line.until { line.audit.entries().contains { $0.type == "sendMessage" } }
        let owner = await line.devices.all().first?.id
        XCTAssertEqual(line.audit.entries().first { $0.type == "sendMessage" }?.device, owner)
        try await Task.sleep(for: .milliseconds(100))
        let commands = await line.bridge.commands
        XCTAssertEqual(commands, ["send A"])
    }

    func testAPermissionTakenAwayWhileARequestWaitsRefusesIt() async throws {
        let line = try await HostLine()
        let device = try await line.device()
        let devices = await line.devices.all()
        let owner = try XCTUnwrap(devices.first?.id)
        try await line.server.setPermission(.fileWrites, allowed: true, for: owner)
        await line.bridge.gate.hold("write one")
        await line.send(line.write("one"), id: "one", on: device)
        await line.send(line.write("two"), id: "two", on: device)
        try await line.until { await line.bridge.gate.waiting == ["write one"] }
        try await line.beside(2, on: device)
        try await line.server.setPermission(.fileWrites, allowed: false, for: owner)
        await line.bridge.gate.release("write one")
        let refused = try await line.answered("two", on: device)
        XCTAssertEqual(refused.error?.code, .notAllowed)
        let commands = await line.bridge.commands
        XCTAssertEqual(commands, ["write one"])
        try await line.beside(0, on: device)
    }

    func testAMessageFollowsTheFileSavedBeforeItButAStopDoesNot() async throws {
        let line = try await HostLine()
        let device = try await line.device()
        let devices = await line.devices.all()
        try await line.server.setPermission(.fileWrites, allowed: true, for: try XCTUnwrap(devices.first?.id))
        await line.bridge.gate.hold("write one")
        await line.send(line.write("one"), id: "one", on: device)
        try await line.until { await line.bridge.gate.waiting == ["write one"] }
        await line.send(.stopTurn(taskID: "A"), id: "stop", on: device)
        try await line.answered("stop", on: device)
        await line.send(.sendMessage(taskID: "A", text: "Look at my change"), id: "send", on: device)
        await line.send(.sendMessage(taskID: "B", text: "Go on"), id: "other", on: device)
        try await line.answered("other", on: device)
        await line.bridge.gate.release("write one")
        try await line.answered("send", on: device)
        let commands = await line.bridge.commands
        XCTAssertEqual(commands, ["stop A", "send B", "write one", "send A"])
        try await line.beside(0, on: device)
    }

    func testAForkComesBeforeWhatIsSentToItsTaskAfterIt() async throws {
        let line = try await HostLine()
        let device = try await line.device()
        await line.bridge.gate.hold("fork A")
        await line.send(.forkTask(taskID: "A", turnID: nil), id: "fork", on: device)
        await line.send(.sendMessage(taskID: "A", text: "Run the tests"), id: "send", on: device)
        await line.send(.sendMessage(taskID: "B", text: "Run the tests"), id: "other", on: device)
        try await line.answered("other", on: device)
        await line.bridge.gate.release("fork A")
        try await line.answered("send", on: device)
        let commands = await line.bridge.commands
        XCTAssertEqual(commands, ["send B", "fork A", "send A"])
    }

    func testAStopOvertakesWhatStartsNoTurnAndWhatComesAfterItStillWaits() async throws {
        let line = try await HostLine()
        let device = try await line.device()
        await line.bridge.gate.hold("fork A")
        await line.send(.forkTask(taskID: "A", turnID: nil), id: "fork", on: device)
        try await line.until { await line.bridge.gate.waiting == ["fork A"] }
        await line.send(.stopTurn(taskID: "A"), id: "stop", on: device)
        await line.send(.stopTurn(taskID: "A"), id: "again", on: device)
        await line.send(.cancelAccountMove(taskID: "A"), id: "cancel", on: device)
        await line.send(.sendMessage(taskID: "A", text: "Run the tests"), id: "send", on: device)
        for id in ["stop", "again", "cancel"] { try await line.answered(id, on: device) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(device.answers.contains("send"))
        await line.send(.stopTurn(taskID: "A"), id: "last", on: device)
        await line.bridge.gate.release("fork A")
        try await line.answered("last", on: device)
        let commands = await line.bridge.commands
        XCTAssertEqual(commands.filter { $0 != "other" }, ["stop A", "stop A", "fork A", "send A", "stop A"])
        try await line.beside(0, on: device)
        let lanes = await line.server.connections[device.id]?.lanes.count
        XCTAssertEqual(lanes, 0)
    }

    func testAStopFollowsWhatCanStartATurnAndACancelledMoveItsChoice() {
        let starts: [RemoteRequest] = [
            .sendMessage(taskID: "A", text: "x"), .editMessage(taskID: "A", turnID: "t", text: "x"),
            .continueWithAccount(taskID: "A", accountID: "x"), .composerAction(taskID: "A", action: "resume", itemID: nil, value: nil),
            .runComposerCommand(taskID: "A", command: "compact", arguments: nil)
        ]
        for request in starts { XCTAssertTrue(request.begins.contains(.turns("A")), request.type) }
        let others: [RemoteRequest] = [
            .setTaskSetting(taskID: "A", setting: "model", value: "x"), .forkTask(taskID: "A", turnID: nil),
            .runComposerCommand(taskID: "A", command: "clear", arguments: nil), .archiveTask(taskID: "A"),
            .taskAction(taskID: "A", action: .init(.chooseAccount, value: "x")), .stopTurn(taskID: "A")
        ]
        for request in others { XCTAssertFalse(request.begins.contains(.turns("A")), request.type) }
        XCTAssertEqual(RemoteRequest.stopTurn(taskID: "A").follows, [.turns("A")])
        XCTAssertEqual(RemoteRequest.subtask(taskID: "A", activityID: "x", stop: true).follows, [])
        XCTAssertEqual(RemoteRequest.cancelAccountMove(taskID: "A").follows, [.accountMoves("A")])
        XCTAssertEqual(RemoteRequest.taskAction(taskID: "A", action: .init(.chooseAccount, value: "x")).begins,
                       [.accountMoves("A")])
    }

    func testANewTaskThatHangsDoesNotHoldUpTheNextOne() async throws {
        let line = try await HostLine()
        let device = try await line.device()
        func start(_ text: String, _ message: String?) -> RemoteRequest {
            .createTask(RemoteTaskStart(projectID: "P", text: text, clientMessageID: message))
        }
        await line.bridge.gate.hold("new one")
        await line.send(start("one", "1"), id: "one", on: device)
        try await line.until { await line.bridge.gate.waiting == ["new one"] }
        await line.send(start("one", "1"), id: "resent", on: device)
        await line.send(start("two", "2"), id: "two", on: device)
        let second = try await line.answered("two", on: device)
        XCTAssertEqual(second.taskId, "two")
        XCTAssertFalse(device.answers.contains("one"))
        await line.bridge.gate.release("new one")
        for id in ["one", "resent"] {
            let answer = try await line.answered(id, on: device)
            XCTAssertEqual(answer.taskId, "one")
        }
        let commands = await line.bridge.commands
        XCTAssertEqual(commands.filter { $0 == "new two" }, ["new two"])
        XCTAssertEqual(start("one", nil).lane, start("two", nil).lane, "an older device names no message")
    }

    func testAChangedSettingIsNotOvertakenByWhatComesNext() async throws {
        let line = try await HostLine()
        let device = try await line.device()
        let devices = await line.devices.all()
        try await line.server.setPermission(.settings, allowed: true, for: try XCTUnwrap(devices.first?.id))
        await line.bridge.gate.hold("accounts")
        await line.bridge.gate.hold("setting one")
        await line.send(.hostAccounts(refreshHarnesses: ["codex"]), id: "accounts", on: device)
        try await line.until { await line.bridge.gate.waiting == ["accounts"] }
        await line.send(.setHostSetting(setting: "one", value: "on"), id: "one", on: device)
        await line.send(.sendMessage(taskID: "A", text: "Run the tests"), id: "send", on: device)
        try await line.until { await line.bridge.gate.waiting == ["accounts", "setting one"] }
        await line.bridge.gate.release("setting one")
        try await line.answered("send", on: device)
        let commands = await line.bridge.commands
        XCTAssertEqual(commands, ["setting one", "send A"])
        XCTAssertFalse(device.answers.contains("accounts"))
        await line.bridge.gate.release("accounts")
        try await line.answered("accounts", on: device)
    }

    func testBigRequestsThatRunDoNotCloseTheConnection() async throws {
        let line = try await HostLine()
        let device = try await line.device()
        let devices = await line.devices.all()
        try await line.server.setPermission(.fileWrites, allowed: true, for: try XCTUnwrap(devices.first?.id))
        let names = ["one", "two", "three", "four", "five"]
        for name in names { await line.bridge.gate.hold("write \(name)") }
        for (index, name) in names.enumerated() {
            await line.send(line.write(name, task: name, bytes: 3_000_000), id: name, on: device)
            try await line.until { await line.bridge.gate.waiting.count == index + 1 }
        }
        let beside = await line.server.connections[device.id]
        XCTAssertEqual(beside?.requestsBeside, 4, "the fifth waits in line")
        XCTAssertLessThanOrEqual(beside?.bytesBeside ?? .max, RemoteProtocol.maxQueuedBytes)
        await line.send(line.write("last", task: "last", bytes: 3_000_000), id: "last", on: device)
        for name in names { await line.bridge.gate.release("write \(name)") }
        for name in names + ["last"] { try await line.answered(name, on: device) }
        XCTAssertNil(device.closed)
        try await line.beside(0, on: device)
        let after = await line.server.connections[device.id]
        XCTAssertEqual(after?.bytesBeside, 0)
        XCTAssertEqual(after?.queuedBytes, 0)
        XCTAssertEqual(after?.lanes.count, 0)
    }

    func testMoreThanTheMostWaitInsteadOfClosingTheConnection() async throws {
        let line = try await HostLine()
        let device = try await line.device()
        let most = RemoteServer.maxRequestsBeside
        for index in 0..<most { await line.bridge.gate.hold("rail \(index)") }
        for index in 0..<most {
            if index == 20 { try await Task.sleep(for: .milliseconds(1_600)) }
            await line.send(.taskRail(taskID: "\(index)"), id: "rail\(index)", on: device)
        }
        try await line.until { await line.bridge.gate.waiting.count == most }
        await line.bridge.gate.hold("rail last")
        await line.send(.taskRail(taskID: "last"), id: "last", on: device)
        await line.send(.stopTurn(taskID: "A"), id: "stop", on: device)
        try await line.until { await line.bridge.gate.waiting.count == most + 1 }
        XCTAssertFalse(device.answers.contains("stop"))
        await line.bridge.gate.release("rail last")
        try await line.answered("stop", on: device)
        for index in 0..<most { await line.bridge.gate.release("rail \(index)") }
        for index in 0..<most { try await line.answered("rail\(index)", on: device) }
        XCTAssertNil(device.closed)
        await line.send(.taskRail(taskID: "again"), id: "again", on: device)
        try await line.answered("again", on: device)
    }

    func testATerminalsOutputIsTakenWhileTheLineIsHeld() async throws {
        let line = try await HostLine()
        let device = try await line.device()
        let devices = await line.devices.all()
        try await line.server.setPermission(.terminal, allowed: true, for: try XCTUnwrap(devices.first?.id))
        await line.send(.openTerminal(taskID: "A"), id: "open", on: device)
        let opened = try await line.answered("open", on: device)
        let terminalID = try XCTUnwrap(opened.terminalId)
        await line.bridge.gate.hold("tabs A")
        await line.send(.watchTab(taskID: "A", tabID: nil, maxWidth: nil, maxHeight: nil), id: "watch", on: device)
        try await line.until { await line.bridge.gate.waiting == ["tabs A"] }
        await line.bridge.type("one", into: terminalID)
        await line.bridge.type("two", into: terminalID)
        for (number, text) in [(1, "one"), (2, "two")] {
            let output = try await line.output(number, on: device)
            XCTAssertEqual(output.data, Data(text.utf8))
            await line.send(.terminalOutputAck(taskID: "A", terminalID: terminalID, sequence: number), id: "ack\(number)", on: device)
            try await line.answered("ack\(number)", on: device)
        }
        XCTAssertFalse(device.answers.contains("watch"))
        await line.bridge.gate.release("tabs A")
        try await line.answered("watch", on: device)
    }

    func testAPageThatMovedIsPicturedAgainSoonAndABrokenOneAsSeldomAsBefore() {
        var flow = RemoteServerTabs.Flow(interval: 0.04, nextCaptureAt: Date())
        func wait(_ code: RemoteErrorCode, took: TimeInterval = 0) -> TimeInterval {
            flow.waitAfterFailure(code, took: took, first: 0.1, longest: 2)
        }
        XCTAssertEqual((0..<7).map { _ in wait(.unavailable) }, [0.1, 0.2, 0.4, 0.8, 1.6, 2, 2])
        flow.failures = 0
        XCTAssertEqual(wait(.notAllowed), 2)
        XCTAssertEqual(wait(.unavailable, took: 5), 2)
        XCTAssertEqual(wait(.unavailable, took: 0.3), 0.3)
    }

    func testAPageWithoutAChangeIsLookedAtAsOftenAsItsPictureIsCheap() {
        func waits(took: TimeInterval) -> [TimeInterval] {
            var flow = RemoteServerTabs.Flow(interval: 0.0625, nextCaptureAt: Date())
            return (0..<7).map { _ in
                flow.interval = flow.waitAfterNoChange(took: took, still: 0.5, longest: 2)
                return flow.interval
            }
        }
        XCTAssertEqual(waits(took: 0.02), [0.125, 0.25, 0.5, 0.5, 0.5, 0.5, 0.5])
        XCTAssertEqual(waits(took: 0.25), [0.125, 0.25, 0.5, 1, 1.25, 1.25, 1.25])
        XCTAssertEqual(waits(took: 1), [0.125, 0.25, 0.5, 1, 2, 2, 2])
    }

    func testASlowPushServiceHoldsUpNothingAndGetsEveryPushInOrder() async throws {
        let line = try await HostLine()
        let away = try await line.device()
        await line.send(.registerPush(provider: "fcm", token: "away"), id: "push", on: away)
        try await line.answered("push", on: away)
        let gate = line.bridge.gate
        let sent = SentPushes()
        await line.server.setPushSender { request in
            let number = await sent.add(request)
            await gate.pass("push \(number)")
            return .sent
        }
        await line.server.closed(away.id)
        let device = try await line.device(named: "Other")
        await line.send(.snapshot, id: "first", on: device)
        try await line.answered("first", on: device)
        await gate.hold("push 1")
        await line.bridge.wait(for: "r1")
        try await line.until { await gate.waiting == ["push 1"] }
        await line.bridge.wait(for: "r2")
        await line.send(.snapshot, id: "second", on: device)
        try await line.answered("second", on: device)
        let before = await sent.count
        XCTAssertEqual(before, 1)
        await line.bridge.ask(named: "Another")
        await line.send(.snapshot, id: "third", on: device)
        try await line.answered("third", on: device)
        await gate.release("push 1")
        try await line.until { await sent.count == 3 }
        let tasks = await sent.collapses
        XCTAssertEqual(tasks, ["A", "A", "Another"].map { RemotePushSeal.collapseKey(taskID: $0) })
    }

    func testAPushThatWaitsIsDroppedOnceItsRequestIsAnswered() async throws {
        let line = try await HostLine()
        let away = try await line.device()
        await line.send(.registerPush(provider: "fcm", token: "away"), id: "push", on: away)
        try await line.answered("push", on: away)
        let gate = line.bridge.gate
        let sent = SentPushes()
        await line.server.setPushSender { request in
            let number = await sent.add(request)
            await gate.pass("push \(number)")
            return .sent
        }
        await line.server.closed(away.id)
        let device = try await line.device(named: "Other")
        await line.send(.snapshot, id: "first", on: device)
        try await line.answered("first", on: device)
        await gate.hold("push 1")
        await line.bridge.ask(named: "Another")
        try await line.until { await gate.waiting == ["push 1"] }
        await line.bridge.wait(for: "r1")
        try await line.until { await line.server.waitingPushes.map(\.payload.state) == [.waiting] }
        await line.bridge.answered()
        try await line.until { await line.server.waitingPushes.map(\.payload.state) == [.active] }
        await gate.release("push 1")
        try await line.until { await sent.count == 2 }
    }

    func testEveryRequestThatCanTakeLongHasALane() {
        let slow: [RemoteRequest] = [
            .taskRail(taskID: "A"), .readFile(taskID: "A", path: "a", offset: 0), .workspaceFiles(taskID: "A"),
            .projectWorkspaceFiles(projectID: "P"), .taskOutputs(taskID: "A"), .newTaskOptions(projectID: nil, harness: nil),
            .composerCommands(taskID: "A"), .archiveTask(taskID: "A"), .projectAction(projectID: "P", pinned: nil, archive: true),
            .railAction(taskID: "A", action: "stop"), .forkTask(taskID: "A", turnID: nil),
            .usageReset(taskID: "A"), .limitAccounts(taskID: "A"), .hostAccounts(), .loadOlder(taskID: "A", cursor: "t:1"),
            .taskSettings(taskID: "A", prepare: true), .setTaskSetting(taskID: "A", setting: "model", value: "x")
        ]
        for request in slow { XCTAssertNotNil(request.lane, request.type) }
        let atOnce: [RemoteRequest] = [
            .ping, .snapshot, .subscribeTask(taskID: "A"), .unsubscribeTask(taskID: "A"), .markRead(taskID: "A"),
            .presence(active: true), .composerState(taskID: "A"), .unwatchTab(taskID: "A"), .hostSettings(),
            .setHostSetting(setting: "x", value: "y"), .hostCLIUpdate(action: "check"),
            .setHostConnector(id: "x", enabled: false)
        ]
        for request in atOnce { XCTAssertNil(request.lane, request.type) }
        XCTAssertNotEqual(RemoteRequest.stopTurn(taskID: "A").lane, RemoteRequest.stopTurn(taskID: "B").lane)
        XCTAssertEqual(RemoteRequest.sendMessage(taskID: "A", text: "x").lane, RemoteRequest.stopTurn(taskID: "A").lane)
        XCTAssertEqual(RemoteRequest.setTaskSetting(taskID: "A", setting: "model", value: "x").lane,
                       RemoteRequest.sendMessage(taskID: "A", text: "x").lane)
    }
}

struct HostLine {
    let bridge = LineBridge()
    let devices = RemoteDeviceStore(fileURL: nil)
    let folder = FileManager.default.temporaryDirectory.appending(path: "host-line-\(UUID().uuidString)")
    let audit: RemoteAuditLog
    let server: RemoteServer

    init(configure: (inout RemoteServer.Configuration) -> Void = { _ in }) async throws {
        audit = RemoteAuditLog(fileURL: folder.appending(path: "audit.log"))
        var configuration = RemoteServer.Configuration(server: RemoteServerInfo(name: "Test PC", appVersion: "test"))
        configuration.tasksInterval = .milliseconds(10)
        configuration.sweepInterval = .seconds(3600)
        configuration.uploadDirectory = folder.appending(path: "uploads")
        configure(&configuration)
        server = RemoteServer(configuration: configuration, bridge: bridge, devices: devices, audit: audit)
        await server.start()
    }

    func device(named name: String = "Laptop", allowing permission: RemoteDevicePermission? = nil) async throws -> LineChannel {
        let key = Data(RemoteRandom.bytes(32)), channel = LineChannel()
        let device = await devices.addSecure(name: name, publicKey: key, platform: nil)
        guard case let .accepted(id, _) = await server.acceptHandshake(RemoteHandshakeHello(name: name), publicKey: key,
                                                                      channel: channel, path: .local) else {
            throw LineFailure(what: "The handshake was refused")
        }
        channel.id = id
        await send(.ping, id: "proof", on: channel)
        try await answered("proof", on: channel)
        if let permission { try await server.setPermission(permission, allowed: true, for: device.id) }
        return channel
    }

    func write(_ path: String, task: String = "A", bytes: Int = 1) -> RemoteRequest {
        .writeFile(taskID: task, path: path, data: Data(repeating: 7, count: bytes), sha256: String(repeating: "a", count: 64))
    }

    func beside(_ count: Int, on channel: LineChannel) async throws {
        try await until { await server.connections[channel.id]?.requestsBeside == count }
    }

    func send(_ request: RemoteRequest, id: String, on channel: LineChannel) async {
        await server.receive(RemoteRequestEnvelope(id: id, request: request).encoded(), on: channel.id)
    }

    @discardableResult
    func answered(_ id: String, on channel: LineChannel) async throws -> RemoteResponse {
        try await until { channel.answers.contains(id) }
        return try XCTUnwrap(channel.decoded(RemoteResponse.self).first { $0.re == id })
    }

    func event(_ name: RemoteEvent.Name, after seq: Int = 0, on channel: LineChannel) async throws -> RemoteEvent {
        func found() -> RemoteEvent? {
            channel.decoded(RemoteEvent.self).first { $0.event == name && ($0.seq ?? 0) > seq }
        }
        try await until { found() != nil }
        return try XCTUnwrap(found())
    }

    func output(_ sequence: Int, on channel: LineChannel) async throws -> RemoteEvent {
        func found() -> RemoteEvent? {
            channel.decoded(RemoteEvent.self).first { $0.event == .terminalOutput && $0.sequence == sequence }
        }
        try await until { found() != nil }
        return try XCTUnwrap(found())
    }

    func until(_ holds: () async -> Bool, line: UInt = #line) async throws {
        let end = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < end {
            if await holds() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw LineFailure(what: "Waited in vain, line \(line)")
    }
}

struct LineFailure: Error { var what: String }

final class LineChannel: RemoteChannel, @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    private var code: RemoteCloseCode?
    var id = UUID()

    func send(_ text: String) { lock.withLock { texts.append(text) } }
    func close(_ code: RemoteCloseCode) { lock.withLock { if self.code == nil { self.code = code } } }
    var closed: RemoteCloseCode? { lock.withLock { code } }
    var answers: [String] { decoded(RemoteResponse.self).map(\.re) }

    func decoded<Value: Decodable>(_ type: Value.Type) -> [Value] {
        lock.withLock { texts }.compactMap { try? JSONDecoder().decode(Value.self, from: Data($0.utf8)) }
    }
}

private actor SentPushes {
    private(set) var collapses: [String] = []
    var count: Int { collapses.count }
    func add(_ request: RemotePushRequest) -> Int { collapses.append(request.collapse); return count }
}

actor LineGate {
    private var held: Set<String> = []
    private var waiters: [(name: String, continuation: CheckedContinuation<Void, Never>)] = []
    var waiting: [String] { waiters.map(\.name) }
    func hold(_ name: String) { held.insert(name) }
    func pass(_ name: String) async {
        guard held.contains(name) else { return }
        await withCheckedContinuation { waiters.append((name, $0)) }
    }
    func release(_ name: String) {
        held.remove(name)
        for waiter in waiters where waiter.name == name { waiter.continuation.resume() }
        waiters.removeAll { $0.name == name }
    }
}

actor LineBridge: RemoteBridge {
    nonisolated let gate = LineGate()
    private(set) var commands: [String] = []
    private var handler: (@Sendable (RemoteBridgeChange) -> Void)?
    private var outputs: [String: @Sendable (RemoteTerminalUpdate) async -> Void] = [:]
    private var current = RemoteSnapshot(
        projects: [RemoteProject(id: "P", name: "Yardlet", kind: .project)],
        tasks: ["A", "Another"].map {
            RemoteTask(id: $0, title: "Approve the migration", harness: "claude-code", harnessName: "Claude Code",
                       projectId: "P", attention: .active, indicator: .running, running: true, lastActivityAt: 2)
        },
        newTask: RemoteNewTask(harness: "codex", harnessName: "Codex"))

    private(set) var mailed: [[String]] = []
    func mail(action: String, data: Data?, files: [RemoteFile]) -> Result<Data, RemoteError> {
        mailed.append(files.map { (try? String(contentsOf: $0.url, encoding: .utf8)) ?? "gone" })
        return .success(Data("{}".utf8))
    }

    func setChangeHandler(_ handler: @escaping @Sendable (RemoteBridgeChange) -> Void) { self.handler = handler }
    func snapshot() -> RemoteSnapshot { current }
    private var conversations: [String: RemoteConversation] = [:]
    private(set) var reads = 0
    func conversation(of taskID: String) -> RemoteConversation? { conversations[taskID] }
    func conversation(of taskID: String, detail: RemoteConversationDetail) -> RemoteConversation? {
        reads += 1
        return conversations[taskID]
    }
    private var cuts = false
    private(set) var leftOut = 0
    func cutsOlder() { cuts = true }

    func conversation(of taskID: String, detail: RemoteConversationDetail, reach: RemoteConversationReach) -> RemoteConversation? {
        guard let whole = conversation(of: taskID, detail: detail), cuts else { return conversations[taskID] }
        for start in whole.turns.indices.reversed() where start > 0 {
            let cut = RemoteConversation(turns: Array(whole.turns[start...]), hasEarlier: whole.hasEarlier, leavesOutOlder: true)
            guard reach.isHeld(by: cut) else { continue }
            leftOut += 1
            return cut
        }
        return whole
    }

    func say(_ items: [RemoteItem], in taskID: String) {
        var turns: [RemoteTurn] = []
        for item in items {
            if turns.last?.id == item.turnId { turns[turns.count - 1].items.append(item) } else {
                turns.append(RemoteTurn(id: item.turnId, items: [item]))
            }
        }
        conversations[taskID] = RemoteConversation(turns: turns)
        handler?(.conversation(taskID))
    }

    func say(each states: [[RemoteItem]], in taskID: String) {
        for items in states { say(items, in: taskID) }
    }

    func rename(to title: String) {
        current.tasks[0].title = title
        handler?(.tasks)
    }
    func prepareConversation(of taskID: String) {}
    func loadEarlierConversation(of taskID: String) {}
    func setWatchedTasks(_ taskIDs: Set<String>) {}
    func createTask(_ start: RemoteTaskStart) async -> Result<String, RemoteError> {
        await gate.pass("new \(start.text)")
        commands.append("new \(start.text)")
        if !current.tasks.contains(where: { $0.id == start.text }) {
            current.tasks.append(RemoteTask(id: start.text, title: start.text, harness: "codex", harnessName: "Codex",
                                            projectId: "P", attention: .active, indicator: .running, running: true,
                                            lastActivityAt: 3))
        }
        return .success(start.text)
    }
    func itemDetail(taskID: String, itemID: String) -> Result<RemoteItemDetail, RemoteError> { .failure(RemoteError(.notFound)) }

    func wait(for request: String) {
        current.tasks[0].attention = .waiting
        current.tasks[0].pendingRequest = .approval
        current.tasks[0].lastActivityAt += 1
        current.newestRequestIDs["A"] = request
        handler?(.tasks)
    }

    func ask(named task: String) {
        guard let place = current.tasks.firstIndex(where: { $0.id == task }) else { return }
        current.tasks[place].attention = .waiting
        current.tasks[place].pendingRequest = .approval
        current.tasks[place].lastActivityAt += 1
        current.newestRequestIDs[task] = "request of \(task)"
        handler?(.tasks)
    }

    func answered() {
        current.tasks[0].attention = .active
        current.tasks[0].pendingRequest = nil
        current.tasks[0].lastActivityAt += 1
        current.newestRequestIDs["A"] = nil
        handler?(.tasks)
    }

    func writeFile(taskID: String, path: String, data: Data, sha256: String, permit: RemoteFileWritePermit) async -> RemoteError? {
        await gate.pass("write \(path)")
        commands.append("write \(path)")
        return nil
    }

    func forkTask(taskID: String, turnID: String?) async -> Result<String, RemoteError> {
        await gate.pass("fork \(taskID)")
        commands.append("fork \(taskID)")
        return .success("fork")
    }

    func hostAccounts(refreshHarnesses: [String]) async -> Result<RemoteAccountsState, RemoteError> {
        await gate.pass("accounts")
        return .failure(RemoteError(.unavailable))
    }

    func perform(_ command: RemoteCommand) async -> RemoteError? {
        let name = switch command {
        case let .sendMessage(id, _, _, _, _): "send \(id)"
        case let .stopTurn(id): "stop \(id)"
        default: "other"
        }
        await gate.pass(name)
        commands.append(name)
        return nil
    }

    func setHostSetting(setting: String, value: String, confirmed: Bool) async -> Result<RemoteHostSettings, RemoteError> {
        await gate.pass("setting \(setting)")
        commands.append("setting \(setting)")
        return .failure(RemoteError(.unavailable))
    }

    func taskRail(taskID: String) async -> Result<RemoteRailFacts, RemoteError> {
        await gate.pass("rail \(taskID)")
        return .success(RemoteRailFacts())
    }

    func browserTabs(taskID: String) async -> Result<[RemoteBrowserTab], RemoteError> {
        await gate.pass("tabs \(taskID)")
        return .success([])
    }

    func openTerminal(taskID: String, terminalID: String, columns: Int, rows: Int, permit: RemoteTerminalPermit,
                      output: @escaping @Sendable (RemoteTerminalUpdate) async -> Void) -> RemoteError? {
        outputs[terminalID] = output
        return nil
    }

    func type(_ text: String, into terminalID: String) async { await outputs[terminalID]?(.output(Data(text.utf8))) }
}
