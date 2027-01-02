import Foundation
import XCTest
@testable import YardletRemote
import YardletRemoteFixtureSupport

final class RemoteServerTests: XCTestCase {
    func testRailFactsAreAdvertisedAuditedAndWatchedOnlyByTheirReader() async throws {
        let harness = try await ServerHarness()
        var snapshot = FakeBridge.snapshot
        snapshot.taskRail = true
        await harness.bridge.setSnapshot(snapshot)
        await harness.bridge.setConversation(RemoteConversation(turns: []), for: "A")
        let desktop = try await harness.authenticatedPhone()
        let phone = try await harness.authenticatedPhone()
        func request(_ id: String, _ value: RemoteRequest, on channel: TestChannel) async throws -> RemoteResponse {
            await harness.server.receive(RemoteRequestEnvelope(id: id, request: value).encoded(), on: try XCTUnwrap(channel.id))
            return try await channel.response(id)
        }
        let advertised = try await request("snapshot", .snapshot, on: desktop)
        XCTAssertEqual(advertised.taskRail, true)
        _ = try await request("sub", .subscribeTask(taskID: "A"), on: desktop)
        _ = try await request("sub", .subscribeTask(taskID: "A"), on: phone)
        let facts = try await request("rail", .taskRail(taskID: "A"), on: desktop)
        XCTAssertEqual(facts.rail?.accountName, "Display name only")
        let watched = await harness.bridge.watchedRails
        XCTAssertEqual(watched, ["A"])
        await harness.bridge.signal(.taskRail("A"))
        _ = try await desktop.event(.taskRailChanged)
        XCTAssertTrue(phone.events(.taskRailChanged).isEmpty)
        let released = try await request("release", .taskRail(taskID: "A", watching: false), on: desktop)
        XCTAssertTrue(released.ok)
        XCTAssertNil(released.rail)
        let after = await harness.bridge.watchedRails
        XCTAssertTrue(after.isEmpty)
        let conversations = await harness.bridge.watchedTasks
        XCTAssertEqual(conversations, ["A"], "Releasing a rail must preserve the conversation")
        let audit = harness.audit.entries().filter { $0.type == "taskRail" }
        XCTAssertEqual(audit.map(\.task), ["A", "A"])
        XCTAssertFalse(try String(contentsOf: harness.auditURL, encoding: .utf8).contains("Display name only"))
    }


    func testNextStepCommandsAreAuditedWithoutTheirAnswers() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        let request = RemoteRequest.nextStep(taskID: "A", turnID: "turn", action: .answer, text: "private answer")
        XCTAssertNil(request.requiredPermission)
        await harness.server.receive(RemoteRequestEnvelope(id: "next", request: request).encoded(),
                                     on: try XCTUnwrap(phone.id))
        let response = try await phone.response("next")
        XCTAssertTrue(response.ok)
        let commands = await harness.bridge.commands
        guard case let .nextStep(taskID, turnID, action, text)? = commands.last else { return XCTFail("Missing next step") }
        XCTAssertEqual(taskID, "A")
        XCTAssertEqual(turnID, "turn")
        XCTAssertEqual(action, .answer)
        XCTAssertEqual(text, "private answer")
        let entry = try XCTUnwrap(harness.audit.entries().last)
        XCTAssertEqual(entry.type, "nextStep")
        XCTAssertEqual(entry.task, "A")
        XCTAssertFalse(try String(contentsOf: harness.auditURL, encoding: .utf8).contains("private answer"))
        await harness.server.receive(RemoteRequestEnvelope(id: "reset-read", request: .usageReset(taskID: "A")).encoded(),
                                     on: try XCTUnwrap(phone.id))
        _ = try await phone.response("reset-read")
        XCTAssertEqual(harness.audit.entries().last?.type, "usageReset")
        XCTAssertEqual(harness.audit.entries().last?.task, "A")
        await harness.server.shutdown(reason: "test")
    }

    func testTaskActionsRoundTripWithoutNewDevicePermissions() throws {
        let requests: [RemoteRequest] = [
            .taskAction(taskID: "task", action: .init(.rename, value: "Private title")),
            .taskAction(taskID: "task", action: .init(.delete, confirmed: true)),
            .taskAction(taskID: "task", action: .init(.nest)),
            .taskAction(taskID: "task", action: .init(.move, value: "project")),
            .taskAccounts(taskID: "task"), .archivedTasks(cursor: "cursor"),
            .projectAction(projectID: "project", pinned: true, archive: false),
            .projectAction(projectID: "project", pinned: nil, archive: true)
        ]
        for request in requests {
            let envelope = RemoteRequestEnvelope(id: "test", request: request)
            guard case let .success(decoded) = RemoteRequestEnvelope.decode(envelope.encoded()) else {
                return XCTFail("Could not decode \(request.type)")
            }
            XCTAssertEqual(decoded, envelope)
            XCTAssertNil(request.requiredPermission)
            XCTAssertFalse(request.type.contains("Private title"))
        }
        let old = try JSONDecoder().decode(RemoteResponse.self, from: Data(#"{"re":"old","ok":true}"#.utf8))
        XCTAssertNil(old.taskActions)
        let future = try JSONDecoder().decode(RemoteAccount.self, from: Data(
            #"{"id":"account","name":"Work","usage":[],"state":"new-host-state","available":true}"#.utf8))
        XCTAssertEqual(future.state, .unavailable)
        let legacy = try JSONDecoder().decode(RemoteAccount.self, from: Data(
            #"{"id":"account","name":"Work","usage":[]}"#.utf8))
        XCTAssertNil(legacy.state)
        XCTAssertNil(legacy.checkedAt)
        var timed = legacy
        timed.checkedAt = 2_000_000_000_000
        XCTAssertEqual(try JSONDecoder().decode(RemoteAccount.self, from: RemoteJSON.encoder.encode(timed)), timed)
    }

    func testTerminalOwnershipFlowAndPermissionRevocation() async throws {
        let harness = try await ServerHarness()
        let key = Data(RemoteRandom.bytes(32))
        let phone = try await harness.authenticatedPhone(key: key)
        let other = try await harness.authenticatedPhone(key: key)
        let devices = await harness.devices.all()
        let device = try XCTUnwrap(devices.first)
        func request(_ id: String, _ request: RemoteRequest, on channel: TestChannel) async throws -> RemoteResponse {
            await harness.server.receive(RemoteRequestEnvelope(id: id, request: request).encoded(), on: try XCTUnwrap(channel.id))
            return try await channel.response(id)
        }
        let denied = try await request("denied", .openTerminal(taskID: "A"), on: phone)
        XCTAssertEqual(denied.error?.code, .notAllowed)
        try await harness.server.setPermission(.terminal, allowed: true, for: device.id)
        let opened = try await request("open", .openTerminal(taskID: "A"), on: phone)
        let terminal = try XCTUnwrap(opened.terminalId)
        let first = try await phone.event(.terminalOutput)
        XCTAssertEqual(first.data, Data("ready".utf8))
        let stolen = try await request("stolen", .terminalInput(taskID: "A", terminalID: terminal, data: Data("secret".utf8)), on: other)
        XCTAssertEqual(stolen.error?.code, .notAllowed, "Another connection of the same device cannot write")
        let input = try await request("input", .terminalInput(taskID: "A", terminalID: terminal, data: Data("private command".utf8)), on: phone)
        XCTAssertTrue(input.ok)
        let status = try await request("status", .terminalStatus(taskID: "A", terminalID: terminal), on: phone)
        XCTAssertEqual(status.isAtPrompt, true)
        XCTAssertEqual(status.isRunningProgram, false)
        let foreignStatus = try await request("foreign-status", .terminalStatus(taskID: "A", terminalID: terminal), on: other)
        XCTAssertEqual(foreignStatus.error?.code, .notAllowed)
        _ = try await request("ack", .terminalOutputAck(taskID: "A", terminalID: terminal, sequence: try XCTUnwrap(first.sequence)), on: phone)
        let second = try await phone.event(.terminalOutput, after: first.seq ?? 0)
        XCTAssertEqual(second.data, Data("private command".utf8))
        let tinyBurst = Task { await harness.bridge.floodTerminal(terminal, totalBytes: 180, chunkBytes: 1) }
        var prior = second
        for index in 0..<180 {
            let acknowledged = try await request("tiny-\(index)", .terminalOutputAck(
                taskID: "A", terminalID: terminal, sequence: try XCTUnwrap(prior.sequence)), on: phone)
            XCTAssertTrue(acknowledged.ok)
            prior = try await phone.event(.terminalOutput, after: prior.seq ?? 0)
            XCTAssertEqual(prior.data, Data([65]))
        }
        await tinyBurst.value
        await harness.bridge.holdNextTerminalInput()
        await harness.server.receive(RemoteRequestEnvelope(id: "stalled", request: .terminalInput(
            taskID: "A", terminalID: terminal, data: Data("wait".utf8))).encoded(), on: try XCTUnwrap(phone.id))
        try await waitUntil { await harness.bridge.terminalInputWaiting }
        try await harness.server.setPermission(.terminal, allowed: false, for: device.id)
        await harness.bridge.releaseTerminalInput()
        let stalled = try await phone.response("stalled")
        XCTAssertEqual(stalled.error?.code, .notAllowed, "Revocation stops input suspended inside the bridge")
        let closed = try await phone.event(.terminalClosed)
        XCTAssertEqual(closed.reason, "notAllowed")
        try await waitUntil { await harness.bridge.closedTerminals.contains(terminal) }
        let refused = try await request("after", .terminalInput(taskID: "A", terminalID: terminal, data: Data([13])), on: phone)
        XCTAssertEqual(refused.error?.code, .notAllowed)
        await harness.server.shutdown(reason: "test")
        let audit = harness.audit.entries().filter { $0.type == "terminalInput" }
        XCTAssertEqual(audit.filter { $0.result == "ok" }.compactMap(\.byteCount).reduce(0, +), 15)
        XCTAssertEqual(audit.filter { $0.result == "notAllowed" }.compactMap(\.byteCount).reduce(0, +), 10)
        XCTAssertEqual(audit.filter { $0.result == "notAllowed" && $0.byteCount == nil }.count, 1)
        XCTAssertFalse(try String(contentsOf: harness.auditURL, encoding: .utf8).contains("private command"))
        XCTAssertFalse(try String(contentsOf: harness.auditURL, encoding: .utf8).contains("secret"))
    }

    func testAKeptTerminalWaitsForItsOwnDeviceAndEndsWithItsPermission() async throws {
        let harness = try await ServerHarness()
        var snapshot = FakeBridge.snapshot
        snapshot.terminals = true
        snapshot.terminalReattach = true
        await harness.bridge.setSnapshot(snapshot)
        let key = Data(RemoteRandom.bytes(32))
        let phone = try await harness.authenticatedPhone(key: key)
        let paired = await harness.devices.all()
        let device = try XCTUnwrap(paired.first)
        let other = try await harness.authenticatedPhone()
        func request(_ id: String, _ request: RemoteRequest, on channel: TestChannel) async throws -> RemoteResponse {
            await harness.server.receive(RemoteRequestEnvelope(id: id, request: request).encoded(), on: try XCTUnwrap(channel.id))
            return try await channel.response(id)
        }
        for device in await harness.devices.all() { try await harness.server.setPermission(.terminal, allowed: true, for: device.id) }
        try await waitUntil { try await request(UUID().uuidString, .snapshot, on: phone).terminalReattach == true }
        let opened = try await request("open", .openTerminal(taskID: "A", keepRunning: true), on: phone)
        let terminal = try XCTUnwrap(opened.terminalId)
        _ = try await phone.event(.terminalOutput)
        await harness.server.closed(try XCTUnwrap(phone.id))
        try await waitUntil { await harness.bridge.detachedTerminals == [terminal] }
        let closedWhileKept = await harness.bridge.closedTerminals
        XCTAssertFalse(closedWhileKept.contains(terminal), "The end of its connection does not end a kept shell")
        let foreign = try await request("foreign", .openTerminal(taskID: "A", terminalID: terminal), on: other)
        XCTAssertEqual(foreign.error?.code, .notFound, "Another device cannot attach it, nor learn that it exists")
        let foreignResume = try await request("foreign-resume", .openTerminal(taskID: "A", keepRunning: true, resume: true), on: other)
        XCTAssertNotEqual(foreignResume.terminalId, terminal)
        XCTAssertNil(foreignResume.resumed)
        let wrongTask = try await request("wrong-task", .openTerminal(taskID: "B", terminalID: terminal), on: other)
        XCTAssertEqual(wrongTask.error?.code, .notFound)
        let again = try await harness.authenticatedPhone(key: key)
        let resumed = try await request("resume", .openTerminal(taskID: "A", columns: 100, rows: 30, keepRunning: true, resume: true), on: again)
        XCTAssertEqual(resumed.terminalId, terminal)
        XCTAssertEqual(resumed.resumed, true)
        XCTAssertEqual(resumed.detachedTerminals, 0)
        let repaint = try await again.event(.terminalOutput)
        XCTAssertEqual(repaint.data, Data("repaint 100x30".utf8))
        XCTAssertEqual(repaint.sequence, 1, "An attached shell's sequence starts again for its new connection")
        let input = try await request("input", .terminalInput(taskID: "A", terminalID: terminal, data: Data("ls".utf8)), on: again)
        XCTAssertTrue(input.ok)
        let third = try await harness.authenticatedPhone(key: key)
        let takenOver = try await request("take", .openTerminal(taskID: "A", keepRunning: true, terminalID: terminal), on: third)
        XCTAssertEqual(takenOver.terminalId, terminal)
        let detached = try await again.event(.terminalClosed)
        XCTAssertEqual(detached.reason, "detached")
        let stale = try await request("stale", .terminalInput(taskID: "A", terminalID: terminal, data: Data("x".utf8)), on: again)
        XCTAssertEqual(stale.error?.code, .notAllowed)
        let attachedToThird = await harness.bridge.isDetached(terminal)
        XCTAssertFalse(attachedToThird)
        await harness.server.closed(try XCTUnwrap(third.id))
        try await waitUntil { await harness.bridge.isDetached(terminal) }
        let foreignClose = try await request("foreign-close", .closeTerminal(taskID: "A", terminalID: terminal), on: other)
        XCTAssertEqual(foreignClose.error?.code, .notAllowed)
        let fourth = try await harness.authenticatedPhone(key: key)
        let closedKept = try await request("close-kept", .closeTerminal(taskID: "A", terminalID: terminal), on: fourth)
        XCTAssertTrue(closedKept.ok)
        try await waitUntil { await harness.bridge.closedTerminals.contains(terminal) }
        let second = try await request("second", .openTerminal(taskID: "A", keepRunning: true), on: fourth)
        let secondTerminal = try XCTUnwrap(second.terminalId)
        await harness.server.closed(try XCTUnwrap(fourth.id))
        try await waitUntil { await harness.bridge.detachedTerminals.contains(secondTerminal) }
        try await harness.server.setPermission(.terminal, allowed: false, for: device.id)
        try await waitUntil { await harness.bridge.closedTerminals.contains(secondTerminal) }
        let gone = try await request("gone", .openTerminal(taskID: "A", terminalID: secondTerminal), on: again)
        XCTAssertEqual(gone.error?.code, .notAllowed)
        let audit = harness.audit.entries().map(\.type)
        XCTAssertTrue(audit.contains("attachTerminal") && audit.contains("detachTerminal"))
    }

    func testTerminalOutputIsBoundedAndConnectionCloseRevokesPermit() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        let connection = try XCTUnwrap(phone.id)
        let devices = await harness.devices.all()
        try await harness.server.setPermission(.terminal, allowed: true, for: try XCTUnwrap(devices.first).id)
        await harness.server.receive(RemoteRequestEnvelope(id: "open", request: .openTerminal(taskID: "A")).encoded(), on: connection)
        let opened = try await phone.response("open")
        let terminal = try XCTUnwrap(opened.terminalId)
        let first = try await phone.event(.terminalOutput)
        let heldPermit = await harness.bridge.terminalPermit(terminal)
        let permit = try XCTUnwrap(heldPermit)
        let burst = Task { await harness.bridge.floodTerminal(terminal) }
        try await waitUntil { permit.isWaitingForCapacity }
        XCTAssertLessThanOrEqual(permit.bufferedByteCount, 256 * 1024)
        XCTAssertTrue(permit.isValid, "An ordinary burst waits for room instead of ending its shell")
        var previous = first
        var received = 0
        while received < 300 * 1024 {
            let ack = RemoteRequestEnvelope(id: "ack-\(received)", request: .terminalOutputAck(
                taskID: "A", terminalID: terminal, sequence: try XCTUnwrap(previous.sequence)))
            await harness.server.receive(ack.encoded(), on: connection)
            _ = try await phone.response(ack.id)
            previous = try await phone.event(.terminalOutput, after: previous.seq ?? 0)
            let bytes = try XCTUnwrap(previous.data)
            XCTAssertTrue(bytes.allSatisfy { $0 == 65 })
            received += bytes.count
        }
        await burst.value
        XCTAssertEqual(received, 300 * 1024)
        XCTAssertTrue(phone.events(.terminalClosed).isEmpty)
        XCTAssertTrue(permit.isValid)
        let cancelledBurst = Task { await harness.bridge.floodTerminal(terminal) }
        try await waitUntil { permit.isWaitingForCapacity }
        cancelledBurst.cancel()
        try await waitUntil { await harness.bridge.completedTerminalBursts == 2 }
        await cancelledBurst.value
        XCTAssertFalse(permit.isValid)
        try await waitUntil { await harness.bridge.closedTerminals.contains(terminal) }

        await harness.server.receive(RemoteRequestEnvelope(id: "again", request: .openTerminal(taskID: "A")).encoded(), on: connection)
        let reopened = try await phone.response("again")
        let second = try XCTUnwrap(reopened.terminalId)
        let secondHeldPermit = await harness.bridge.terminalPermit(second)
        let secondPermit = try XCTUnwrap(secondHeldPermit)
        let blockedBurst = Task { await harness.bridge.floodTerminal(second) }
        try await waitUntil { secondPermit.isWaitingForCapacity }
        await harness.server.closed(connection)
        try await waitUntil { await harness.bridge.completedTerminalBursts == 3 }
        await blockedBurst.value
        XCTAssertFalse(secondPermit.isValid)
        try await waitUntil { await harness.bridge.closedTerminals.contains(second) }
        let invalid = RemoteRequestEnvelope(id: "bad", request: .terminalResize(taskID: "A", terminalID: terminal, columns: 0, rows: 1))
        guard case .failure = RemoteRequestEnvelope.decode(invalid.encoded()) else { return XCTFail("Invalid size accepted") }
    }

    func testPendingFileWritesLoseTheirPermitOnPermissionRevocationOrDisconnect() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        let connection = try XCTUnwrap(phone.id)
        let devices = await harness.devices.all()
        let device = try XCTUnwrap(devices.first)
        try await harness.server.setPermission(.fileWrites, allowed: true, for: device.id)
        let first = await harness.server.fileWritePermit(on: connection, requestID: UUID())
        let permit = try XCTUnwrap(first)
        XCTAssertTrue(permit.isValid)
        try await harness.server.setPermission(.fileWrites, allowed: false, for: device.id)
        XCTAssertFalse(permit.isValid)
        try await harness.server.setPermission(.fileWrites, allowed: true, for: device.id)
        XCTAssertFalse(permit.isValid, "Regranting must not revive an old operation")
        let second = await harness.server.fileWritePermit(on: connection, requestID: UUID())
        let disconnectPermit = try XCTUnwrap(second)
        await harness.server.closed(connection)
        XCTAssertFalse(disconnectPermit.isValid)
        let afterClose = await harness.server.fileWritePermit(on: connection, requestID: UUID())
        XCTAssertNil(afterClose)
    }

    func testDevicePermissionsDefaultToDeniedPersistAndRevokeLive() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        let connectionID = try XCTUnwrap(phone.id)
        let allDevices = await harness.devices.all()
        let device = try XCTUnwrap(allDevices.first)
        for permission in RemoteDevicePermission.allCases {
            let refused = await harness.server.permissionError(permission, on: connectionID)
            XCTAssertEqual(refused?.code, .notAllowed)
        }
        try await harness.server.setPermission(.terminal, allowed: true, for: device.id)
        let allowed = await harness.server.permissionError(.terminal, on: connectionID)
        XCTAssertNil(allowed)
        let files = await harness.server.permissionError(.fileWrites, on: connectionID)
        XCTAssertEqual(files?.code, .notAllowed)
        try await harness.server.setPermission(.terminal, allowed: false, for: device.id)
        let revoked = await harness.server.permissionError(.terminal, on: connectionID)
        XCTAssertEqual(revoked?.code, .notAllowed)
        XCTAssertEqual(harness.audit.entries().filter { $0.type == "permission.terminal" }.map(\.result),
                       ["allowed", "notAllowed"])
        await harness.send(#"{"id":"permissions","type":"setPermission","terminal":true}"#, on: phone)
        let response = try await phone.response("permissions")
        XCTAssertNotNil(response.error)

        let folder = FileManager.default.temporaryDirectory.appending(path: "remote-permissions-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "devices.json")
        let store = RemoteDeviceStore(fileURL: file, devices: [device])
        let persistedServer = try await ServerHarness(devices: store)
        try await persistedServer.server.setPermission(.settings, allowed: true, for: device.id)
        let saved = await RemoteDeviceStore(fileURL: file).device(device.id)
        XCTAssertEqual(saved?.permissions, RemoteDevicePermissions(settings: true))
        try await persistedServer.server.setPermission(.settings, allowed: false, for: device.id)
        let replaced = await RemoteDeviceStore(fileURL: file).device(device.id)
        XCTAssertEqual(replaced?.permissions, RemoteDevicePermissions())
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        let partial = try JSONDecoder().decode(RemoteDevicePermissions.self, from: Data(#"{"terminal":true}"#.utf8))
        XCTAssertEqual(partial, RemoteDevicePermissions(terminal: true))
        let badStore = RemoteDeviceStore(fileURL: file.appending(path: "impossible.json"), devices: [device])
        do {
            let bad = try await ServerHarness(devices: badStore)
            try await bad.server.setPermission(.terminal, allowed: true, for: device.id)
            XCTFail("Expected a persistence failure")
        } catch {}
        let unchanged = await badStore.device(device.id)
        XCTAssertNotEqual(unchanged?.permissions?.terminal, true)
    }

    func testFullAccessGrantsEveryPermissionNarrowsAndResetsOnPairing() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "remote-full-access-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "devices.json")
        let key = Data(RemoteRandom.bytes(32))
        let device = RemoteDevice(name: "Phone", publicKey: RemoteEncoding.base64url(key), createdAt: Date())
        let harness = try await ServerHarness(devices: RemoteDeviceStore(fileURL: file, devices: [device]))
        let channel = TestChannel()
        guard case let .accepted(id, _) = await harness.server.acceptHandshake(
            RemoteHandshakeHello(name: "Phone"), publicKey: key, channel: channel, path: .local) else {
            return XCTFail("The paired device should connect")
        }
        channel.id = id
        await harness.send(#"{"id":"proof","type":"ping"}"#, on: channel)
        _ = try await channel.response("proof")

        try await harness.server.setFullAccess(true, for: device.id)
        for permission in RemoteDevicePermission.allCases {
            let refused = await harness.server.permissionError(permission, on: id)
            XCTAssertNil(refused, "\(permission)")
        }
        let saved = await RemoteDeviceStore(fileURL: file).device(device.id)
        XCTAssertEqual(saved?.permissions?.tier, .full)
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        let rawPermissions = (raw?["devices"] as? [[String: Any]])?.first?["permissions"] as? [String: Bool]
        XCTAssertEqual(rawPermissions, ["terminal": true, "fileWrites": true, "settings": true, "mailCalendar": true,
                                        "fullAccess": true], "Older hosts read the same four grants")

        try await harness.server.setPermission(.terminal, allowed: false, for: device.id)
        let narrowed = await harness.server.devicesForSettings().first?.permissions
        XCTAssertEqual(narrowed, RemoteDevicePermissions(fileWrites: true, settings: true, mailCalendar: true))
        XCTAssertEqual(narrowed?.tier, .restricted)
        let terminal = await harness.server.permissionError(.terminal, on: id)
        XCTAssertEqual(terminal?.code, .notAllowed)

        try await harness.server.setFullAccess(true, for: device.id)
        try await harness.server.setFullAccess(false, for: device.id)
        for permission in RemoteDevicePermission.allCases {
            let refused = await harness.server.permissionError(permission, on: id)
            XCTAssertEqual(refused?.code, .notAllowed, "\(permission)")
        }
        let basic = await RemoteDeviceStore(fileURL: file).device(device.id)
        XCTAssertEqual(basic?.permissions?.tier, .basic)
        XCTAssertEqual(harness.audit.entries().filter { $0.type == "permission.fullAccess" }.map(\.result),
                       ["allowed", "allowed", "notAllowed"])

        try await harness.server.setFullAccess(true, for: device.id)
        let ticket = await harness.server.openPairing()
        guard case .accepted = await harness.server.acceptHandshake(
            RemoteHandshakeHello(name: "Phone", pair: RemoteEncoding.base64url(ticket.secret)),
            publicKey: key, channel: TestChannel(), path: .local) else {
            return XCTFail("Pairing again should succeed")
        }
        let repaired = await harness.server.devicesForSettings().first?.permissions
        XCTAssertEqual(repaired?.tier, .basic, "Pairing again clears full access")

        let legacy = try JSONDecoder().decode(RemoteDevicePermissions.self, from: Data(
            #"{"terminal":true,"fileWrites":true,"settings":true,"mailCalendar":true}"#.utf8))
        XCTAssertEqual(legacy.tier, .restricted, "Four saved grants are not read as full access")
        await harness.server.shutdown(reason: "test")
    }

    func testASingleEditDuringAFullAccessSaveLeavesNoFullAccessOnDisk() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "remote-full-race-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "devices.json")
        let device = RemoteDevice(name: "Phone", publicKey: RemoteEncoding.base64url(Data(RemoteRandom.bytes(32))),
                                  createdAt: Date())
        let gate = PermissionPersistenceGate()
        let store = RemoteDeviceStore(fileURL: file, devices: [device], beforePermissionWrite: { await gate.waitIfArmed() })
        let harness = try await ServerHarness(devices: store)
        await gate.arm()
        let full = Task { try await harness.server.setFullAccess(true, for: device.id) }
        try await waitUntil { await gate.isWaiting }
        let single = Task { try await harness.server.setPermission(.terminal, allowed: true, for: device.id) }
        try await waitUntil { await harness.server.desiredPermissions[device.id]?.fullAccess == false }
        await gate.release()
        try await full.value
        try await single.value

        let shown = await harness.server.devicesForSettings().first?.permissions
        XCTAssertEqual(shown, RemoteDevicePermissions(terminal: true, fileWrites: true, settings: true, mailCalendar: true))
        XCTAssertEqual(shown?.tier, .restricted)
        let saved = await RemoteDeviceStore(fileURL: file).device(device.id)
        XCTAssertNotEqual(saved?.permissions?.tier, .full, "A restart must not find full access")
        let types = harness.audit.entries().map(\.type)
        XCTAssertFalse(types.contains("permission.fullAccess"), types.description)
        XCTAssertTrue(types.contains("permission.fileWrites"), types.description)
        XCTAssertTrue(types.contains("permission.terminal"), types.description)
        await harness.server.shutdown(reason: "test")
    }

    func testRaisingFourGrantsToFullAccessNeedsTheRecoveryRecord() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "remote-full-fence-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "devices.json")
        let device = RemoteDevice(name: "Phone", publicKey: RemoteEncoding.base64url(Data(RemoteRandom.bytes(32))),
                                  createdAt: Date(),
                                  permissions: RemoteDevicePermissions(terminal: true, fileWrites: true, settings: true,
                                                                       mailCalendar: true))
        let harness = try await ServerHarness(devices: RemoteDeviceStore(fileURL: file, devices: [device]))
        try await harness.server.setPermission(.terminal, allowed: true, for: device.id)
        let journal = folder.appending(path: "permission-denials.json")
        try? FileManager.default.removeItem(at: journal)
        try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: true)
        do {
            try await harness.server.setFullAccess(true, for: device.id)
            XCTFail("Full access must not be saved without its recovery record")
        } catch {}
        let saved = await RemoteDeviceStore(fileURL: file).device(device.id)
        XCTAssertNotEqual(saved?.permissions?.fullAccess, true)
        await harness.server.shutdown(reason: "test")
    }

    func testFailedRegistrationResetRecoversBeforeOldDiskGrantsAfterRestart() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "permission-recovery-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "devices.json")
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path)
            try? FileManager.default.removeItem(at: folder)
        }
        let key = Data(RemoteRandom.bytes(32))
        let device = RemoteDevice(name: "Paired Mac", publicKey: RemoteEncoding.base64url(key), createdAt: Date())
        let store = RemoteDeviceStore(fileURL: file, devices: [device])
        let harness = try await ServerHarness(devices: store)
        try await harness.server.setPermission(.terminal, allowed: true, for: device.id)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file.path)
        for _ in 0..<2 {
            let ticket = await harness.server.openPairing()
            let outcome = await harness.server.acceptHandshake(
                RemoteHandshakeHello(name: "Paired Mac", pair: RemoteEncoding.base64url(ticket.secret)),
                publicKey: key, channel: TestChannel(), path: .local)
            guard case .refused = outcome else { return XCTFail("The failed save must not claim pairing succeeded") }
        }
        let current = await harness.server.devicesForSettings()
        XCTAssertEqual(current.first?.permissions, RemoteDevicePermissions())
        XCTAssertEqual(harness.audit.entries().filter { $0.type == "permissionReset" && $0.result == "failed" }.count, 2)
        let recovery = await harness.server.permissionRecoveryState()
        XCTAssertEqual(recovery.unsavedDeniedPermissions, [RemotePermissionKey(deviceID: device.id, permission: .terminal)])
        XCTAssertTrue(recovery.unsafeDeniedPermissions.isEmpty)
        let restartedStore = RemoteDeviceStore(fileURL: file)
        let oldRecord = await restartedStore.device(device.id)
        XCTAssertEqual(oldRecord?.permissions?.terminal, false, "The store applies recovery before metadata can be saved")
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        let rawDevice = (raw?["devices"] as? [[String: Any]])?.first
        XCTAssertEqual((rawDevice?["permissions"] as? [String: Bool])?["terminal"], true,
                       "The primary still holds the old grant; recovery must override it")
        let restarted = try await ServerHarness(devices: restartedStore)
        let recovered = await restarted.server.devicesForSettings()
        XCTAssertEqual(recovered.first?.permissions, RemoteDevicePermissions(), "Recovery takes precedence before serving requests")
        let returning = TestChannel()
        let outcome = await restarted.server.acceptHandshake(RemoteHandshakeHello(name: "Paired Mac"), publicKey: key,
                                                             channel: returning, path: .local)
        guard case let .accepted(id, _) = outcome else { return XCTFail("The retained device should reconnect without grants") }
        returning.id = id
        await restarted.send(#"{"id":"proof","type":"ping"}"#, on: returning)
        _ = try await returning.response("proof")
        let denied = await restarted.server.permissionError(.terminal, on: id)
        XCTAssertEqual(denied?.code, .notAllowed)
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path)
        try await restarted.server.retryPermissionRecovery()
        let saved = await RemoteDeviceStore(fileURL: file).device(device.id)
        XCTAssertEqual(saved?.permissions, RemoteDevicePermissions())
        let journal = folder.appending(path: "permission-denials.json")
        let mode = try FileManager.default.attributesOfItem(atPath: journal.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        await harness.server.shutdown(reason: "test")
        await restarted.server.shutdown(reason: "test")
    }

    func testConcurrentPairingsKeepOneIdentityForTheKey() async throws {
        let gate = PermissionPersistenceGate()
        let store = RemoteDeviceStore(fileURL: nil, beforePermissionWrite: { await gate.waitIfArmed() })
        let harness = try await ServerHarness(devices: store)
        let key = Data(RemoteRandom.bytes(32))
        let events = PermissionEvents()
        _ = await harness.server.addPermissionsChangedHandler { events.append($0, $1) }
        let firstTicket = await harness.server.openPairing()
        await gate.arm()
        let firstChannel = TestChannel()
        let first = Task { await harness.server.acceptHandshake(
            RemoteHandshakeHello(name: "First", pair: RemoteEncoding.base64url(firstTicket.secret)),
            publicKey: key, channel: firstChannel, path: .local) }
        try await waitUntil { await gate.isWaiting }
        let nextTicket = await harness.server.openPairing()
        let second = Task { await harness.server.acceptHandshake(
            RemoteHandshakeHello(name: "Second", pair: RemoteEncoding.base64url(nextTicket.secret)),
            publicKey: key, channel: TestChannel(), path: .local) }
        try await waitUntil { events.values.count >= 2 }
        await gate.release()
        let firstResult = await first.value
        let secondResult = await second.value
        let records = await store.all()
        XCTAssertEqual(records.count, 1)
        let id = try XCTUnwrap(records.first?.id)
        for outcome in [firstResult, secondResult] {
            if case let .accepted(_, reply) = outcome { XCTAssertEqual(reply.deviceId, id) }
        }
        try await harness.server.revoke(id)
        let removed = await store.all()
        XCTAssertTrue(removed.isEmpty)
        let ticket = await harness.server.openPairing()
        let repaired = await harness.server.acceptHandshake(
            RemoteHandshakeHello(name: "Paired again", pair: RemoteEncoding.base64url(ticket.secret)),
            publicKey: key, channel: TestChannel(), path: .local)
        guard case let .accepted(_, reply) = repaired else { return XCTFail("A removed key may pair again with a fresh ticket") }
        XCTAssertNotEqual(reply.deviceId, id)
        let current = await harness.server.devicesForSettings()
        XCTAssertEqual(current.first?.permissions, RemoteDevicePermissions())
        await harness.server.shutdown(reason: "test")
    }

    func testRegistrationTracksTheDurableIdentityWhenStoragePartlyFails() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("remote-registration-" + UUID().uuidString)
        let file = folder.appendingPathComponent("devices.json")
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path)
            try? FileManager.default.removeItem(at: folder)
        }
        let store = RemoteDeviceStore(fileURL: file)
        _ = await store.addSecure(name: "Existing", publicKey: Data(repeating: 4, count: 32), platform: nil)
        let harness = try await ServerHarness(devices: store)
        let key = Data(repeating: 5, count: 32)
        let events = PermissionEvents()
        _ = await harness.server.addPermissionsChangedHandler { events.append($0, $1) }
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file.path)
        let first = await harness.server.openPairing()
        let failed = await harness.server.acceptHandshake(
            RemoteHandshakeHello(name: "New Mac", pair: RemoteEncoding.base64url(first.secret)),
            publicKey: key, channel: TestChannel(), path: .local)
        guard case .refused = failed else { return XCTFail("An unsaved identity cannot pair") }
        let reserved = try XCTUnwrap(events.values.first?.device)
        let afterFailure = await harness.server.devicesForSettings()
        XCTAssertEqual(afterFailure.count, 1)
        do {
            try await harness.server.setPermission(.terminal, allowed: true, for: reserved)
            XCTFail("Failed registration must release the reserved identity")
        } catch {}
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path)
        let journal = folder.appendingPathComponent("permission-denials.json")
        try FileManager.default.removeItem(at: journal)
        try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: true)
        let retry = await harness.server.openPairing()
        let paired = await harness.server.acceptHandshake(
            RemoteHandshakeHello(name: "New Mac", pair: RemoteEncoding.base64url(retry.secret)),
            publicKey: key, channel: TestChannel(), path: .local)
        guard case let .accepted(_, reply) = paired else { return XCTFail("The identity was durably saved") }
        XCTAssertNotEqual(reply.deviceId, reserved)
        let reloaded = await RemoteDeviceStore(fileURL: file).all()
        XCTAssertTrue(reloaded.contains { $0.id == reply.deviceId && $0.permissions == RemoteDevicePermissions() })
    }

    func testPermissionDenialDoesNotWaitForAnInFlightDiskCommit() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("remote-commit-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("devices.json")
        let gate = PermissionCommitGate()
        let store = RemoteDeviceStore(fileURL: file, beforePermissionCommit: { gate.waitIfArmed() })
        let harness = try await ServerHarness(devices: store)
        let phone = try await harness.authenticatedPhone()
        let all = await store.all()
        let device = try XCTUnwrap(all.first)
        let events = PermissionEvents()
        _ = await harness.server.addPermissionsChangedHandler { events.append($0, $1) }
        gate.arm()
        defer { gate.release() }
        let grant = Task { try await harness.server.setPermission(.terminal, allowed: true, for: device.id) }
        try await waitUntil { gate.isWaiting }
        let deny = Task { try await harness.server.setPermission(.terminal, allowed: false, for: device.id) }
        try await waitUntil { !events.values.isEmpty }
        if events.values.isEmpty {
            gate.release()
            _ = await grant.result
            _ = await deny.result
            return
        }
        let live = await harness.server.permissionError(.terminal, on: phone.id!)
        XCTAssertEqual(live?.code, .notAllowed)
        XCTAssertTrue(gate.isWaiting, "Live revocation does not wait for the disk transaction")
        gate.release()
        do { try await grant.value; XCTFail("The cancelled grant must not succeed") } catch {}
        try await deny.value
        let restarted = await RemoteDeviceStore(fileURL: file).device(device.id)
        XCTAssertEqual(restarted?.permissions?.terminal, false)
    }

    func testRemovedRecoveryEntriesAndUncommittedRegistrationsCannotBeEdited() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("remote-identities-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("devices.json")
        let journal = folder.appendingPathComponent("permission-denials.json")
        let gate = PermissionPersistenceGate()
        let store = RemoteDeviceStore(fileURL: file, beforePermissionWrite: { await gate.waitIfArmed() })
        let harness = try await ServerHarness(devices: store)
        let phone = try await harness.authenticatedPhone()
        let all = await store.all()
        let device = try XCTUnwrap(all.first)
        try await harness.server.setPermission(.terminal, allowed: true, for: device.id)
        try FileManager.default.removeItem(at: journal)
        try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: true)
        try await harness.server.revoke(device.id)
        try await phone.waitUntilClosed(.revoked)
        try await harness.server.retryPermissionRecovery()
        let recovery = await harness.server.permissionRecoveryState()
        XCTAssertTrue(recovery.unsavedDeniedPermissions.isEmpty)

        let events = PermissionEvents()
        _ = await harness.server.addPermissionsChangedHandler { events.append($0, $1) }
        let ticket = await harness.server.openPairing()
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path) }
        await gate.arm()
        let registration = Task { await harness.server.acceptHandshake(
            RemoteHandshakeHello(name: "New Mac", pair: RemoteEncoding.base64url(ticket.secret)),
            publicKey: Data(repeating: 7, count: 32), channel: TestChannel(), path: .local) }
        try await waitUntil { await gate.isWaiting }
        let reserved = try XCTUnwrap(events.values.first?.device)
        do {
            try await harness.server.setPermission(.terminal, allowed: true, for: reserved)
            XCTFail("An unsaved registration cannot accept permission changes")
        } catch {}
        await gate.release()
        guard case .refused = await registration.value else { return XCTFail("The registration save must fail") }
        do {
            try await harness.server.setPermission(.terminal, allowed: true, for: reserved)
            XCTFail("A failed registration cannot accept permission changes")
        } catch {}
        try await harness.server.retryPermissionRecovery()
        let remaining = await harness.server.devicesForSettings()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testPermissionObserversAndIndependentChanges() async throws {
        let gate = PermissionPersistenceGate()
        let store = RemoteDeviceStore(fileURL: nil, beforePermissionWrite: { await gate.waitIfArmed() })
        let harness = try await ServerHarness(devices: store)
        let phone = try await harness.authenticatedPhone()
        let connection = try XCTUnwrap(phone.id)
        let stored = await store.all()
        let device = try XCTUnwrap(stored.first)
        let first = PermissionEvents(), second = PermissionEvents()
        let token = await harness.server.addPermissionsChangedHandler { first.append($0, $1) }
        _ = await harness.server.addPermissionsChangedHandler { second.append($0, $1) }
        try await harness.server.setPermission(.terminal, allowed: true, for: device.id)
        try await harness.server.setPermission(.fileWrites, allowed: true, for: device.id)
        await gate.arm()
        let change = Task { try await harness.server.setPermission(.fileWrites, allowed: false, for: device.id) }
        try await waitUntil { await gate.isWaiting }
        let terminal = await harness.server.permissionError(.terminal, on: connection)
        let files = await harness.server.permissionError(.fileWrites, on: connection)
        XCTAssertNil(terminal, "Saving an unrelated flag cannot interrupt terminal access")
        XCTAssertEqual(files?.code, .notAllowed, "The denial is effective before persistence returns")
        await gate.release()
        try await change.value
        XCTAssertEqual(first.values, second.values)
        await harness.server.removePermissionsChangedHandler(token)
        let beforeShutdown = first.values.count
        await gate.arm()
        let savingAtShutdown = Task { try await harness.server.setPermission(.settings, allowed: true, for: device.id) }
        try await waitUntil { await gate.isWaiting }
        await harness.server.shutdown(reason: "test")
        let shutdownCount = second.values.count
        await gate.release()
        try await savingAtShutdown.value
        XCTAssertEqual(first.values.count, beforeShutdown)
        XCTAssertEqual(second.values.last?.permissions, RemoteDevicePermissions())
        XCTAssertTrue(second.values.dropFirst(shutdownCount).allSatisfy { $0.permissions == RemoteDevicePermissions() },
                      "An accepted save may finish, but cannot reopen runtime access after shutdown")
        let ended = await harness.server.permissionError(.settings, on: connection)
        XCTAssertEqual(ended?.code, .notAllowed)
        let saved = await store.device(device.id)
        XCTAssertEqual(saved?.permissions?.settings, true, "A reported successful save remains consistent after restart")
    }

    func testFreshRegistrationDeniesExistingRightsBeforeAnUpdateConflict() async throws {
        let gate = PermissionPersistenceGate()
        let store = RemoteDeviceStore(fileURL: nil, beforePermissionWrite: { await gate.waitIfArmed() })
        let harness = try await ServerHarness(devices: store)
        let phone = try await harness.authenticatedPhone()
        let all = await store.all()
        let device = try XCTUnwrap(all.first)
        let key = try XCTUnwrap(RemoteEncoding.data(base64url: device.publicKey))
        try await harness.server.setPermission(.terminal, allowed: true, for: device.id)
        await gate.arm()
        let changing = Task { try await harness.server.setPermission(.settings, allowed: true, for: device.id) }
        try await waitUntil { await gate.isWaiting }
        let ticket = await harness.server.openPairing()
        let registration = Task { await harness.server.acceptHandshake(
            RemoteHandshakeHello(name: "Replacement", pair: RemoteEncoding.base64url(ticket.secret)),
            publicKey: key, channel: TestChannel(), path: .local) }
        try await waitUntil { await harness.server.permissionError(.terminal, on: phone.id!)?.code == .notAllowed }
        await gate.release()
        do { try await changing.value; XCTFail("An older grant cannot survive a newer reset") }
        catch {}
        guard case .accepted = await registration.value else { return XCTFail("The reset should save after the earlier write") }
        let listed = await harness.server.devicesForSettings()
        XCTAssertEqual(listed.first?.permissions, RemoteDevicePermissions())
        let persisted = await store.device(device.id)
        XCTAssertEqual(persisted?.permissions, RemoteDevicePermissions())

        await gate.arm()
        let laterTicket = await harness.server.openPairing()
        let laterReset = Task { await harness.server.acceptHandshake(
            RemoteHandshakeHello(name: "Replacement", pair: RemoteEncoding.base64url(laterTicket.secret)),
            publicKey: key, channel: TestChannel(), path: .local) }
        try await waitUntil { await gate.isWaiting }
        do {
            try await harness.server.setPermission(.terminal, allowed: true, for: device.id)
            XCTFail("A pending registration cannot receive grants")
        } catch {}
        let beforeCommit = await harness.server.permissionError(.terminal, on: phone.id!)
        XCTAssertEqual(beforeCommit?.code, .notAllowed)
        await gate.release()
        _ = await laterReset.value
        try await harness.server.setPermission(.terminal, allowed: true, for: device.id)
        let afterCommit = await harness.server.permissionError(.terminal, on: phone.id!)
        XCTAssertNil(afterCommit)
        let latestDisk = await store.device(device.id)
        XCTAssertEqual(latestDisk?.permissions?.terminal, true)
    }

    func testPermissionRefusalsKeepImportantAuditEntries() async throws {
        let clock = RemoteTestClock()
        let harness = try await ServerHarness(clock: clock)
        let phone = try await harness.authenticatedPhone()
        let all = await harness.devices.all()
        let device = try XCTUnwrap(all.first)
        try await harness.server.setPermission(.terminal, allowed: true, for: device.id)
        let request = RemoteRequest.setTaskSetting(taskID: "A", setting: "example", value: "not audit content")
        for index in 0..<2_600 {
            let untrusted = RemoteRequest.setTaskSetting(taskID: "untrusted-\(index)", setting: "example", value: "not audit content")
            await harness.server.auditPermissionRefusal(device: device.id, request: untrusted)
        }
        let initial = harness.audit.entries()
        XCTAssertTrue(initial.contains { $0.type == "permission.terminal" })
        XCTAssertEqual(initial.filter { $0.type == request.type }.count, 1)
        clock.advance(by: 61)
        await harness.server.auditPermissionRefusal(device: device.id, request: request)
        XCTAssertEqual(harness.audit.entries().filter { $0.type == request.type }.count, 2)
        try await harness.server.setPermission(.terminal, allowed: false, for: device.id)
        await harness.server.auditPermissionRefusal(device: device.id, request: request)
        XCTAssertEqual(harness.audit.entries().filter { $0.type == request.type }.count, 3,
                       "A new permission transition starts a new refusal window")
        XCTAssertFalse(try String(contentsOf: harness.auditURL, encoding: .utf8).contains("not audit content"))
        let stranger = Data(RemoteRandom.bytes(32))
        func refusedHandshakes() -> Int {
            harness.audit.entries().filter { $0.type == "handshake" && $0.result == RemoteErrorCode.unknownDevice.rawValue }.count
        }
        for _ in 0..<40 {
            _ = await harness.server.acceptHandshake(RemoteHandshakeHello(name: "Stranger"), publicKey: stranger,
                                                     channel: TestChannel(), path: .local)
        }
        XCTAssertEqual(refusedHandshakes(), 1)
        clock.advance(by: 61)
        _ = await harness.server.acceptHandshake(RemoteHandshakeHello(name: "Stranger"), publicKey: stranger,
                                                 channel: TestChannel(), path: .local)
        XCTAssertEqual(refusedHandshakes(), 2)
        await harness.server.closed(try XCTUnwrap(phone.id))
    }

    func testShutdownNotifiesDevicesLoadedWithExistingGrants() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("remote-shutdown-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("devices.json")
        let original = RemoteDeviceStore(fileURL: file)
        let device = await original.addSecure(name: "Offline device", publicKey: Data(repeating: 8, count: 32), platform: nil)
        let originalServer = try await ServerHarness(devices: original)
        try await originalServer.server.setPermission(.terminal, allowed: true, for: device.id)
        let server = RemoteServer(configuration: .init(server: RemoteServerInfo(name: "Test", appVersion: "test")),
                                  bridge: FakeBridge(), devices: RemoteDeviceStore(fileURL: file))
        await server.start()
        let received = PermissionEvents()
        _ = await server.addPermissionsChangedHandler { received.append($0, $1) }
        await server.shutdown(reason: "test")
        XCTAssertEqual(received.values, [.init(device: device.id, permissions: RemoteDevicePermissions())])
    }

    func testRecoveryRejectsLinksAndUnknownDeviceIDs() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("remote-journal-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("devices.json")
        let journal = folder.appendingPathComponent("permission-denials.json")
        let store = RemoteDeviceStore(fileURL: file)
        let device = await store.addSecure(name: "Mac", publicKey: Data(repeating: 9, count: 32), platform: nil)
        let harness = try await ServerHarness(devices: store)
        try await harness.server.setPermission(.terminal, allowed: true, for: device.id)
        try FileManager.default.removeItem(at: journal)
        let missingTarget = folder.appendingPathComponent("missing-target")
        try FileManager.default.createSymbolicLink(at: journal, withDestinationURL: missingTarget)
        let restarted = try await ServerHarness(devices: RemoteDeviceStore(fileURL: file))
        let denied = await restarted.server.devicesForSettings()
        XCTAssertEqual(denied.first?.permissions, RemoteDevicePermissions())
        let attributes = try FileManager.default.attributesOfItem(atPath: journal.path)
        XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeRegular)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingTarget.path))
        try Data(#"{"version":1,"denied":[{"deviceID":"unknown","permission":"terminal"}]}"#.utf8).write(to: journal)
        let unknown = try await ServerHarness(devices: RemoteDeviceStore(fileURL: file))
        let recovery = await unknown.server.permissionRecoveryState()
        XCTAssertTrue(recovery.unsavedDeniedPermissions.isEmpty)
        do {
            try await unknown.server.setPermission(.terminal, allowed: true, for: "unknown")
            XCTFail("Journal records cannot create devices")
        } catch {}
        let known = await unknown.server.devicesForSettings()
        XCTAssertEqual(known.map(\.id), [device.id])
    }

    func testUnprovenAndQuietConnectionsAreClosed() async throws {
        let clock = RemoteTestClock()
        let harness = try await ServerHarness(clock: clock)
        let replayed = try await harness.authenticatedPhone(proving: false)
        let shown = await harness.server.status.connectedDeviceIDs
        XCTAssertTrue(shown.isEmpty)
        let phone = try await harness.authenticatedPhone()
        let connected = await harness.server.status.connectedDeviceIDs
        XCTAssertEqual(connected.count, 1)
        clock.advance(by: 31)
        await harness.server.sweep()
        try await replayed.waitUntilClosed(.idle)
        XCTAssertFalse(phone.isClosed)
        clock.advance(by: 80)
        await harness.server.sweep()
        try await phone.waitUntilClosed(.idle)
    }

    func testDevicesPairedWithTheFirstProtocolAreDropped() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "remote-devices-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "devices.json")
        try Data(#"""
        {"version": 2, "devices": [
          {"id": "OLD-PHONE", "name": "Pixel 9", "tokenHash": "\#(String(repeating: "a", count: 64))",
           "createdAt": "2026-10-01T09:00:00Z", "lastSeenAt": "2026-10-20T09:00:00Z"},
          {"id": "NEW-PHONE", "name": "Pixel 9", "publicKey": "\#(RemoteEncoding.base64url(Data(repeating: 7, count: 32)))",
           "platform": "android", "createdAt": "2026-10-21T09:00:00Z", "lastSeenAt": "2026-10-22T09:00:00Z"}
        ]}
        """#.utf8).write(to: file)
        let devices = await RemoteDeviceStore(fileURL: file).all()
        XCTAssertEqual(devices.map(\.id), ["NEW-PHONE"])
        XCTAssertEqual(devices.first?.platform, "android")
        XCTAssertNil(devices.first?.permissions)
        let reread = await RemoteDeviceStore(fileURL: file).all()
        XCTAssertEqual(reread, devices)
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("tokenHash"))
    }

    func testTheSnapshotThenItsChangesAndAttention() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        await harness.send(#"{"id":"s","type":"snapshot"}"#, on: phone)
        let snapshot = try await phone.response("s")
        XCTAssertEqual(snapshot.tasks?.map(\.id), ["A", "B"])
        XCTAssertEqual(snapshot.projects?.map(\.name), ["Yardlet"])
        XCTAssertEqual(snapshot.serverTime, RemoteJSON.milliseconds(RemoteTestClock().now), "The phone corrects for clock skew")
        XCTAssertNil(snapshot.scheduledTasks)
        await harness.send(#"{"id":"l","type":"scheduledTasks"}"#, on: phone)
        let noSchedules = try await phone.response("l").error?.code
        XCTAssertEqual(noSchedules, .unavailable)
        XCTAssertNil(snapshot.taskFiles)
        await harness.send(#"{"id":"o","type":"taskOutputs","taskId":"A"}"#, on: phone)
        let noOutputs = try await phone.response("o").error?.code
        XCTAssertEqual(noOutputs, .unavailable)
        await harness.send(#"{"id":"f","type":"readFile","taskId":"A","path":"notes.txt","offset":0}"#, on: phone)
        let noFiles = try await phone.response("f").error?.code
        XCTAssertEqual(noFiles, .unavailable)

        var next = FakeBridge.snapshot
        next.tasks[0].attention = .waiting
        next.tasks[0].indicator = .awaitingApproval
        next.tasks[0].pendingRequest = .approval
        next.newestRequestIDs["A"] = "toolu_1"
        next.requestSummaries["A"] = "Bash: Run the migration tests"
        next.tasks.remove(at: 1)
        await harness.bridge.setSnapshot(next)
        await harness.bridge.signal(.tasks)

        let changed = try await phone.event(.tasksChanged)
        XCTAssertEqual(changed.tasks?.map(\.id), ["A"])
        XCTAssertEqual(changed.removedTaskIds, ["B"])
        XCTAssertNil(changed.projects)
        let attention = try await phone.event(.attention)
        XCTAssertEqual(attention.taskId, "A")
        XCTAssertEqual(attention.state, .waiting)
        XCTAssertEqual(attention.previousState, .active)
        XCTAssertEqual(attention.requestId, "toolu_1")
        XCTAssertEqual(attention.summary, "Bash: Run the migration tests")
        XCTAssertEqual(attention.projectName, "Yardlet")

        next.newestRequestIDs["A"] = "toolu_2"
        await harness.bridge.setSnapshot(next)
        await harness.bridge.signal(.tasks)
        let awaited9 = try await phone.event(.attention, after: attention.seq ?? 0).requestId
        XCTAssertEqual(awaited9, "toolu_2")
    }

    func testAConversationPagesAndFollowsItsChanges() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        var turns = (1...14).map { RemoteProtocolTests.turn("t\($0)", items: 3) }
        await harness.bridge.setConversation(RemoteConversation(turns: turns), for: "A")

        await harness.send(#"{"id":"1","type":"subscribeTask","taskId":"A"}"#, on: phone)
        let page = try await phone.response("1")
        var client = try XCTUnwrap(page.items)
        XCTAssertEqual(client.first?.turnId, "t5")
        XCTAssertEqual(page.hasOlder, true)
        let watched = await harness.bridge.watchedTasks
        XCTAssertEqual(watched, ["A"])
        let prepared = await harness.bridge.preparedTasks
        XCTAssertEqual(prepared, ["A"])

        await harness.send(#"{"id":"2","type":"loadOlder","taskId":"A","cursor":"\#(page.cursor ?? "")"}"#, on: phone)
        let older = try await phone.response("2")
        XCTAssertEqual(older.items?.first?.turnId, "t1")
        XCTAssertEqual(older.hasOlder, false)
        client = (older.items ?? []) + client

        turns[13].items[2].text = "streaming…"
        turns.append(RemoteProtocolTests.turn("t15", items: 2))
        await harness.bridge.setConversation(RemoteConversation(turns: turns), for: "A")
        await harness.bridge.signal(.conversation("A"))
        let delta = try await phone.event(.conversation)
        client = RemoteProtocolTests.strictlyApplying(delta.changes ?? [], to: client)
        XCTAssertEqual(client, turns.flatMap(\.items))

        await harness.send(#"{"id":"3","type":"loadOlder","taskId":"A","cursor":"stale"}"#, on: phone)
        let awaited10 = try await phone.response("3").error?.code
        XCTAssertEqual(awaited10, .invalidCursor)

        await harness.bridge.setConversation(nil, for: "A")
        await harness.bridge.signal(.conversation("A"))
        let awaited11 = try await phone.event(.conversationEnded).reason
        XCTAssertEqual(awaited11, "removed")
        await harness.send(#"{"id":"4","type":"subscribeTask","taskId":"missing"}"#, on: phone)
        let awaited12 = try await phone.response("4").error?.code
        XCTAssertEqual(awaited12, .notFound)
    }

    func testAMarkIsTheSameOnEveryComputer() throws {
        var item = RemoteItem(id: "i:1", turnId: "t1", kind: .assistant)
        item.text = "\"ä/ß\"\n🙂"
        item.startedAt = 1_792_158_000_000
        item.startedTaskId = "T2"
        item.optionTitles = ["b": "B", "B": "b", "a10": "x", "a9": "y"]
        item.streaming = true
        item.limit = RemoteLimit(status: "allowed", usedFraction: 0.62)
        item.images = [RemoteImagePreview(data: Data([255, 254, 253, 0]))]
        XCTAssertEqual(RemoteItemMark.mark(of: item), "RMaVbdOC00pWY34M")
        let read = try JSONDecoder().decode(RemoteItem.self, from: Data(RemoteJSON.string(item).utf8))
        XCTAssertEqual(RemoteItemMark.mark(of: read), "RMaVbdOC00pWY34M", "what a client holds has the host's mark")
    }

    func testASubscriptionThatTellsItsItemsGetsOnlyWhatDiffers() async throws {
        let harness = try await ServerHarness()
        let desktop = try await harness.authenticatedPhone()
        var turns = (1...3).map { RemoteProtocolTests.turn("t\($0)", items: 2) }
        await harness.bridge.setConversation(RemoteConversation(turns: turns), for: "A")
        await harness.send(#"{"id":"1","type":"subscribeTask","taskId":"A"}"#, on: desktop)
        let whole = try await desktop.response("1")
        XCTAssertNil(whole.order)
        let held = RemoteHeldItems(whole.items ?? [])
        turns[2].items[1].text = "changed"
        turns.append(RemoteProtocolTests.turn("t4", items: 1))
        await harness.bridge.setConversation(RemoteConversation(turns: turns), for: "A")
        let request = RemoteRequestEnvelope(id: "2", request: .subscribeTask(taskID: "A", have: held.marks()))
        await harness.send(String(decoding: request.encoded(), as: UTF8.self), on: desktop)
        let answer = try await desktop.response("2")
        XCTAssertEqual(answer.items, [turns[2].items[1], turns[3].items[0]])
        XCTAssertEqual(answer.order, turns.flatMap(\.items).map(\.id))
        XCTAssertEqual(held.page(answer.items ?? [], order: answer.order), turns.flatMap(\.items))
        await harness.send(#"{"id":"3","type":"subscribeTask","taskId":"A","have":{"i:t1-0":"wrong"}}"#, on: desktop)
        let unmatched = try await desktop.response("3")
        XCTAssertEqual(unmatched.items, turns.flatMap(\.items))
        XCTAssertNil(unmatched.order)
    }

    func testABurstOfChangesGoesAtOnceAndWhatFollowsWaitsForTheInterval() async throws {
        let harness = try await ServerHarness { $0.conversationInterval = .seconds(1) }
        let phone = try await harness.authenticatedPhone()
        var turns = [RemoteProtocolTests.turn("t1", items: 1)]
        await harness.bridge.setConversation(RemoteConversation(turns: turns), for: "A")
        await harness.send(#"{"id":"1","type":"subscribeTask","taskId":"A"}"#, on: phone)
        _ = try await phone.response("1")
        let states = (2...6).map { number in
            turns.append(RemoteProtocolTests.turn("t\(number)", items: 1))
            return RemoteConversation(turns: turns)
        }
        await harness.bridge.say(each: states, for: "A")
        let first = try await phone.event(.conversation)
        XCTAssertEqual(first.changes?.compactMap(\.item?.turnId), ["t2", "t3", "t4", "t5", "t6"])
        turns.append(RemoteProtocolTests.turn("t7", items: 1))
        await harness.bridge.setConversation(RemoteConversation(turns: turns), for: "A")
        await harness.bridge.signal(.conversation("A"))
        do {
            let early = try await phone.event(.conversation, after: first.seq ?? 0, timeout: 0.3)
            XCTFail("Sent too early: \(early)")
        } catch is TestChannel.TimedOut {}
        let second = try await phone.event(.conversation, after: first.seq ?? 0)
        XCTAssertEqual(second.changes?.compactMap(\.item?.turnId), ["t7"])
    }

    func testAFullSubscriptionReadsItsOwnDetailAndLargeChangesGoInParts() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        let desktop = try await harness.authenticatedPhone()
        let basic = RemoteConversation(turns: [RemoteProtocolTests.turn("t1", items: 2)])
        var full = basic
        full.turns[0].items[0].images = [RemoteImagePreview(data: Data(repeating: 7, count: 64), name: "shot.png")]
        await harness.bridge.setConversation(basic, for: "A")
        await harness.bridge.setConversation(full, for: "A", detail: .full)
        await harness.send(#"{"id":"1","type":"subscribeTask","taskId":"A"}"#, on: phone)
        await harness.send(#"{"id":"1","type":"subscribeTask","taskId":"A","detail":"full"}"#, on: desktop)
        let phonePage = try await phone.response("1").items
        XCTAssertEqual(phonePage, basic.turns[0].items)
        let desktopPage = try await desktop.response("1").items
        var held = try XCTUnwrap(desktopPage)
        XCTAssertEqual(held, full.turns[0].items)

        var turns = full.turns
        turns.append(RemoteTurn(id: "t2", items: (0..<30).map { index in
            var item = RemoteItem(id: "i:answer-\(index)", turnId: "t2", kind: .assistant)
            item.text = String(repeating: "Long answer. ", count: 15_000)
            return item
        }))
        await harness.bridge.setConversation(RemoteConversation(turns: turns), for: "A", detail: .full)
        await harness.bridge.signal(.conversation("A"))
        var seq = 0
        var events = 0
        while held.count < turns.flatMap(\.items).count {
            let event = try await desktop.event(.conversation, after: seq)
            seq = event.seq ?? seq
            events += 1
            let size = (event.changes ?? []).reduce(0) { $0 + ($1.item?.text?.utf8.count ?? 0) }
            XCTAssertLessThanOrEqual(size, RemoteServer.maxChangesBytes)
            held = RemoteProtocolTests.strictlyApplying(event.changes ?? [], to: held)
        }
        XCTAssertEqual(held, turns.flatMap(\.items))
        XCTAssertEqual(events, 3)
    }

    func testAChangeReadWhileOlderTurnsLoadFollowsThePage() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        var turns = (1...14).map { RemoteProtocolTests.turn("t\($0)", items: 3) }
        await harness.bridge.setConversation(RemoteConversation(turns: turns), for: "A")
        await harness.send(#"{"id":"1","type":"subscribeTask","taskId":"A"}"#, on: phone)
        let page = try await phone.response("1")
        turns[13].items[1].text = "changed while loading"
        turns[13].items.insert(RemoteProtocolTests.item("i:new-before-answer"), at: 2)
        turns.append(RemoteProtocolTests.turn("t15", items: 2))
        await harness.bridge.setConversation(RemoteConversation(turns: turns), for: "A")
        await harness.send(#"{"id":"2","type":"loadOlder","taskId":"A","cursor":"\#(page.cursor ?? "")"}"#, on: phone)
        let older = try await phone.response("2")
        let changes = try await phone.event(.conversation)
        var client = (older.items ?? []) + (page.items ?? [])
        client = RemoteProtocolTests.strictlyApplying(changes.changes ?? [], to: client)
        XCTAssertEqual(client, turns.flatMap(\.items))
        await harness.bridge.signal(.conversation("A"))
        do {
            let after = try await phone.event(.conversation, after: changes.seq ?? 0, timeout: 0.3)
            XCTFail("Unexpected second change: \(after)")
        } catch is TestChannel.TimedOut {}
    }

    func testOlderTurnsTheProviderHoldsAreAskedFor() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        let held = (1...3).map { RemoteProtocolTests.turn("h\($0)", items: 2) }
        let loaded = (1...2).map { RemoteProtocolTests.turn("t\($0)", items: 2) }
        await harness.bridge.setConversation(RemoteConversation(turns: loaded, hasEarlier: true), for: "A")
        await harness.bridge.setEarlier(RemoteConversation(turns: held + loaded), for: "A")
        await harness.send(#"{"id":"1","type":"subscribeTask","taskId":"A"}"#, on: phone)
        let page = try await phone.response("1")
        XCTAssertEqual(page.cursor, "t:t1")
        await harness.send(#"{"id":"2","type":"loadOlder","taskId":"A","cursor":"t:t1"}"#, on: phone)
        let older = try await phone.response("2")
        XCTAssertEqual(older.items?.map(\.turnId).first, "h1")
        XCTAssertEqual(older.hasOlder, false)
    }

    func testCommandsReachTheBridgeAndTheAuditLogKeepsNoText() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        await harness.send(#"{"id":"1","type":"sendMessage","taskId":"A","text":"  Secret plan: ship it  "}"#, on: phone)
        let awaited13 = try await phone.response("1").ok
        XCTAssertTrue(awaited13)
        await harness.send(#"{"id":"2","type":"answerApproval","taskId":"A","requestId":"toolu_1","answer":"deny"}"#, on: phone)
        let awaited14 = try await phone.response("2").ok
        XCTAssertTrue(awaited14)
        await harness.send(#"{"id":"3","type":"stopTurn","taskId":"A"}"#, on: phone)
        let awaited15 = try await phone.response("3").ok
        XCTAssertTrue(awaited15)
        await harness.send(#"{"id":"4","type":"markRead","taskId":"B"}"#, on: phone)
        let awaited16 = try await phone.response("4").ok
        XCTAssertTrue(awaited16)
        await harness.send(#"{"id":"5","type":"sendMessage","taskId":"A","text":"/clear"}"#, on: phone)
        let awaited17 = try await phone.response("5").error?.code
        XCTAssertEqual(awaited17, .unsupportedCommand)
        await harness.bridge.failNext(RemoteError(.notRunning))
        await harness.send(#"{"id":"6","type":"stopTurn","taskId":"B"}"#, on: phone)
        let awaited18 = try await phone.response("6").error?.code
        XCTAssertEqual(awaited18, .notRunning)
        await harness.bridge.failNext(RemoteError(.notAllowed, "permissionMode has no such choice now",
                                                  reason: .setting, setting: "permissionMode"))
        await harness.send(#"{"id":"7","type":"createTask","projectId":"P","text":"Secret start","settings":{"permissionMode":"bypassPermissions"}}"#, on: phone)
        let refused = try await phone.response("7").error
        XCTAssertEqual(refused?.code, .notAllowed)
        XCTAssertEqual(refused?.reason, .setting)
        XCTAssertEqual(refused?.setting, "permissionMode")
        let unknownReason = try JSONDecoder().decode(RemoteError.self, from: Data(#"{"code":"notAllowed","message":"m","reason":"later"}"#.utf8))
        XCTAssertNil(unknownReason.reason, "A reason from a newer Mac is read as none")

        let commands = await harness.bridge.commands
        XCTAssertEqual(commands, [
            .sendMessage(taskID: "A", text: "Secret plan: ship it"),
            .answerApproval(taskID: "A", requestID: "toolu_1", answer: .deny),
            .stopTurn(taskID: "A"),
            .markRead(taskID: "B"),
            .stopTurn(taskID: "B")
        ])
        let audit = harness.audit.entries().filter { $0.type != "pair" && $0.type != "hello" }
        XCTAssertEqual(audit.map(\.type), ["sendMessage", "answerApproval", "stopTurn", "markRead", "sendMessage", "stopTurn",
                                           "createTask"])
        XCTAssertEqual(audit.map(\.result), ["ok", "ok", "ok", "ok", "unsupportedCommand", "notRunning", "notAllowed"])
        XCTAssertEqual(audit.map(\.task), ["A", "A", "A", "B", "A", "B", nil])
        XCTAssertEqual(audit.last?.reason, "setting")
        XCTAssertEqual(audit.last?.setting, "permissionMode")
        XCTAssertEqual(audit.last?.project, "P")
        let log = try String(contentsOf: harness.auditURL, encoding: .utf8)
        XCTAssertFalse(log.contains("Secret"))
        XCTAssertFalse(log.contains("clear"))
        XCTAssertFalse(log.contains("bypassPermissions"))
    }

    func testScheduleEditingAuditsEveryScheduleWithoutItsDefinition() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        func request(_ id: String, _ value: RemoteRequest) async throws -> RemoteResponse {
            await harness.send(String(decoding: RemoteRequestEnvelope(id: id, request: value).encoded(), as: UTF8.self), on: phone)
            return try await phone.response(id)
        }
        let options = try await request("options", .scheduledTaskOptions(projectID: nil, harness: nil, settings: [:], scheduleID: "one"))
        XCTAssertEqual(options.error?.code, .unavailable)
        XCTAssertEqual(harness.audit.entries().last?.type, "scheduledTaskOptions")
        XCTAssertEqual(harness.audit.entries().last?.schedule, "one")
        let saved = try await request("save", .saveScheduledTask(scheduleID: nil, definition: Data("private instructions".utf8),
            settings: ["permissionMode": "bypassPermissions"], confirmed: true))
        XCTAssertTrue(saved.ok)
        XCTAssertEqual(saved.scheduleId, "created-schedule")
        let refused = try await request("refuse", .deleteScheduledTasks(scheduleIDs: ["one", "two"], confirmed: false))
        XCTAssertEqual(refused.error?.code, .notAllowed)
        let deleted = try await request("delete", .deleteScheduledTasks(scheduleIDs: ["one", "two"], completedOnly: true, confirmed: true))
        XCTAssertTrue(deleted.ok)
        let entries = harness.audit.entries().filter { $0.type == "saveScheduledTask" || $0.type == "deleteScheduledTasks" }
        XCTAssertEqual(entries.map(\.schedule), ["created-schedule", "one", "two", "one", "two"])
        XCTAssertEqual(entries.map(\.result), ["ok", "notAllowed", "notAllowed", "ok", "ok"])
        let log = try String(contentsOf: harness.auditURL, encoding: .utf8)
        XCTAssertFalse(log.contains("private instructions") || log.contains("bypassPermissions"))
        await harness.server.shutdown(reason: "test")
    }

    func testChoicesThatLetAnAgentActWithoutAskingTakeTheDevicesTerminalPermission() async throws {
        let clock = RemoteTestClock()
        let harness = try await ServerHarness(clock: clock)
        let phone = try await harness.authenticatedPhone()
        let devices = await harness.devices.all()
        let device = try XCTUnwrap(devices.first)
        func request(_ id: String, _ value: RemoteRequest) async throws -> RemoteResponse {
            await harness.send(String(decoding: RemoteRequestEnvelope(id: id, request: value).encoded(), as: UTF8.self), on: phone)
            return try await phone.response(id)
        }
        let bypass = ["permissionMode": "bypassPermissions"]
        for terminal in [false, true] {
            if terminal {
                try await harness.server.setPermission(.terminal, allowed: true, for: device.id)
                clock.advance(by: 60)
            }
            let refusal: RemoteRefusal? = terminal ? nil : .terminal
            let created = try await request("create-\(terminal)", .createTask(RemoteTaskStart(projectID: "P", text: "Clean up",
                                                                                              settings: bypass, confirmed: true)))
            XCTAssertEqual(created.error?.reason, refusal)
            XCTAssertEqual(created.error?.setting, terminal ? nil : "permissionMode")
            let switched = try await request("switch-\(terminal)", .setTaskSetting(taskID: "A", setting: "permissionMode",
                                                                                   value: "bypassPermissions", confirmed: true))
            XCTAssertEqual(switched.error?.reason, refusal)
            let saved = try await request("save-\(terminal)", .saveScheduledTask(scheduleID: nil, definition: Data("{}".utf8),
                                                                                 settings: bypass, confirmed: true))
            XCTAssertTrue(saved.ok)
            let forSession = try await request("session-\(terminal)", .answerApproval(taskID: "A", requestID: "toolu_1",
                                                                                      answer: .allowForSession))
            XCTAssertEqual(forSession.error?.reason, refusal)
            for (index, command) in [RemoteRequest.actOnSuggestion(taskID: "A", suggestionID: "S", action: .start,
                                                                   start: RemoteSuggestionStart(settings: bypass, confirmed: true)),
                                     .actOnSuggestion(taskID: "A", suggestionID: "S", action: .start),
                                     .actOnSuggestion(taskID: "A", suggestionID: "S", action: .here),
                                     .chooseAnswer(taskID: "A", requestID: "toolu_1", choice: "1"),
                                     .runScheduledTask(scheduleID: "S1"),
                                     .setScheduledTaskEnabled(scheduleID: "S1", enabled: true)].enumerated() {
                let response = try await request("command-\(terminal)-\(index)", command)
                XCTAssertTrue(response.ok, "\(command.type)")
            }
        }
        let confirmations = await harness.bridge.confirmations
        XCTAssertEqual(confirmations, [false, false, false, true, true, true])
        let commands = await harness.bridge.commands
        XCTAssertEqual(commands, [
            .actOnSuggestion(taskID: "A", suggestionID: "S", action: .start, start: RemoteSuggestionStart(settings: bypass)),
            .actOnSuggestion(taskID: "A", suggestionID: "S", action: .start, start: RemoteSuggestionStart()),
            .actOnSuggestion(taskID: "A", suggestionID: "S", action: .here),
            .chooseAnswer(taskID: "A", requestID: "toolu_1", choice: "1"),
            .runScheduledTask(scheduleID: "S1"),
            .setScheduledTaskEnabled(scheduleID: "S1", enabled: true),
            .answerApproval(taskID: "A", requestID: "toolu_1", answer: .allowForSession),
            .actOnSuggestion(taskID: "A", suggestionID: "S", action: .start,
                             start: RemoteSuggestionStart(settings: bypass, confirmed: true)),
            .actOnSuggestion(taskID: "A", suggestionID: "S", action: .start, start: RemoteSuggestionStart(confirmed: true)),
            .actOnSuggestion(taskID: "A", suggestionID: "S", action: .here),
            .chooseAnswer(taskID: "A", requestID: "toolu_1", choice: "1", mayElevate: true),
            .runScheduledTask(scheduleID: "S1", mayElevate: true),
            .setScheduledTaskEnabled(scheduleID: "S1", enabled: true, mayElevate: true)
        ])
        XCTAssertTrue(harness.audit.entries().contains { $0.type == "createTask" && $0.reason == "terminal" })
        await harness.server.shutdown(reason: "test")
    }

    func testCommandsAreRateLimited() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        for index in 0..<11 {
            await harness.send(#"{"id":"\#(index)","type":"stopTurn","taskId":"A"}"#, on: phone)
        }
        for index in 0..<5 {
            await harness.send(#"{"id":"read\#(index)","type":"markRead","taskId":"A"}"#, on: phone)
        }
        let lastRead = try await phone.response("read4").ok
        XCTAssertTrue(lastRead, "marks don't use up the commands")
        let awaited19 = try await phone.response("9").ok
        XCTAssertTrue(awaited19)
        let awaited20 = try await phone.response("10").error?.code
        XCTAssertEqual(awaited20, .rateLimited)
    }

    func testATasksFilesAreReadFromItsFoldersAndOutputsOnly() async throws {
        let files = try TaskFiles()
        defer { files.remove() }
        let clock = RemoteTestClock()
        let harness = try await ServerHarness(clock: clock)
        var snapshot = FakeBridge.snapshot
        snapshot.taskFiles = true
        await harness.bridge.setSnapshot(snapshot)
        let gone = files.root + "/outside/gone.pdf"
        await harness.bridge.setFiles(files.scope, outputs: [RemoteOutput(path: files.summary, name: "summary.pdf", writtenAt: 1),
                                                             RemoteOutput(path: gone, name: "gone.pdf")], for: "A")
        let phone = try await harness.authenticatedPhone()
        var sent = 0
        func ask(_ type: String, _ fields: String = "") async throws -> RemoteResponse {
            sent += 1
            clock.advance(by: 1)
            await harness.send(#"{"id":"r\#(sent)","type":"\#(type)"\#(fields)}"#, on: phone)
            return try await phone.response("r\(sent)")
        }
        func read(_ path: String, offset: Int = 0, task: String = "A") async throws -> RemoteResponse {
            try await ask("readFile", #","taskId":"\#(task)","path":"\#(path)","offset":\#(offset)"#)
        }

        let listed = try await ask("snapshot")
        XCTAssertEqual(listed.taskFiles, true)
        let outputs = try await ask("taskOutputs", #","taskId":"A""#)
        XCTAssertEqual(outputs.outputs, [RemoteOutput(path: files.summary, name: "summary.pdf", size: 9, writtenAt: 1),
                                         RemoteOutput(path: gone, name: "gone.pdf")], "A file that is gone has no size")
        let noTask = try await ask("taskOutputs", #","taskId":"Z""#)
        XCTAssertEqual(noTask.error?.code, .notFound)

        let notes = try await read("notes.txt")
        XCTAssertEqual(notes.data, Data("notes".utf8))
        XCTAssertEqual(notes.path, files.folder + "/notes.txt")
        XCTAssertEqual(notes.name, "notes.txt")
        XCTAssertEqual(notes.mediaType, "text/plain")
        XCTAssertEqual(notes.size, 5)
        XCTAssertEqual(notes.offset, 0)
        XCTAssertNotNil(notes.modifiedAt)
        let linked = try await read("latest.md")
        XCTAssertEqual(linked.path, files.folder + "/docs/report.md", "The path the Mac read")
        XCTAssertEqual(linked.name, "report.md")
        XCTAssertEqual(linked.mediaType, "text/markdown")
        let other = try await read(files.root + "/other/data.csv")
        XCTAssertEqual(other.mediaType, "text/csv")
        let output = try await read(files.summary)
        XCTAssertEqual(output.data, Data("%PDF-1.4\n".utf8))
        XCTAssertEqual(output.mediaType, "application/pdf")
        let rest = try await read("notes.txt", offset: 2)
        XCTAssertEqual(rest.data, Data("tes".utf8))
        XCTAssertEqual(rest.offset, 2)
        let past = try await read("notes.txt", offset: 6)
        XCTAssertEqual(past.error?.code, .badRequest)

        let refused = ["../outside/secret.txt", files.root + "/outside/secret.txt", "escape.txt", "docs", "pipe", "missing.txt",
                       files.root + "/project2/x.txt", "docs/../../outside/secret.txt", "/etc/passwd"]
        for path in refused {
            let answer = try await read(path)
            XCTAssertEqual(answer.error?.code, .notFound, path)
            XCTAssertNil(answer.data, path)
            let message = try XCTUnwrap(answer.error?.message)
            XCTAssertFalse(message.contains("/") || message.contains("secret"), message)
        }
        let otherTask = try await read("notes.txt", task: "Z")
        XCTAssertEqual(otherTask.error?.code, .notFound)

        let whole = Data(repeating: 7, count: RemoteProtocol.maxReadPartBytes + 10)
        try whole.write(to: URL(filePath: files.folder + "/build.bin"))
        let first = try await read("build.bin")
        let second = try await read("build.bin", offset: first.data?.count ?? 0)
        XCTAssertEqual((first.data ?? Data()) + (second.data ?? Data()), whole)
        try whole.write(to: URL(filePath: files.folder + "/skipped.bin"))
        let skipped = try await read("skipped.bin", offset: 1)
        XCTAssertEqual(skipped.offset, 1)
        XCTAssertEqual(skipped.data?.count, RemoteProtocol.maxReadPartBytes)

        let audit = harness.audit.entries().filter { $0.type == "readFile" }
        XCTAssertEqual(audit.map(\.file), ["notes.txt", "report.md", "data.csv", "summary.pdf", "notes.txt", "secret.txt",
                                           "escape.txt", "docs", "pipe", "missing.txt", "x.txt", "passwd", "build.bin",
                                           "skipped.bin"],
                       "By the file's name; the same refusal once; not for a task that is not there")
        XCTAssertEqual(audit.map(\.result), Array(repeating: "ok", count: 4) + ["badRequest"]
                       + Array(repeating: "notFound", count: 7) + ["ok", "ok"])
        XCTAssertTrue(audit.allSatisfy { $0.task == "A" && $0.device != nil })
        let log = try String(contentsOf: harness.auditURL, encoding: .utf8)
        XCTAssertFalse(log.contains("remote-files-") || log.contains("outside") || log.contains("project"), log)
    }

    func testFileReadsHaveAByteBudgetPerDevice() async throws {
        let files = try TaskFiles()
        defer { files.remove() }
        let large = files.folder + "/large.mov"
        XCTAssertTrue(FileManager.default.createFile(atPath: large, contents: nil))
        let handle = try FileHandle(forWritingTo: URL(filePath: large))
        try handle.truncate(atOffset: UInt64(RemoteProtocol.maxReadFileBytes))
        try handle.close()
        let clock = RemoteTestClock()
        let harness = try await ServerHarness(clock: clock)
        await harness.bridge.setFiles(files.scope, outputs: [], for: "A")
        let phone = try await harness.authenticatedPhone()
        let parts = RemoteProtocol.readFileBudgetBytes / RemoteProtocol.maxReadPartBytes
        var offset = 0
        func next(_ id: Int) async throws -> RemoteResponse {
            await harness.send(#"{"id":"b\#(id)","type":"readFile","taskId":"A","path":"large.mov","offset":\#(offset)}"#, on: phone)
            let response = try await phone.response("b\(id)")
            offset += response.data?.count ?? 0
            return response
        }
        for index in 0..<parts {
            let part = try await next(index)
            XCTAssertEqual(part.data?.count, RemoteProtocol.maxReadPartBytes, "Part \(index)")
        }
        let over = try await next(parts)
        XCTAssertEqual(over.error?.code, .rateLimited)
        XCTAssertEqual(offset, RemoteProtocol.readFileBudgetBytes)
        clock.advance(by: RemoteProtocol.readFileBudgetWindow / 4)
        let refilled = try await next(parts + 1)
        XCTAssertEqual(refilled.data?.count, RemoteProtocol.maxReadPartBytes, "A quarter of the window refills 8 MiB")
    }

    func testAFileIsReadInPartsUpTo100MiB() throws {
        let files = try TaskFiles()
        defer { files.remove() }
        let whole = Data((0..<(2 * RemoteProtocol.maxReadPartBytes + 1_234)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 12) })
        try whole.write(to: URL(filePath: files.folder + "/build.bin"))
        var joined = Data()
        var parts: [RemoteFilePart] = []
        while joined.count < whole.count {
            let part = try RemoteFileReader.read("build.bin", offset: joined.count, in: files.scope).get()
            XCTAssertLessThanOrEqual(part.data.count, RemoteProtocol.maxReadPartBytes)
            XCTAssertEqual(part.size, whole.count)
            parts.append(part)
            joined += part.data
        }
        XCTAssertEqual(joined, whole)
        XCTAssertEqual(parts.map(\.offset), [0, RemoteProtocol.maxReadPartBytes, 2 * RemoteProtocol.maxReadPartBytes])
        XCTAssertEqual(Set(parts.map(\.modifiedAt)).count, 1, "Unchanged between parts")
        XCTAssertEqual(parts.first?.mediaType, "application/octet-stream")
        XCTAssertEqual(try RemoteFileReader.read("build.bin", offset: whole.count, in: files.scope).get().data, Data())

        func sparse(_ name: String, size: Int) throws -> String {
            let path = files.folder + "/" + name
            XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: nil))
            let handle = try FileHandle(forWritingTo: URL(filePath: path))
            try handle.truncate(atOffset: UInt64(size))
            try handle.close()
            return path
        }
        let largest = try RemoteFileReader.read(sparse("largest.mov", size: RemoteProtocol.maxReadFileBytes), offset: 0,
                                                in: files.scope).get()
        XCTAssertEqual(largest.size, RemoteProtocol.maxReadFileBytes)
        XCTAssertEqual(largest.data.count, RemoteProtocol.maxReadPartBytes)
        XCTAssertEqual(largest.mediaType, "video/quicktime")
        let over = try sparse("over.mov", size: RemoteProtocol.maxReadFileBytes + 1)
        guard case let .failure(error) = RemoteFileReader.read(over, offset: 0, in: files.scope) else { return XCTFail("Read") }
        XCTAssertEqual(error.code, .tooLarge)
    }

    func testAFolderHoldingTheHomeFolderServesOnlyOutputs() throws {
        let files = try TaskFiles()
        defer { files.remove() }
        let home = files.folder
        func code(_ path: String, in scope: RemoteFileScope) -> RemoteErrorCode? {
            guard case let .failure(error) = RemoteFileReader.read(path, offset: 0, in: scope, home: home) else { return nil }
            return error.code
        }
        XCTAssertEqual(code("notes.txt", in: files.scope), .notFound, "The home folder itself")
        XCTAssertNil(code(files.root + "/other/data.csv", in: files.scope), "Another folder, beside the home folder")
        let above = RemoteFileScope(folder: URL(filePath: files.root, directoryHint: .isDirectory),
                                    outputs: [URL(filePath: files.summary)])
        XCTAssertEqual(code("outside/secret.txt", in: above), .notFound, "A folder above the home folder")
        XCTAssertNil(code(files.summary, in: above), "An output")
        func fromHome(_ path: String) -> RemoteErrorCode? {
            guard case let .failure(error) = RemoteFileReader.read(path, offset: 0, in: files.scope, home: files.root) else { return nil }
            return error.code
        }
        XCTAssertNil(fromHome("~/other/data.csv"), "Another folder of the task's, under the home folder")
        XCTAssertEqual(fromHome("~/outside/secret.txt"), .notFound, "Under the home folder, outside the task's folders")
        XCTAssertTrue(RemoteFileReader.isInside("/a/b/c", "/a/b"))
        XCTAssertFalse(RemoteFileReader.isInside("/a/bc", "/a/b"), "Whole path components")
        XCTAssertFalse(RemoteFileReader.isInside("/a/caf\u{E9}/x", "/a/cafe\u{301}"), "Byte for byte, not as Swift's strings compare")
        let dataForm = "/System/Volumes/Data" + files.folder
        if FileManager.default.fileExists(atPath: dataForm) {
            let aliased = RemoteFileScope(folder: URL(filePath: dataForm, directoryHint: .isDirectory))
            XCTAssertEqual(code(dataForm + "/notes.txt", in: aliased), .notFound, "The home folder by another path")
        }
    }

    func testAnOutputIsReadInItsOwnPlaceOnly() throws {
        let files = try TaskFiles()
        defer { files.remove() }
        let manager = FileManager.default
        try manager.createSymbolicLink(atPath: files.root + "/linked", withDestinationPath: "outside")
        let viaLink = files.root + "/linked/summary.pdf"
        let swapped = files.root + "/outside/report.txt"
        try manager.createSymbolicLink(atPath: swapped, withDestinationPath: "secret.txt")
        let scope = RemoteFileScope(folder: URL(filePath: files.folder, directoryHint: .isDirectory),
                                    outputs: [URL(filePath: viaLink), URL(filePath: swapped)])
        let served = try RemoteFileReader.read(viaLink, offset: 0, in: scope).get()
        XCTAssertEqual(served.path, files.summary)
        guard case let .failure(error) = RemoteFileReader.read(swapped, offset: 0, in: scope) else { return XCTFail("A link was followed") }
        XCTAssertEqual(error.code, .notFound)
        XCTAssertEqual(RemoteFileReader.sized([RemoteOutput(path: viaLink, name: "summary.pdf"),
                                               RemoteOutput(path: swapped, name: "report.txt")]).map(\.size),
                       [9, nil], "Sizes follow no link in an output's place either")
        XCTAssertTrue(RemoteFileReader.allowsPage(viaLink, in: scope))
        XCTAssertTrue(RemoteFileReader.allowsPage(files.summary, in: scope), "A page by the place `read` serves it from")
        XCTAssertFalse(RemoteFileReader.allowsPage(swapped, in: scope))
    }

    func testANamedFileIsReadWhereverItIsButNeverWhereKeysAreKept() throws {
        let files = try TaskFiles()
        defer { files.remove() }
        let manager = FileManager.default
        let home = files.root + "/home"
        for (path, text) in [("home/.ssh/id_ed25519", "key"), ("home/Library/Keychains/login.keychain-db", "keychain"),
                             ("home/.config/gh/hosts.yml", "token"), ("home/Documents/report.md", "# Report"),
                             ("elsewhere/plan.md", "# Plan"), ("elsewhere/unnamed.md", "# Unnamed")] {
            let url = URL(filePath: files.root + "/" + path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try manager.createSymbolicLink(atPath: files.root + "/elsewhere/key.md", withDestinationPath: home + "/.ssh/id_ed25519")
        try manager.createSymbolicLink(atPath: files.root + "/viahome", withDestinationPath: home)
        let written = ["~/Documents/report.md", "../elsewhere/plan.md", "~/.ssh/id_ed25519", "~/Library/Keychains/login.keychain-db",
                       "~/.config/gh/hosts.yml", files.root + "/elsewhere/key.md", files.root + "/viahome/.ssh/id_ed25519",
                       files.root + "/viahome/Documents/report.md"]
        let named = RemoteNamedFiles(written.compactMap { RemoteNamedFiles.path($0, folder: files.folder, home: home) })
        let scope = RemoteFileScope(folder: URL(filePath: files.folder, directoryHint: .isDirectory), named: named)
        func read(_ path: String, in scope: RemoteFileScope = scope) -> Result<RemoteFilePart, RemoteError> {
            RemoteFileReader.read(path, offset: 0, in: scope, home: home)
        }

        XCTAssertEqual(try read("~/Documents/report.md").get().data, Data("# Report".utf8))
        XCTAssertEqual(try read(home + "/Documents/report.md").get().path, home + "/Documents/report.md")
        XCTAssertEqual(try read("../elsewhere/plan.md").get().path, files.root + "/elsewhere/plan.md", "As written, relative")
        XCTAssertEqual(try read(files.root + "/elsewhere/plan.md").get().data, Data("# Plan".utf8))
        XCTAssertTrue(files.root.hasPrefix("/private/var/"))
        XCTAssertEqual(try read(String(files.root.dropFirst("/private".count)) + "/elsewhere/plan.md").get().data, Data("# Plan".utf8))
        XCTAssertEqual(try read(files.root + "/viahome/Documents/report.md").get().path, home + "/Documents/report.md",
                       "Through a folder that is a link, read where it leads")
        XCTAssertTrue(RemoteFileReader.allowsPage(files.root + "/elsewhere/plan.md", in: scope, home: home))
        for refused in ["~/.ssh/id_ed25519", "~/Library/Keychains/login.keychain-db", "~/.config/gh/hosts.yml",
                        files.root + "/elsewhere/key.md", files.root + "/viahome/.ssh/id_ed25519",
                        files.root + "/elsewhere/unnamed.md", files.root + "/outside/secret.txt", "~/Documents/missing.md"] {
            guard case let .failure(error) = read(refused) else { XCTFail("Served \(refused)"); continue }
            XCTAssertEqual(error.code, .notFound, refused)
            XCTAssertFalse(RemoteFileReader.allowsPage(RemoteFileReader.lexical(refused.replacing("~", with: home, maxReplacements: 1)),
                                                       in: scope, home: home), refused)
        }
        let key = try FileHandle(forReadingFrom: URL(filePath: home + "/.ssh/id_ed25519"))
        defer { try? key.close() }
        let byDescriptor = RemoteFileScope(folder: URL(filePath: files.folder, directoryHint: .isDirectory),
                                           named: RemoteNamedFiles(["/dev/fd/\(key.fileDescriptor)"]))
        guard case .failure = read("/dev/fd/\(key.fileDescriptor)", in: byDescriptor) else { return XCTFail("Read through /dev/fd") }

        let atHome = RemoteFileScope(folder: URL(filePath: home, directoryHint: .isDirectory), named: named)
        XCTAssertEqual(try read("Documents/report.md", in: atHome).get().data, Data("# Report".utf8))
        guard case .failure = read(files.root + "/elsewhere/unnamed.md", in: atHome) else { return XCTFail("Not named") }

        for withheld in ["/Users/me/.ssh/id_rsa", "/Users/me/.netrc", "/Users/me/.yardlet/remote/devices.json",
                         "/Users/me/Library/Application Support/Google/Chrome/Default/Cookies",
                         "/System/Volumes/Data/Users/me/.aws/credentials", "/private/var/folders/ab/cd1234/C/com.example/x",
                         "/private/var/folders/ab/cd1234/0/com.apple.notificationcenter/db", "/private/var/folders/ab/x",
                         "/Library/Keychains/System.keychain"] {
            XCTAssertTrue(RemoteFileReader.isWithheld(withheld, home: "/Users/me"), withheld)
        }
        for open in ["/Users/me/Documents/.notes/today.md", "/Users/me/work/app/.env.example", "/Users/me/Downloads/a.pdf",
                     "/private/var/folders/ab/cd1234/T/report.md", "/private/tmp/claude-501/scratchpad/report.md",
                     "/Users/other/Library-notes.md", "/Users/me"] {
            XCTAssertFalse(RemoteFileReader.isWithheld(open, home: "/Users/me"), open)
        }
    }

    func testARelativePathStaysInsideTheTasksFolder() throws {
        let files = try TaskFiles()
        defer { files.remove() }
        let manager = FileManager.default
        try manager.createSymbolicLink(atPath: files.folder + "/away", withDestinationPath: "../outside")
        try manager.createSymbolicLink(atPath: files.folder + "/dangling", withDestinationPath: "../outside/gone.txt")
        try manager.createSymbolicLink(atPath: files.folder + "/here", withDestinationPath: "docs")
        let folder = URL(filePath: files.folder, directoryHint: .isDirectory)
        func relative(_ path: String) -> String? { RemoteFileReader.relativePath(path, in: folder) }

        XCTAssertEqual(relative("docs/report.md"), "docs/report.md")
        XCTAssertEqual(relative(files.folder + "/docs/report.md"), "docs/report.md")
        XCTAssertEqual(relative("latest.md"), "docs/report.md", "A link that stays inside")
        XCTAssertEqual(relative("deleted.txt"), "deleted.txt", "A file that is not there")
        XCTAssertEqual(relative("gone/with/its/folders.txt"), "gone/with/its/folders.txt")
        XCTAssertEqual(relative("here/new.txt"), "docs/new.txt", "Through a link that stays inside")
        for outside in ["escape.txt", "away/secret.txt", "away/deleted.txt", "away/gone/deleted.txt", "dangling", "docs/../notes.txt",
                        "", ".", files.folder, files.root + "/project2/x.txt", files.root + "/outside/secret.txt"] {
            XCTAssertNil(relative(outside), outside)
        }
        XCTAssertNil(RemoteFileReader.relativePath("notes.txt", in: folder, home: files.folder), "The home folder itself")
        XCTAssertNil(RemoteFileReader.relativePath(files.folder + "/notes.txt", in: URL(filePath: files.root, directoryHint: .isDirectory),
                                                   home: files.folder), "A folder above the home folder")
    }

    func testAWritePathIsBelowTheTasksFolderByItsTextAlone() throws {
        let posix = PathRules.posix.comparingBytes
        func posixPath(_ path: String, in folder: String = "/work/app", home: String = "/Users/me") -> String? {
            RemoteFileReader.writePath(path, in: folder, home: home, rules: posix)
        }
        XCTAssertEqual(posixPath("Sources/main.swift"), "Sources/main.swift")
        XCTAssertEqual(posixPath("caf\u{E9}.md"), "caf\u{E9}.md")
        for path in ["", "/work/app/main.swift", "~/main.swift", "~", "../app/main.swift", "Sources/../main.swift",
                     "./main.swift", "Sources//main.swift", "Sources/", ".", "a\u{0}b"] {
            XCTAssertNil(posixPath(path), path)
        }
        XCTAssertNil(posixPath("main.swift", in: "/Users"), "A folder holding the home folder")
        XCTAssertNil(posixPath("main.swift", in: "/Users/me"), "The home folder itself")
        XCTAssertEqual(posixPath("main.swift", in: "/Users/me/app"), "main.swift")
        XCTAssertNil(posixPath("main.swift", in: "work/app"), "A folder that is not absolute")
        XCTAssertEqual(posixPath("x", in: "/Users/cafe\u{301}", home: "/Users/caf\u{E9}"), "x")
        XCTAssertTrue(RemoteFileReader.rules.comparesBytes)

        let windows = PathRules.windows.comparingBytes
        func windowsPath(_ path: String, in folder: String = "C:\\Users\\me\\app", home: String = "C:\\Users\\me") -> String? {
            RemoteFileReader.writePath(path, in: folder, home: home, rules: windows)
        }
        XCTAssertEqual(windowsPath("Sources\\main.swift"), "Sources/main.swift")
        XCTAssertEqual(windowsPath("Sources/main.swift"), "Sources/main.swift")
        for path in ["C:\\Users\\me\\app\\main.swift", "\\main.swift", "C:main.swift", "\\\\server\\share\\x", "..\\app\\x",
                     "Sources\\..\\x", "~\\x", "NUL", "Sources\\con.txt", "notes.", "notes ", "Sources\\\\x"] {
            XCTAssertNil(windowsPath(path), path)
        }
        XCTAssertNil(windowsPath("x", in: "c:\\USERS"), "A folder holding the home folder, in another case")
        XCTAssertNil(windowsPath("x", in: "\\\\?\\C:\\Users\\Me"), "The home folder in its long form")
        XCTAssertEqual(windowsPath("x", in: "\\\\server\\share\\app"), "x")
        XCTAssertEqual(windowsPath("x", in: "D:\\Users\\me"), "x", "Another drive")
        XCTAssertEqual(windowsPath("x", in: "C:\\Users\\e\u{301}", home: "C:\\Users\\\u{E9}"), "x", "Composition kept, as NTFS keeps it")
    }

    func testAWriteTargetIsARegularFileOfTheWorkingFolderWithNoLink() throws {
        let files = try TaskFiles()
        defer { files.remove() }
        try FileManager.default.createSymbolicLink(atPath: files.folder + "/away", withDestinationPath: "../outside")
        try FileManager.default.createSymbolicLink(atPath: files.folder + "/here", withDestinationPath: "docs")
        func code(_ path: String, home: String = NSHomeDirectory()) -> RemoteErrorCode? {
            guard case let .failure(error) = RemoteFileReader.writeTarget(path, in: files.scope, home: home) else { return nil }
            return error.code
        }
        XCTAssertEqual(try RemoteFileReader.writeTarget("docs/report.md", in: files.scope).get(),
                       RemoteFileWriteTarget(folder: URL(filePath: files.folder, directoryHint: .isDirectory), path: "docs/report.md"))
        for path in ["escape.txt", "latest.md", "away/secret.txt", "here/report.md", "docs", "pipe", "missing.txt",
                     files.folder + "/notes.txt", files.root + "/other/data.csv", files.summary, "../outside/secret.txt"] {
            XCTAssertEqual(code(path), .notAllowed, path)
        }
        XCTAssertEqual(code("notes.txt", home: files.folder), .notAllowed, "The home folder")
        XCTAssertEqual(code("notes.txt", home: files.folder + "/docs"), .notAllowed, "A folder holding the home folder")
        XCTAssertEqual(code(""), .badRequest)
    }

    func testAWorkspaceFileIsWrittenOnlyWithTheDevicesWriteFilesPermission() async throws {
        let harness = try await ServerHarness()
        var snapshot = FakeBridge.snapshot
        snapshot.workspaceFileWrites = true
        await harness.bridge.setSnapshot(snapshot)
        let phone = try await harness.authenticatedPhone()
        let connection = try XCTUnwrap(phone.id)
        let devices = await harness.devices.all()
        let device = try XCTUnwrap(devices.first)
        var sent = 0
        func ask(_ request: RemoteRequest) async throws -> RemoteResponse {
            sent += 1
            await harness.server.receive(RemoteRequestEnvelope(id: "w\(sent)", request: request).encoded(), on: connection)
            return try await phone.response("w\(sent)")
        }
        let withoutListing = try await ask(.snapshot)
        XCTAssertNil(withoutListing.workspaceFileWrites, "Not without workspaceFiles")
        snapshot.taskFiles = true
        await harness.bridge.setSnapshot(snapshot)
        let listed = try await ask(.snapshot)
        XCTAssertEqual(listed.workspaceFiles, true)
        XCTAssertEqual(listed.workspaceFileWrites, true)

        let write = RemoteRequest.writeFile(taskID: "A", path: "Sources/secret-name.swift", data: Data("secret contents".utf8),
                                            sha256: String(repeating: "0", count: 64))
        let refused = try await ask(write)
        XCTAssertEqual(refused.error?.code, .notAllowed)
        XCTAssertEqual(refused.error?.reason, .fileWrites)
        let none = await harness.bridge.writes
        XCTAssertTrue(none.isEmpty, "The bridge is not asked")
        try await harness.server.setPermission(.fileWrites, allowed: true, for: device.id)
        let saved = try await ask(write)
        XCTAssertTrue(saved.ok)
        await harness.bridge.failNext(RemoteError(.notAllowed, "Changed", reason: .fileChanged))
        let changed = try await ask(write)
        XCTAssertEqual(changed.error?.reason, .fileChanged)
        let writes = await harness.bridge.writes
        XCTAssertEqual(writes.map(\.path), ["Sources/secret-name.swift", "Sources/secret-name.swift"])
        XCTAssertEqual(writes.map(\.permitHeld), [true, true])
        let permits = await harness.server.fileWritePermits[connection] ?? [:]
        XCTAssertTrue(permits.isEmpty, "A write's permit goes with its answer")

        let audit = harness.audit.entries().filter { $0.type == "writeFile" }
        XCTAssertEqual(audit.map(\.result), ["notAllowed", "ok", "notAllowed"])
        XCTAssertTrue(audit.allSatisfy { $0.task == "A" && $0.file == nil && $0.byteCount == nil && $0.device == device.id }, "\(audit)")
        let log = try String(contentsOf: harness.auditURL, encoding: .utf8)
        XCTAssertFalse(log.contains("secret"), log)
    }

    func testAWatchedTabsFramesWaitForTheirAcknowledgementAndStopWithTheWatch() async throws {
        let clock = RemoteTestClock()
        let harness = try await ServerHarness(clock: clock)
        let phone = try await harness.authenticatedPhone()
        await harness.send(#"{"id":"1","type":"watchTab","taskId":"A","maxWidth":640}"#, on: phone)
        let watching = try await phone.response("1")
        XCTAssertEqual(watching.tabId, "T1", "the panel's front tab when none is named")
        XCTAssertEqual(watching.tabs?.map(\.tabId), ["T1", "T2"])
        let watched = await harness.bridge.watchedTabs
        XCTAssertEqual(watched, [RemoteTabWatch(taskID: "A", tabID: "T1")])
        let first = try await phone.event(.tabFrame)
        XCTAssertEqual(first.frame, 1)
        XCTAssertEqual(first.image, Data("one".utf8))
        XCTAssertEqual(first.width, 640)
        XCTAssertEqual(first.viewportWidth, 1280)

        await harness.bridge.setPicture(Data("two".utf8))
        await harness.bridge.signal(.tabPainted(taskID: "A", tabID: "T1"))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(phone.events(.tabFrame).count, 1)
        let capturedBeforeAck = await harness.bridge.captures
        XCTAssertEqual(capturedBeforeAck, 1)
        await harness.send(#"{"id":"2","type":"tabFrameAck","taskId":"A","tabId":"T1","frame":1}"#, on: phone)
        let second = try await phone.event(.tabFrame, after: first.seq ?? 0)
        XCTAssertEqual(second.frame, 2)
        XCTAssertEqual(second.image, Data("two".utf8))

        await harness.send(#"{"id":"3","type":"tabFrameAck","taskId":"A","tabId":"T1","frame":2}"#, on: phone)
        let bytesBefore = phone.sentBytes
        let looksBefore = await harness.bridge.captures
        let started = Date()
        for _ in 0..<20 {
            await harness.bridge.signal(.tabPainted(taskID: "A", tabID: "T1"))
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(phone.events(.tabFrame).count, 2)
        let looks = await harness.bridge.captures - looksBefore
        XCTAssertLessThanOrEqual(looks, Int(Date().timeIntervalSince(started) / 0.08) + 3,
                                 "a tab drawing the same picture is not looked at on every draw")
        XCTAssertLessThan(looks, 20)
        XCTAssertLessThan(phone.sentBytes - bytesBefore, 2_000, "nothing but acknowledgements' answers went out")

        await harness.send(#"{"id":"4","type":"tabInput","taskId":"A","tabId":"T2","input":{"kind":"click","x":10,"y":10}}"#,
                           on: phone)
        let notWatched = try await phone.response("4").error?.code
        XCTAssertEqual(notWatched, .notAllowed)
        await harness.send(#"{"id":"5","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"click"}}"#, on: phone)
        let pointless = try await phone.response("5").error?.code
        XCTAssertEqual(pointless, .badRequest)
        await harness.send(#"{"id":"6","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"text","text":"hunter2-secret"}}"#,
                           on: phone)
        let typed = try await phone.response("6").ok
        XCTAssertTrue(typed)
        let inputs = await harness.bridge.tabInputs
        XCTAssertEqual(inputs, [.text("hunter2-secret")])

        let audit = harness.audit.entries().filter { $0.type == "tabInput" || $0.type == "watchTab" }
        XCTAssertEqual(audit.map(\.type), ["watchTab", "tabInput", "tabInput", "tabInput"])
        XCTAssertEqual(audit.map(\.input), [nil, "click", "click", "text"])
        XCTAssertEqual(audit.map(\.result), ["ok", "notAllowed", "badRequest", "ok"])
        let inputPermits = await harness.bridge.inputPermits
        let permit = try XCTUnwrap(inputPermits.last)
        await harness.bridge.signal(.tabCopied(taskID: "A", tabID: "T1", text: "sk-live-copied", permit: UUID()))
        await harness.bridge.signal(.tabCopied(taskID: "A", tabID: "T1", text: "sk-live-copied", permit: permit))
        let copied = try await phone.event(.tabCopied)
        XCTAssertEqual([copied.taskId, copied.tabId, copied.text], ["A", "T1", "sk-live-copied"])
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(phone.events(.tabCopied).count, 1, "another watch's copy does not come here")
        XCTAssertEqual(harness.audit.entries().filter { $0.type == "tabCopied" }.map(\.result), ["ok"])

        let log = try String(contentsOf: harness.auditURL, encoding: .utf8)
        XCTAssertFalse(log.contains("hunter2"), "what was typed is never logged")
        XCTAssertFalse(log.contains("sk-live-copied"), "nor what was copied")

        await harness.bridge.setTabs([RemoteBrowserTab(tabId: "T2", title: "Docs", active: true)])
        await harness.bridge.signal(.browserTabs("A"))
        let changed = try await phone.event(.browserTabsChanged)
        XCTAssertEqual(changed.tabs?.map(\.tabId), ["T2"])
        try await waitUntilAsync { await harness.bridge.watchedTabs == [RemoteTabWatch(taskID: "A", tabID: nil)] }

        for index in 0..<40 {
            await harness.send(#"{"id":"ack\#(index)","type":"tabFrameAck","taskId":"A","tabId":"T2","frame":9}"#, on: phone)
        }
        let lastAck = try await phone.response("ack39").ok
        XCTAssertTrue(lastAck)
        await harness.send(#"{"id":"7","type":"markRead","taskId":"B"}"#, on: phone)
        let marked = try await phone.response("7").ok
        XCTAssertTrue(marked)

        await harness.send(#"{"id":"8","type":"watchTab","taskId":"A","tabId":"T2"}"#, on: phone)
        _ = try await phone.response("8")
        try await waitUntilAsync { await harness.bridge.watchedTabs == [RemoteTabWatch(taskID: "A", tabID: "T2")] }
        await harness.send(#"{"id":"9","type":"unwatchTab","taskId":"A"}"#, on: phone)
        _ = try await phone.response("9")
        try await waitUntilAsync { await harness.bridge.watchedTabs.isEmpty }
        let framesBefore = phone.events(.tabFrame).count
        await harness.bridge.signal(.tabPainted(taskID: "A", tabID: "T2"))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(phone.events(.tabFrame).count, framesBefore, "no frames once the tab is let go")

        await harness.bridge.setTabs([RemoteBrowserTab(tabId: "T2", title: "Docs", active: true)])
        await harness.bridge.setPicture(Data("three".utf8))
        await harness.send(#"{"id":"w1","type":"watchTab","taskId":"A","tabId":"T2"}"#, on: phone)
        _ = try await phone.response("w1")
        let third = try await phone.event(.tabFrame, after: second.seq ?? 0)
        await harness.bridge.setPicture(Data("four".utf8))
        for index in 0..<3 {
            await harness.send(#"{"id":"rw\#(index)","type":"watchTab","taskId":"A","tabId":"T2"}"#, on: phone)
            _ = try await phone.response("rw\(index)")
            await harness.bridge.signal(.tabPainted(taskID: "A", tabID: "T2"))
        }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(phone.events(.tabFrame).last?.frame, third.frame, "no frame before the last is acknowledged")
        await harness.send(#"{"id":"a3","type":"tabFrameAck","taskId":"A","tabId":"T2","frame":\#(third.frame ?? 0)}"#, on: phone)
        let fourth = try await phone.event(.tabFrame, after: third.seq ?? 0)
        XCTAssertEqual(fourth.image, Data("four".utf8))
        await harness.send(#"{"id":"a4","type":"tabFrameAck","taskId":"A","tabId":"T2","frame":\#(fourth.frame ?? 0)}"#, on: phone)

        await harness.bridge.setDelays(input: .seconds(2))
        let reached = await harness.bridge.tabInputs.count
        await harness.send(#"{"id":"slow","type":"tabInput","taskId":"A","tabId":"T2","input":{"kind":"text","text":"abc"}}"#,
                           on: phone)
        try await waitUntilAsync { await harness.bridge.tabInputs.count == reached + 1 }
        await harness.send(#"{"id":"stop","type":"unwatchTab","taskId":"A"}"#, on: phone)
        let stopped = try await phone.response("stop", timeout: 1).ok
        XCTAssertTrue(stopped, "answered while the input was still under way")
        _ = try await phone.response("slow")
        let permits = await harness.bridge.permitsAtEnd
        XCTAssertEqual(permits.count, reached + 1)
        XCTAssertEqual(permits.last, false, "the input saw its watch end")
        await harness.bridge.setDelays()
        await harness.send(#"{"id":"after","type":"tabInput","taskId":"A","tabId":"T2","input":{"kind":"text","text":"x"}}"#,
                           on: phone)
        let after = try await phone.response("after").error?.code
        XCTAssertEqual(after, .notAllowed)
        let reachedAfter = await harness.bridge.tabInputs.count
        XCTAssertEqual(reachedAfter, reached + 1)

        await harness.send(#"{"id":"vp","type":"watchTab","taskId":"A","tabId":"T2","viewport":{"width":390,"height":844,"mobile":true}}"#,
                           on: phone)
        _ = try await phone.response("vp")
        try await waitUntilAsync {
            await harness.bridge.watchedTabs == [RemoteTabWatch(taskID: "A", tabID: "T2",
                                                                viewport: RemoteTabViewport(width: 390, height: 844, mobile: true))]
        }
        await harness.send(#"{"id":"vp2","type":"watchTab","taskId":"A","viewport":{"width":5000,"height":844}}"#, on: phone)
        let tooWide = try await phone.response("vp2").error?.code
        XCTAssertEqual(tooWide, .badRequest)

        clock.advance(by: 1)
        await harness.bridge.setTabs([RemoteBrowserTab(tabId: "T1", title: "Meet", active: true),
                                      RemoteBrowserTab(tabId: "T2", title: "Docs")])
        await harness.send(#"{"id":"wp","type":"watchTab","taskId":"A","tabId":"T1"}"#, on: phone)
        _ = try await phone.response("wp")
        func answer(_ id: String, task: String = "A", tab: String = "T1", prompt: Int = 7, _ given: String = "allow") async {
            await harness.send(#"{"id":"\#(id)","type":"answerTabPermission","taskId":"\#(task)","tabId":"\#(tab)","prompt":\#(prompt),"answer":"\#(given)"}"#,
                               on: phone)
        }
        await answer("p1", tab: "T2")
        let otherTab = try await phone.response("p1").error?.code
        XCTAssertEqual(otherTab, .notAllowed, "a tab the connection does not watch")
        await answer("p2", task: "B")
        let otherTask = try await phone.response("p2").error?.code
        XCTAssertEqual(otherTask, .notAllowed, "a task the connection does not watch")
        await answer("p3", "maybe")
        let unknown = try await phone.response("p3").error?.code
        XCTAssertEqual(unknown, .badRequest)
        await answer("p4")
        let allowed = try await phone.response("p4").ok
        XCTAssertTrue(allowed)
        await answer("p5", "block")
        let stale = try await phone.response("p5").error?.code
        XCTAssertEqual(stale, .notFound, "the prompt answered is no longer up")
        let permissionAnswers = await harness.bridge.permissionAnswers
        XCTAssertEqual(permissionAnswers, [.allow])
        let answers = harness.audit.entries().filter { $0.type == "answerTabPermission" }
        XCTAssertEqual(answers.map(\.result), ["notAllowed", "notAllowed", "ok", "notFound"])
        XCTAssertEqual(answers.map(\.input), ["allow", "allow", "allow", "block"])
        XCTAssertEqual(answers[2].origin, "https://meet.google.com")
        XCTAssertEqual(answers[2].permissions, ["camera", "microphone"])
        XCTAssertEqual(answers.compactMap(\.origin).count, 1, "nothing of a prompt that was not answered")

        await harness.send(#"{"id":"10","type":"watchTab","taskId":"A","tabId":"T9"}"#, on: phone)
        let missing = try await phone.response("10").error?.code
        XCTAssertEqual(missing, .notFound)
        await harness.send(#"{"id":"11","type":"watchTab","taskId":"A","tabId":"T2"}"#, on: phone)
        _ = try await phone.response("11")
        try await waitUntilAsync { await !harness.bridge.watchedTabs.isEmpty }
        await harness.server.closed(try XCTUnwrap(phone.id))
        try await waitUntilAsync { await harness.bridge.watchedTabs.isEmpty }
        XCTAssertEqual(harness.audit.entries().filter { $0.type == "watchTab" && $0.task == "A" && $0.result == "ok" }.count, 1)
    }

    func testAListWatchFollowsTheTabsWithoutWatchingOne() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        await harness.send(#"{"id":"1","type":"watchTab","taskId":"A","listOnly":true}"#, on: phone)
        let listing = try await phone.response("1")
        XCTAssertNil(listing.tabId)
        XCTAssertEqual(listing.tabs?.map(\.tabId), ["T1", "T2"])
        let unopened = await harness.bridge.unopenedLists
        XCTAssertEqual(unopened, 1)
        try await waitUntilAsync { await harness.bridge.watchedTabs == [RemoteTabWatch(taskID: "A", tabID: nil)] }
        await harness.bridge.signal(.tabPainted(taskID: "A", tabID: "T1"))
        await harness.bridge.setTabs([RemoteBrowserTab(tabId: "T3", title: "Queue", active: true)])
        await harness.bridge.signal(.browserTabs("A"))
        let changed = try await phone.event(.browserTabsChanged)
        XCTAssertEqual(changed.tabs?.map(\.tabId), ["T3"])
        let unopenedAgain = await harness.bridge.unopenedLists
        XCTAssertEqual(unopenedAgain, 2, "its changes are read without opening saved tabs too")
        let looks = await harness.bridge.captures
        XCTAssertEqual(looks, 0, "a list watch pictures nothing")
        XCTAssertTrue(phone.events(.tabFrame).isEmpty)
        await harness.send(#"{"id":"2","type":"tabInput","taskId":"A","tabId":"T3","input":{"kind":"text","text":"x"}}"#,
                           on: phone)
        let input = try await phone.response("2").error?.code
        XCTAssertEqual(input, .notAllowed, "a list watch takes no input")
        await harness.send(#"{"id":"3","type":"answerTabPermission","taskId":"A","tabId":"T3","prompt":7,"answer":"allow"}"#,
                           on: phone)
        let answered = try await phone.response("3").error?.code
        XCTAssertEqual(answered, .notAllowed, "nor answers a site's permission prompt")
        await harness.send(#"{"id":"4","type":"takeTabControl","taskId":"A","tabId":"T3"}"#, on: phone)
        let taken = try await phone.response("4").error?.code
        XCTAssertEqual(taken, .notAllowed, "nor takes a tab from the agent")
        let inputs = await harness.bridge.tabInputs
        XCTAssertTrue(inputs.isEmpty)
    }

    private func waitUntilAsync(_ condition: () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(testWaitLimitSeconds)
        while await !condition() {
            guard Date() < deadline else { return XCTFail("Condition not met in time", file: file, line: line) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testWaitingInputIsBoundedAndARemovedDeviceEndsItsInput() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        await harness.send(#"{"id":"w","type":"watchTab","taskId":"A"}"#, on: phone)
        _ = try await phone.response("w")
        await harness.bridge.setDelays(input: .seconds(3))
        for index in 0...RemoteProtocol.maxPendingTabInputs {
            await harness.send(#"{"id":"i\#(index)","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"click","x":1,"y":1}}"#,
                               on: phone)
        }
        let over = try await phone.response("i\(RemoteProtocol.maxPendingTabInputs)").error?.code
        XCTAssertEqual(over, .rateLimited, "past the input that may wait")
        try await waitUntilAsync { await harness.bridge.tabInputs.count == 1 }
        let devices = await harness.devices.all()
        let device = try XCTUnwrap(devices.first?.id)
        try await harness.server.revoke(device)
        try await waitUntilAsync { await harness.bridge.permitsAtEnd.count == 1 }
        let permits = await harness.bridge.permitsAtEnd
        XCTAssertEqual(permits, [false], "the removed device's input saw its watch end")
        let reached = await harness.bridge.tabInputs.count
        XCTAssertEqual(reached, 1, "nothing queued behind it went on")
    }

    func testCancellingAPrintDoesNotWaitBehindTheInputThePrintHolds() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        await harness.send(#"{"id":"w","type":"watchTab","taskId":"A"}"#, on: phone)
        _ = try await phone.response("w")
        await harness.bridge.setDelays(input: .seconds(3))
        await harness.send(#"{"id":"i","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"click","x":1,"y":1}}"#, on: phone)
        try await waitUntilAsync { await harness.bridge.tabInputs.count == 1 }
        await harness.send(#"{"id":"c","type":"cancelTabPrint","taskId":"A","tabId":"T1"}"#, on: phone)
        let cancelled = try await phone.response("c")
        XCTAssertNil(cancelled.error)
        let cancels = await harness.bridge.printCancels
        XCTAssertEqual(cancels, 1)
        let finished = await harness.bridge.permitsAtEnd
        XCTAssertEqual(finished, [], "the click was still held when the cancel went")
    }

    func testConsecutiveScrollsQueuedBehindSlowInputMerge() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        await harness.send(#"{"id":"w","type":"watchTab","taskId":"A"}"#, on: phone)
        _ = try await phone.response("w")
        await harness.bridge.setDelays(input: .seconds(2))

        await harness.send(#"{"id":"c","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"click","x":1,"y":1}}"#, on: phone)
        await harness.send(#"{"id":"s1","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"scroll","x":5,"y":5,"deltaX":0,"deltaY":10}}"#, on: phone)
        await harness.send(#"{"id":"s2","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"scroll","x":5,"y":5,"deltaX":0,"deltaY":20}}"#, on: phone)
        await harness.send(#"{"id":"s3","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"scroll","x":5,"y":5,"deltaX":0,"deltaY":30}}"#, on: phone)

        try await waitUntilAsync { await harness.bridge.tabInputs.count == 2 }
        let s1 = try await phone.response("s1")
        let s2 = try await phone.response("s2")
        let s3 = try await phone.response("s3")
        XCTAssertTrue(s1.ok, "original scroll answered with the bridge result")
        XCTAssertTrue(s2.ok, "merged scroll answered with the bridge result")
        XCTAssertTrue(s3.ok)
        let inputs = await harness.bridge.tabInputs
        XCTAssertEqual(inputs.count, 2, "three scrolls merged into one")
        XCTAssertEqual(inputs[0].kind, .click)
        XCTAssertEqual(inputs[1].kind, .scroll)
        XCTAssertEqual(inputs[1].deltaY, 60, "deltas added up: 10 + 20 + 30")
    }

    func testNonScrollInputBreaksScrollMerge() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        await harness.send(#"{"id":"w","type":"watchTab","taskId":"A"}"#, on: phone)
        _ = try await phone.response("w")
        await harness.bridge.setDelays(input: .milliseconds(500))

        await harness.send(#"{"id":"slow","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"click","x":1,"y":1}}"#, on: phone)
        await harness.send(#"{"id":"s1","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"scroll","x":5,"y":5,"deltaX":0,"deltaY":10}}"#, on: phone)
        await harness.send(#"{"id":"s2","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"scroll","x":5,"y":5,"deltaX":0,"deltaY":20}}"#, on: phone)
        await harness.send(#"{"id":"c","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"click","x":2,"y":2}}"#, on: phone)
        await harness.send(#"{"id":"s3","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"scroll","x":5,"y":5,"deltaX":0,"deltaY":30}}"#, on: phone)
        await harness.send(#"{"id":"s4","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"scroll","x":5,"y":5,"deltaX":0,"deltaY":40}}"#, on: phone)

        let slow = try await phone.response("slow")
        let s1 = try await phone.response("s1")
        let s2 = try await phone.response("s2")
        let c = try await phone.response("c")
        let s3 = try await phone.response("s3")
        let s4 = try await phone.response("s4")
        XCTAssertTrue(slow.ok)
        XCTAssertTrue(s1.ok, "original scroll ok")
        XCTAssertTrue(s2.ok, "merged scroll ok")
        XCTAssertTrue(c.ok)
        XCTAssertTrue(s3.ok, "second group original ok")
        XCTAssertTrue(s4.ok, "second group merged ok")
        let inputs = await harness.bridge.tabInputs
        XCTAssertEqual(inputs.count, 4)
        XCTAssertEqual(inputs[0].kind, .click)
        XCTAssertEqual(inputs[1].kind, .scroll)
        XCTAssertEqual(inputs[1].deltaY, 30, "s1 + s2 merged: 10 + 20")
        XCTAssertEqual(inputs[2].kind, .click, "click boundary kept")
        XCTAssertEqual(inputs[3].kind, .scroll)
        XCTAssertEqual(inputs[3].deltaY, 70, "s3 + s4 merged: 30 + 40")
    }

    func testTabSwitchClearsScrollSlot() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        await harness.send(#"{"id":"w","type":"watchTab","taskId":"A","tabId":"T1"}"#, on: phone)
        _ = try await phone.response("w")
        await harness.bridge.setDelays(input: .seconds(1))

        await harness.send(#"{"id":"c","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"click","x":1,"y":1}}"#, on: phone)
        await harness.send(#"{"id":"s1","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"scroll","x":5,"y":5,"deltaX":0,"deltaY":100}}"#, on: phone)

        await harness.bridge.setTabs([RemoteBrowserTab(tabId: "T1"), RemoteBrowserTab(tabId: "T2")])
        await harness.send(#"{"id":"w2","type":"watchTab","taskId":"A","tabId":"T2"}"#, on: phone)
        _ = try await phone.response("w2")

        await harness.send(#"{"id":"s2","type":"tabInput","taskId":"A","tabId":"T2","input":{"kind":"scroll","x":5,"y":5,"deltaX":0,"deltaY":50}}"#, on: phone)

        try await waitUntilAsync { await harness.bridge.tabInputs.count >= 2 }
        let inputs = await harness.bridge.tabInputs
        let scrolls = inputs.filter { $0.kind == .scroll }
        XCTAssertTrue(scrolls.contains { $0.deltaY == 50 }, "the new tab got its own scroll")
    }

    func testTabFrameAckExemptionFromRateLimit() async throws {
        let clock = RemoteTestClock()
        let harness = try await ServerHarness(clock: clock)
        let phone = try await harness.authenticatedPhone()
        await harness.send(#"{"id":"w","type":"watchTab","taskId":"A","tabId":"T1","framesInFlight":2}"#, on: phone)
        _ = try await phone.response("w")

        var lastFrame = try await phone.event(.tabFrame)
        for i in 1...65 {
            let f = lastFrame.frame!
            await harness.send(#"{"id":"a\#(i)","type":"tabFrameAck","taskId":"A","tabId":"T1","frame":\#(f)}"#, on: phone)
            await harness.bridge.setPicture(Data("p\(i)".utf8))
            await harness.bridge.signal(.tabPainted(taskID: "A", tabID: "T1"))
            lastFrame = try await phone.event(.tabFrame, after: lastFrame.seq ?? 0)
        }
        await harness.send(#"{"id":"scroll","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"scroll","x":5,"y":5,"deltaX":0,"deltaY":10}}"#, on: phone)
        let scrollOk = try await phone.response("scroll").ok
        XCTAssertTrue(scrollOk, "valid acks did not consume rate-limit tokens")

        let staleFrame = lastFrame.frame!
        await harness.send(#"{"id":"ackOnce","type":"tabFrameAck","taskId":"A","tabId":"T1","frame":\#(staleFrame)}"#, on: phone)
        for i in 0..<65 {
            await harness.send(#"{"id":"d\#(i)","type":"tabFrameAck","taskId":"A","tabId":"T1","frame":\#(staleFrame)}"#, on: phone)
        }
        let last = try await phone.response("d64")
        XCTAssertEqual(last.error?.code, .rateLimited, "duplicate acks consume rate-limit tokens")
    }

    func testScrollsWithDifferentModifiersDoNotMerge() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        await harness.send(#"{"id":"w","type":"watchTab","taskId":"A"}"#, on: phone)
        _ = try await phone.response("w")
        await harness.bridge.setDelays(input: .milliseconds(500))

        await harness.send(#"{"id":"c","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"click","x":1,"y":1}}"#, on: phone)
        await harness.send(#"{"id":"s1","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"scroll","x":5,"y":5,"deltaX":0,"deltaY":10,"modifiers":["shift"]}}"#, on: phone)
        await harness.send(#"{"id":"s2","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"scroll","x":5,"y":5,"deltaX":0,"deltaY":20}}"#, on: phone)
        await harness.send(#"{"id":"s3","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"scroll","x":5,"y":5,"deltaX":0,"deltaY":30,"modifiers":["shift"]}}"#, on: phone)
        await harness.send(#"{"id":"s4","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"scroll","x":5,"y":5,"deltaX":0,"deltaY":40,"modifiers":["shift"]}}"#, on: phone)

        try await waitUntilAsync { await harness.bridge.tabInputs.count == 4 }
        let inputs = await harness.bridge.tabInputs
        XCTAssertEqual(inputs[1].modifiers, ["shift"])
        XCTAssertEqual(inputs[1].deltaY, 10, "shift scroll not merged with plain scroll")
        XCTAssertNil(inputs[2].modifiers)
        XCTAssertEqual(inputs[2].deltaY, 20, "plain scroll is its own slot")
        XCTAssertEqual(inputs[3].modifiers, ["shift"])
        XCTAssertEqual(inputs[3].deltaY, 70, "s3 + s4 same modifiers merged: 30 + 40")
    }

    func testScrollMergeCancellingToZeroSkipsBridgeCall() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        await harness.send(#"{"id":"w","type":"watchTab","taskId":"A"}"#, on: phone)
        _ = try await phone.response("w")
        await harness.bridge.setDelays(input: .seconds(1))

        await harness.send(#"{"id":"c","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"click","x":1,"y":1}}"#, on: phone)
        await harness.send(#"{"id":"s1","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"scroll","x":5,"y":5,"deltaX":0,"deltaY":100}}"#, on: phone)
        await harness.send(#"{"id":"s2","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"scroll","x":5,"y":5,"deltaX":0,"deltaY":-100}}"#, on: phone)

        let c = try await phone.response("c")
        let s1 = try await phone.response("s1")
        let s2 = try await phone.response("s2")
        XCTAssertTrue(c.ok)
        XCTAssertTrue(s1.ok, "original scroll answered with success")
        XCTAssertTrue(s2.ok, "merged scroll answered with success")
        let inputs = await harness.bridge.tabInputs
        XCTAssertEqual(inputs.count, 1, "zero-delta scroll did not call the bridge")
        XCTAssertEqual(inputs[0].kind, .click)
    }

    func testZeroDeltaScrollWithRevokedPermitReportsError() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        await harness.send(#"{"id":"w","type":"watchTab","taskId":"A","tabId":"T1"}"#, on: phone)
        _ = try await phone.response("w")
        await harness.bridge.setDelays(input: .seconds(2))

        await harness.send(#"{"id":"c","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"click","x":1,"y":1}}"#, on: phone)
        await harness.send(#"{"id":"s1","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"scroll","x":5,"y":5,"deltaX":0,"deltaY":50}}"#, on: phone)
        await harness.send(#"{"id":"s2","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"scroll","x":5,"y":5,"deltaX":0,"deltaY":-50}}"#, on: phone)

        await harness.bridge.setTabs([RemoteBrowserTab(tabId: "T1"), RemoteBrowserTab(tabId: "T2")])
        await harness.send(#"{"id":"w2","type":"watchTab","taskId":"A","tabId":"T2"}"#, on: phone)
        _ = try await phone.response("w2")

        let s1 = try await phone.response("s1")
        let s2 = try await phone.response("s2")
        XCTAssertEqual(s1.error?.code, .notAllowed, "permit check runs before zero-delta bypass")
        XCTAssertEqual(s2.error?.code, .notAllowed, "merged request also gets the permit error")
        let scrollInputs = await harness.bridge.tabInputs.filter { $0.kind == .scroll }
        XCTAssertEqual(scrollInputs.count, 0, "revoked permit prevented the bridge call")
    }

    func testBridgeErrorPropagatedToAllMergedScrollRequests() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        await harness.send(#"{"id":"w","type":"watchTab","taskId":"A"}"#, on: phone)
        _ = try await phone.response("w")
        await harness.bridge.setDelays(input: .seconds(1))

        await harness.send(#"{"id":"c","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"click","x":1,"y":1}}"#, on: phone)
        await harness.send(#"{"id":"s1","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"scroll","x":5,"y":5,"deltaX":0,"deltaY":10}}"#, on: phone)
        await harness.send(#"{"id":"s2","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"scroll","x":5,"y":5,"deltaX":0,"deltaY":20}}"#, on: phone)
        await harness.send(#"{"id":"s3","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"scroll","x":5,"y":5,"deltaX":0,"deltaY":30}}"#, on: phone)

        await harness.bridge.setNextScrollError(RemoteError(.unavailable, "Page is unresponsive"))

        let s1 = try await phone.response("s1")
        let s2 = try await phone.response("s2")
        let s3 = try await phone.response("s3")
        XCTAssertEqual(s1.error?.code, .unavailable, "original scroll got the bridge error")
        XCTAssertEqual(s2.error?.code, .unavailable, "first merged request got the same error")
        XCTAssertEqual(s3.error?.code, .unavailable, "second merged request got the same error")
    }

    func testAWatchCanHaveTwoFramesInFlight() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        await harness.send(#"{"id":"1","type":"watchTab","taskId":"A","tabId":"T1","framesInFlight":2}"#, on: phone)
        _ = try await phone.response("1")
        let first = try await phone.event(.tabFrame)
        await harness.bridge.setPicture(Data("two".utf8))
        await harness.bridge.signal(.tabPainted(taskID: "A", tabID: "T1"))
        let second = try await phone.event(.tabFrame, after: first.seq ?? 0)
        XCTAssertEqual([first.frame, second.frame], [1, 2], "the second went before the first was acknowledged")
        await harness.bridge.setPicture(Data("three".utf8))
        await harness.bridge.signal(.tabPainted(taskID: "A", tabID: "T1"))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(phone.events(.tabFrame).count, 2, "never a third while two wait")
        await harness.send(#"{"id":"2","type":"tabFrameAck","taskId":"A","tabId":"T1","frame":1}"#, on: phone)
        let third = try await phone.event(.tabFrame, after: second.seq ?? 0)
        XCTAssertEqual(third.frame, 3)
        XCTAssertEqual(third.image, Data("three".utf8))
    }

    func testMultipleWatchersPromoteMostRecentlyActiveViewport() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        let mac = try await harness.authenticatedPhone()
        await harness.send(#"{"id":"w1","type":"watchTab","taskId":"A","tabId":"T1","viewport":{"width":390,"height":844,"mobile":true}}"#, on: phone)
        _ = try await phone.response("w1")
        let phoneViewport = RemoteTabViewport(width: 390, height: 844, mobile: true)
        try await waitUntilAsync { await harness.bridge.watchedTabs == [RemoteTabWatch(taskID: "A", tabID: "T1", viewport: phoneViewport)] }

        await harness.send(#"{"id":"w2","type":"watchTab","taskId":"A","tabId":"T1","viewport":{"width":1200,"height":800,"mobile":false}}"#, on: mac)
        _ = try await mac.response("w2")
        let macViewport = RemoteTabViewport(width: 1200, height: 800, mobile: false)
        try await waitUntilAsync { await harness.bridge.watchedTabs == [RemoteTabWatch(taskID: "A", tabID: "T1", viewport: macViewport)] }

        await harness.send(#"{"id":"i1","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"click","x":10,"y":10}}"#, on: phone)
        _ = try await phone.response("i1")
        try await waitUntilAsync { await harness.bridge.watchedTabs == [RemoteTabWatch(taskID: "A", tabID: "T1", viewport: phoneViewport)] }

        await harness.send(#"{"id":"i2","type":"tabInput","taskId":"A","tabId":"T1","input":{"kind":"click","x":10,"y":10}}"#, on: mac)
        _ = try await mac.response("i2")
        try await waitUntilAsync { await harness.bridge.watchedTabs == [RemoteTabWatch(taskID: "A", tabID: "T1", viewport: macViewport)] }

        XCTAssertNil(RemoteTabViewport.fitted(width: 0, height: 0, scale: 3))
        XCTAssertNil(RemoteTabViewport.fitted(width: 390, height: 0, scale: 3))
        XCTAssertNil(RemoteTabViewport.fitted(width: .nan, height: 844, scale: 3))
        XCTAssertNil(RemoteTabViewport.fitted(width: 390, height: 844, scale: 0))
        let narrow = try XCTUnwrap(RemoteTabViewport.fitted(width: 390, height: 844, scale: 3))
        XCTAssertEqual(narrow.viewport, RemoteTabViewport(width: 390, height: 844, mobile: true))
        XCTAssertEqual(narrow.maxWidth, 1_170)
        XCTAssertEqual(narrow.maxHeight, 2_532)
        let tablet = try XCTUnwrap(RemoteTabViewport.fitted(width: 768, height: 1_024, scale: 2))
        XCTAssertEqual(tablet.viewport, RemoteTabViewport(width: 768, height: 1_024, mobile: false))
        let desktop = try XCTUnwrap(RemoteTabViewportMode.desktop.sized(width: 390, height: 844, scale: 3, autoMobile: nil))
        XCTAssertEqual(desktop.viewport, RemoteTabViewport(width: 1_280, height: 2_560, mobile: false))
        XCTAssertEqual([desktop.maxWidth, desktop.maxHeight], [1_170, 2_532])
        let mobile = try XCTUnwrap(RemoteTabViewportMode.mobile.sized(width: 1_024, height: 768, scale: 2, autoMobile: nil))
        XCTAssertEqual(mobile.viewport, RemoteTabViewport(width: 390, height: 768, mobile: true))
        XCTAssertEqual([mobile.maxWidth, mobile.maxHeight], [780, 1_536])
        XCTAssertEqual(RemoteTabViewportMode.auto.sized(width: 390, height: 844, scale: 3, autoMobile: nil)?.viewport,
                       narrow.viewport)
    }

    func testAPageThatPaintsTheSamePictureSettlesOnItsSharpOne() async throws {
        let harness = try await ServerHarness { $0.tabFrameInterval = 0.04; $0.tabFrameIdleInterval = 2 }
        let phone = try await harness.authenticatedPhone()
        await harness.bridge.takeCoarsePictures(within: 0.18)
        await harness.send(#"{"id":"w","type":"watchTab","taskId":"A","tabId":"T1","framesInFlight":2}"#, on: phone)
        _ = try await phone.response("w")
        var acknowledged = 0
        let end = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < end {
            await harness.bridge.signal(.tabPainted(taskID: "A", tabID: "T1"))
            for frame in phone.events(.tabFrame).compactMap(\.frame) where frame > acknowledged {
                acknowledged = frame
                await harness.send(#"{"id":"a\#(frame)","type":"tabFrameAck","taskId":"A","tabId":"T1","frame":\#(frame)}"#, on: phone)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let frames = phone.events(.tabFrame)
        XCTAssertLessThanOrEqual(frames.count, 5)
        XCTAssertEqual(frames.last?.image, Data("one".utf8))
        let captures = await harness.bridge.captures
        XCTAssertLessThanOrEqual(captures, 14)
    }

    func testAPageThatMovedDuringItsPictureIsPicturedAgainSoon() async throws {
        let harness = try await ServerHarness { $0.tabFrameRetryInterval = 0.02; $0.tabFrameIdleInterval = 60 }
        let phone = try await harness.authenticatedPhone()
        await harness.bridge.failCaptures(3)
        await harness.send(#"{"id":"w","type":"watchTab","taskId":"A","tabId":"T1"}"#, on: phone)
        _ = try await phone.response("w")
        let frame = try await phone.event(.tabFrame)
        XCTAssertEqual(frame.image, Data("one".utf8))
        let captures = await harness.bridge.captures
        XCTAssertEqual(captures, 4)
    }

    func testWatchingAgainDoesNotSpeedUpTheLooks() async throws {
        let harness = try await ServerHarness { $0.tabFrameInterval = 0.5; $0.tabFrameIdleInterval = 1 }
        let phone = try await harness.authenticatedPhone()
        await harness.bridge.holdCaptures()
        await harness.send(#"{"id":"w0","type":"watchTab","taskId":"A","tabId":"T1"}"#, on: phone)
        _ = try await phone.response("w0")
        try await waitUntilAsync { await harness.bridge.captureStarts.count == 1 }
        for index in 1...2 {
            await harness.bridge.setPicture(Data("p\(index)".utf8))
            await harness.send(#"{"id":"w\#(index)","type":"watchTab","taskId":"A","tabId":"T2"}"#, on: phone)
            _ = try await phone.response("w\(index)")
        }
        let lookEnded = Date()
        await harness.bridge.releaseCaptures()
        try await waitUntilAsync { await harness.bridge.captureStarts.count >= 2 }
        let starts = await harness.bridge.captureStarts
        guard starts.count >= 2 else { return }
        XCTAssertGreaterThanOrEqual(starts[1].timeIntervalSince(lookEnded), 0.45, "the next look waited for the pace")
    }

    func testAConnectionThatOutrunsTheMacIsClosed() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        await harness.bridge.setDelays(list: .seconds(2))
        await harness.send(#"{"id":"slow","type":"watchTab","taskId":"A"}"#, on: phone)
        for index in 0...RemoteProtocol.maxQueuedMessages {
            await harness.send(#"{"id":"p\#(index)","type":"ping"}"#, on: phone)
        }
        try await phone.waitUntilClosed(.rateLimited)
    }

    func testPendingWatchCannotReopenWhileRemovalIsSaving() async throws {
        let disk = PermissionPersistenceGate()
        let list = PermissionPersistenceGate()
        let store = RemoteDeviceStore(fileURL: nil, beforePermissionWrite: { await disk.waitIfArmed() })
        let harness = try await ServerHarness(devices: store)
        let phone = try await harness.authenticatedPhone()
        let devices = await store.all()
        let device = try XCTUnwrap(devices.first)
        await harness.bridge.setListGate(list)
        await list.arm()
        await harness.send(#"{"id":"watch","type":"watchTab","taskId":"A"}"#, on: phone)
        try await waitUntil { await list.isWaiting }
        await disk.arm()
        let removal = Task { try await harness.server.revoke(device.id) }
        try await waitUntil { await disk.isWaiting }
        await list.release()
        let reply = try await phone.response("watch")
        XCTAssertEqual(reply.error?.code, .notAllowed)
        let watches = await harness.bridge.watchedTabs
        let captures = await harness.bridge.captures
        XCTAssertTrue(watches.isEmpty)
        XCTAssertEqual(captures, 0)
        await disk.release()
        try await removal.value
    }

    func testRemovingADeviceDisconnectsItAndEndsItsPairing() async throws {
        let harness = try await ServerHarness()
        let ticket = await harness.server.openPairing()
        let key = Data(RemoteRandom.bytes(32))
        let pairing = RemoteHandshakeHello(name: "Pixel", pair: RemoteEncoding.base64url(ticket.secret))
        let phone = TestChannel()
        guard case let .accepted(id, reply) = await harness.server.acceptHandshake(pairing, publicKey: key, channel: phone, path: .local) else {
            return XCTFail("The pairing was refused")
        }
        phone.id = id
        XCTAssertEqual(reply.paired, true)
        await harness.send(#"{"id":"1","type":"ping"}"#, on: phone)
        _ = try await phone.response("1")
        let deviceID = try XCTUnwrap(reply.deviceId)
        let connected = await harness.server.status.connectedDeviceIDs
        XCTAssertEqual(connected, [deviceID])

        try await harness.server.revoke(deviceID)
        _ = try await phone.event(.revoked)
        try await phone.waitUntilClosed(.revoked)
        let again = await harness.server.acceptHandshake(RemoteHandshakeHello(name: "Pixel"), publicKey: key, channel: TestChannel(), path: .local)
        guard case let .refused(refused, code) = again else { return XCTFail("A removed key connected") }
        XCTAssertEqual(refused.error?.code, .unknownDevice)
        XCTAssertEqual(code, .revoked)
        let repaired = await harness.server.acceptHandshake(pairing, publicKey: key, channel: TestChannel(), path: .local)
        guard case let .refused(stillRefused, _) = repaired else { return XCTFail("A removed key paired again") }
        XCTAssertEqual(stillRefused.error?.code, .pairingUnavailable)
    }

    func testTurningTheRemoteOffClosesEveryConnection() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        await harness.server.shutdown(reason: "disabled")
        let awaited23 = try await phone.event(.closing).reason
        XCTAssertEqual(awaited23, "disabled")
        try await phone.waitUntilClosed(.unavailable)
    }

    func testTooManyConnectionsAreTurnedAway() async throws {
        let clock = RemoteTestClock()
        let harness = try await ServerHarness(clock: clock)
        var waiting: [TestChannel] = []
        for _ in 0..<8 {
            waiting.append(try await harness.authenticatedPhone(proving: false))
            clock.advance(by: 1)
        }
        _ = try await harness.authenticatedPhone(proving: false)
        try await waiting[0].waitUntilClosed(.unavailable)
        XCTAssertFalse(waiting[1].isClosed)
        for _ in 0..<8 { _ = try await harness.authenticatedPhone() }
        let key = Data(RemoteRandom.bytes(32))
        _ = await harness.devices.addSecure(name: "Ninth", publicKey: key, platform: nil)
        let ninth = await harness.server.acceptHandshake(RemoteHandshakeHello(name: "Ninth"), publicKey: key, channel: TestChannel(), path: .local)
        guard case let .refused(reply, code) = ninth else { return XCTFail("A ninth connection was taken") }
        XCTAssertEqual(reply.error?.code, .unavailable)
        XCTAssertEqual(code, .unavailable)
    }

    func testHostSettingsReadsWithoutPermissionAndRequiresSettingsPermissionToChange() async throws {
        let harness = try await ServerHarness()
        let phone = try await harness.authenticatedPhone()
        let allDevices = await harness.devices.all()
        let device = try XCTUnwrap(allDevices.first)

        await harness.send(#"{"id":"read-1","type":"hostSettings","watching":true}"#, on: phone)
        let firstRead = try await phone.response("read-1")
        XCTAssertTrue(firstRead.ok)
        XCTAssertEqual(firstRead.settingsPage?.writable, false)
        XCTAssertEqual(firstRead.settingsPage?.values["follow_up_behavior"], "queue")
        let watches = await harness.bridge.watchesHostSettings
        XCTAssertTrue(watches)

        await harness.send(#"{"id":"set-denied","type":"setHostSetting","setting":"follow_up_behavior","value":"steer"}"#, on: phone)
        let setDenied = try await phone.response("set-denied")
        XCTAssertFalse(setDenied.ok)
        XCTAssertEqual(setDenied.error?.code, .notAllowed)

        await harness.send(#"{"id":"inst-denied","type":"saveHostInstructions","text":"Secret rule"}"#, on: phone)
        let instDenied = try await phone.response("inst-denied")
        XCTAssertFalse(instDenied.ok)
        XCTAssertEqual(instDenied.error?.code, .notAllowed)

        await harness.send(#"{"id":"cli-denied","type":"hostCLIUpdate","action":"check","harness":"codex"}"#, on: phone)
        let cliDenied = try await phone.response("cli-denied")
        XCTAssertFalse(cliDenied.ok)
        XCTAssertEqual(cliDenied.error?.code, .notAllowed)

        let bridgeSettings = await harness.bridge.hostSettingsPage.values["follow_up_behavior"]
        let bridgeInstructions = await harness.bridge.hostSettingsPage.instructions?.text
        let bridgeCLIActions = await harness.bridge.cliUpdateActions
        XCTAssertEqual(bridgeSettings, "queue")
        XCTAssertEqual(bridgeInstructions, "Prefer small changes.")
        XCTAssertTrue(bridgeCLIActions.isEmpty)

        let deniedAudit = harness.audit.entries().filter { $0.result == "notAllowed" }
        XCTAssertEqual(deniedAudit.map(\.type), ["setHostSetting", "saveHostInstructions", "hostCLIUpdate"])
        XCTAssertEqual(deniedAudit.map(\.setting), ["follow_up_behavior", "yardlet_instructions", "check:codex"])
        let auditRaw = (try? String(contentsOf: harness.auditURL, encoding: .utf8)) ?? ""
        XCTAssertFalse(auditRaw.contains("steer"))
        XCTAssertFalse(auditRaw.contains("Secret rule"))

        try await harness.server.setPermission(.settings, allowed: true, for: device.id)
        _ = try await phone.event(.hostSettingsChanged)

        await harness.send(#"{"id":"read-2","type":"hostSettings","watching":true}"#, on: phone)
        let secondRead = try await phone.response("read-2")
        XCTAssertEqual(secondRead.settingsPage?.writable, true)

        await harness.send(#"{"id":"set-ok","type":"setHostSetting","setting":"follow_up_behavior","value":"steer"}"#, on: phone)
        let setOK = try await phone.response("set-ok")
        XCTAssertTrue(setOK.ok)
        XCTAssertEqual(setOK.settingsPage?.values["follow_up_behavior"], "steer")
        XCTAssertEqual(setOK.settingsPage?.writable, true)

        await harness.send(#"{"id":"inst-ok","type":"saveHostInstructions","text":"Keep tests fast."}"#, on: phone)
        let instOK = try await phone.response("inst-ok")
        XCTAssertTrue(instOK.ok)
        XCTAssertEqual(instOK.settingsPage?.instructions?.text, "Keep tests fast.")

        await harness.send(#"{"id":"cli-ok","type":"hostCLIUpdate","action":"check","harness":"codex"}"#, on: phone)
        let cliOK = try await phone.response("cli-ok")
        XCTAssertTrue(cliOK.ok)
        let recordedCLI = await harness.bridge.cliUpdateActions
        XCTAssertEqual(recordedCLI.map { "\($0.action):\($0.harness ?? "")" }, ["check:codex"])

        let okAudit = harness.audit.entries().filter {
            ["setHostSetting", "saveHostInstructions", "hostCLIUpdate"].contains($0.type) && $0.result == "ok"
        }
        XCTAssertEqual(okAudit.map(\.setting), ["follow_up_behavior", "yardlet_instructions", "check:codex"])
        let auditRawAfter = (try? String(contentsOf: harness.auditURL, encoding: .utf8)) ?? ""
        XCTAssertFalse(auditRawAfter.contains("Keep tests fast."))

        await harness.send(#"{"id":"unwatch","type":"hostSettings","watching":false}"#, on: phone)
        let unwatched = try await phone.response("unwatch")
        XCTAssertTrue(unwatched.ok)
        let stillWatching = await harness.bridge.watchesHostSettings
        XCTAssertFalse(stillWatching)
    }

    func testHostAccountsRuntimesAndConnectorsRequireSettingsPermissionAndAuditIDsOnly() async throws {
        let clock = RemoteTestClock()
        let harness = try await ServerHarness(clock: clock)
        var snapshot = FakeBridge.snapshot
        snapshot.hostAccounts = true
        await harness.bridge.setSnapshot(snapshot)
        let client = try await harness.authenticatedPhone()
        let observer = try await harness.authenticatedPhone()
        let allDevices = await harness.devices.all()
        let device = try XCTUnwrap(allDevices.first)

        let requests: [RemoteRequest] = [
            .hostAccounts(watching: true, refreshHarnesses: ["claude-code"]),
            .setHostAccount(harness: "claude-code", accountID: "acc-1", automaticAssignment: nil, settingID: nil, enabled: nil),
            .setHostHarnessRuntime(harness: "claude-code", choiceID: "automatic"),
            .setHostConnector(id: "00000000-0000-4000-8000-000000000001", enabled: false),
            .hostConnectorAction(id: "00000000-0000-4000-8000-000000000001", action: .remove, confirmed: true)
        ]
        XCTAssertEqual(requests.map(\.requiredPermission), [nil, .settings, .settings, .settings, .settings])
        for (index, item) in requests.enumerated() {
            let decoded = try RemoteRequestEnvelope.decode(RemoteRequestEnvelope(id: "rt-\(index)", request: item).encoded()).get()
            XCTAssertEqual(decoded.request, item)
        }

        var seq = 0
        func ask(_ request: RemoteRequest, on channel: TestChannel) async throws -> RemoteResponse {
            seq += 1
            clock.advance(by: 1)
            let id = "req-\(seq)"
            await harness.send(String(decoding: RemoteRequestEnvelope(id: id, request: request).encoded(), as: UTF8.self), on: channel)
            return try await channel.response(id)
        }

        let snap = try await ask(.snapshot, on: client)
        XCTAssertEqual(snap.hostAccounts, true)

        let readOnly = try await ask(.hostAccounts(watching: true, refreshHarnesses: ["claude-code"]), on: client)
        XCTAssertTrue(readOnly.ok)
        XCTAssertNil(readOnly.hostAccountsState?.editable)
        XCTAssertEqual(readOnly.hostAccountsState?.accounts.first?.name, "secret-account@example.com")
        let watching = await harness.bridge.watchingHostAccounts
        let refreshes = await harness.bridge.hostAccountsRefreshHarnesses
        XCTAssertTrue(watching)
        XCTAssertEqual(refreshes, [["claude-code"]])

        for mutation in requests.dropFirst() {
            let refused = try await ask(mutation, on: client)
            XCTAssertEqual(refused.error?.code, .notAllowed)
        }
        let accountChangesBefore = await harness.bridge.hostAccountChanges.count
        let runtimeChangesBefore = await harness.bridge.hostRuntimeChanges.count
        let connectorChangesBefore = await harness.bridge.hostConnectorChanges.count
        let connectorActionsBefore = await harness.bridge.hostConnectorActions.count
        XCTAssertEqual([accountChangesBefore, runtimeChangesBefore, connectorChangesBefore, connectorActionsBefore], [0, 0, 0, 0])

        try await harness.server.setPermission(.settings, allowed: true, for: device.id)
        _ = try await client.event(.hostAccountsChanged)
        XCTAssertTrue(observer.events(.hostAccountsChanged).isEmpty)

        let editable = try await ask(.hostAccounts(watching: true), on: client)
        XCTAssertEqual(editable.hostAccountsState?.editable, true)

        for mutation in requests.dropFirst() {
            let applied = try await ask(mutation, on: client)
            XCTAssertTrue(applied.ok)
            XCTAssertEqual(applied.hostAccountsState?.editable, true)
        }
        let accountChangesAfter = await harness.bridge.hostAccountChanges.count
        let runtimeChangesAfter = await harness.bridge.hostRuntimeChanges.count
        let connectorChangesAfter = await harness.bridge.hostConnectorChanges.count
        let connectorActionsAfter = await harness.bridge.hostConnectorActions
        XCTAssertEqual([accountChangesAfter, runtimeChangesAfter, connectorChangesAfter, connectorActionsAfter.count], [1, 1, 1, 1])
        XCTAssertEqual(connectorActionsAfter.first?.action, .remove)
        XCTAssertEqual(connectorActionsAfter.first?.confirmed, true)

        let eventsBefore = client.events(.hostAccountsChanged).last?.seq ?? 0
        await harness.bridge.signal(.hostAccounts)
        _ = try await client.event(.hostAccountsChanged, after: eventsBefore)
        XCTAssertTrue(observer.events(.hostAccountsChanged).isEmpty)

        _ = try await ask(.hostAccounts(watching: false), on: client)
        let watchingAfterStop = await harness.bridge.watchingHostAccounts
        XCTAssertFalse(watchingAfterStop)

        let entries = harness.audit.entries().filter {
            ["setHostAccount", "setHostHarnessRuntime", "setHostConnector", "hostConnectorAction"].contains($0.type)
        }
        XCTAssertEqual(entries.map(\.result), Array(repeating: "notAllowed", count: 4) + Array(repeating: "ok", count: 4))
        XCTAssertEqual(entries.suffix(4).map(\.input), ["acc-1", "claude-code:automatic", "00000000-0000-4000-8000-000000000001",
                                                        "remove:00000000-0000-4000-8000-000000000001"])
        let log = try String(contentsOf: harness.auditURL, encoding: .utf8)
        XCTAssertFalse(log.contains("secret-account@example.com"))
    }

    func testConnectorSetupIsPrivateToItsConnectionAndEndsWhenAccessIsLost() async throws {
        let clock = RemoteTestClock()
        let harness = try await ServerHarness(clock: clock)
        let client = try await harness.authenticatedPhone()
        let observer = try await harness.authenticatedPhone()
        let owner = try XCTUnwrap(client.id).uuidString
        let otherOwner = try XCTUnwrap(observer.id).uuidString
        let operationID = UUID().uuidString
        var sequence = 0
        func ask(_ setup: RemoteConnectorSetupRequest, on channel: TestChannel) async throws -> RemoteResponse {
            sequence += 1
            clock.advance(by: 1)
            let id = "connector-\(sequence)"
            let envelope = RemoteRequestEnvelope(id: id, request: .connectorSetup(setup))
            await harness.send(String(decoding: envelope.encoded(), as: UTF8.self), on: channel)
            return try await channel.response(id)
        }
        let start = RemoteConnectorSetupRequest(action: .start, operationID: operationID,
                                               draft: .init(presetID: "github", token: "private-input-token"))
        let refused = try await ask(start, on: client)
        XCTAssertEqual(refused.error?.code, .notAllowed)
        let before = await harness.bridge.connectorSetupRequests
        XCTAssertTrue(before.isEmpty)
        let devices = await harness.devices.all()
        for device in devices { try await harness.server.setPermission(.settings, allowed: true, for: device.id) }

        let started = try await ask(start, on: client)
        XCTAssertEqual(started.connectorSetup?.operationID, operationID)
        XCTAssertEqual(started.connectorSetup?.step?.url, "https://example.com/sign-in?state=private-oauth-state")
        let stolen = try await ask(.init(action: .poll, operationID: operationID), on: observer)
        XCTAssertEqual(stolen.error?.code, .notFound)
        XCTAssertNil(stolen.connectorSetup)
        let polled = try await ask(.init(action: .poll, operationID: operationID), on: client)
        XCTAssertNotNil(polled.connectorSetup?.step)
        let received = await harness.bridge.connectorSetupRequests
        XCTAssertEqual(received.map(\.owner), [owner, otherOwner, owner])
        XCTAssertTrue(observer.events(.hostAccountsChanged).isEmpty)
        let log = try String(contentsOf: harness.auditURL, encoding: .utf8)
        XCTAssertFalse(log.contains("private-input-token"))
        XCTAssertFalse(log.contains("private-oauth-state"))
        XCTAssertEqual(harness.audit.entries().filter { $0.type == "connectorSetup" && $0.result == "ok" }.map(\.input),
                       [operationID], "Polling does not add repeated audit lines")

        for device in devices { try await harness.server.setPermission(.settings, allowed: false, for: device.id) }
        try await waitUntil { await harness.bridge.cancelledConnectorSetupOwners.contains(owner) }
        let afterRevocation = try await ask(.init(action: .poll, operationID: operationID), on: client)
        XCTAssertEqual(afterRevocation.error?.code, .notAllowed)
        for device in devices { try await harness.server.setPermission(.settings, allowed: true, for: device.id) }
        _ = try await ask(.init(action: .start, operationID: UUID().uuidString, draft: .init(presetID: "linear")), on: client)
        let cancelledBeforeClose = await harness.bridge.cancelledConnectorSetupOwners.filter { $0 == owner }.count
        await harness.server.closed(try XCTUnwrap(client.id))
        try await waitUntil {
            await harness.bridge.cancelledConnectorSetupOwners.filter { $0 == owner }.count > cancelledBeforeClose
        }
    }

    func testConnectorSetupDoesNotReturnSignInMaterialAfterPermissionRevocationDuringBridgeCall() async throws {
        let harness = try await ServerHarness()
        let client = try await harness.authenticatedPhone()
        let deviceList = await harness.devices.all()
        let device = try XCTUnwrap(deviceList.first)
        try await harness.server.setPermission(.settings, allowed: true, for: device.id)
        await harness.bridge.holdNextConnectorSetup()
        let request = RemoteRequest.connectorSetup(.init(action: .start, operationID: UUID().uuidString,
                                                         draft: .init(presetID: "linear")))
        await harness.send(String(decoding: RemoteRequestEnvelope(id: "held", request: request).encoded(), as: UTF8.self),
                           on: client)
        try await waitUntil { await harness.bridge.connectorSetupWaiting }
        try await harness.server.setPermission(.settings, allowed: false, for: device.id)
        await harness.bridge.releaseConnectorSetup()
        let reply = try await client.response("held")
        XCTAssertEqual(reply.error?.code, .notAllowed)
        XCTAssertNil(reply.connectorSetup)
        let owner = try XCTUnwrap(client.id).uuidString
        try await waitUntil { await harness.bridge.cancelledConnectorSetupOwners.contains(owner) }
    }
}

extension RemoteServerTests {
    func testAResentMessageRunsOnceUntilADayHasPassed() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "remote-sent-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "sent-messages.json")
        let clock = RemoteTestClock()
        let devices = RemoteDeviceStore(fileURL: nil)
        let key = Data(RemoteRandom.bytes(32))
        func send(_ requestID: String, task: String = "A", message: String?, on harness: ServerHarness,
                  phone: TestChannel) async throws -> RemoteResponse {
            let request = RemoteRequest.sendMessage(taskID: task, text: "Run the tests", clientMessageID: message)
            await harness.server.receive(RemoteRequestEnvelope(id: requestID, request: request).encoded(),
                                         on: try XCTUnwrap(phone.id))
            return try await phone.response(requestID)
        }
        func sentCount(_ harness: ServerHarness) async -> Int {
            await harness.bridge.commands.filter { if case .sendMessage = $0 { true } else { false } }.count
        }

        let first = try await ServerHarness(clock: clock, devices: devices) { $0.sentMessagesFile = file }
        let phone = try await first.authenticatedPhone(key: key)
        let plain = try await send("s", message: nil, on: first, phone: phone)
        XCTAssertNil(plain.clientMessageIds)
        await first.server.receive(RemoteRequestEnvelope(id: "snap", request: .snapshot).encoded(), on: try XCTUnwrap(phone.id))
        let advertised = try await phone.response("snap")
        XCTAssertEqual(advertised.clientMessageIds, true)
        XCTAssertEqual(advertised.clientTaskIds, true)
        XCTAssertEqual(advertised.quickReadMarks, true)
        let answer1 = try await send("1", message: "m1", on: first, phone: phone)
        XCTAssertTrue(answer1.ok)
        let answer2 = try await send("2", message: "m1", on: first, phone: phone)
        XCTAssertTrue(answer2.ok)
        let answer3 = try await send("3", task: "B", message: "m1", on: first, phone: phone)
        XCTAssertTrue(answer3.ok)
        let afterResend = await sentCount(first)
        XCTAssertEqual(afterResend, 3)
        XCTAssertEqual(first.audit.entries().filter { $0.type == "sendMessage" }.map(\.result), ["ok", "ok", "resent", "ok"])

        await first.bridge.failNext(RemoteError(.busy))
        let answer4 = try await send("4", message: "m2", on: first, phone: phone)
        XCTAssertFalse(answer4.ok)
        let answer5 = try await send("5", message: "m2", on: first, phone: phone)
        XCTAssertTrue(answer5.ok)
        let afterRetry = await sentCount(first)
        XCTAssertEqual(afterRetry, 5)

        let restarted = try await ServerHarness(clock: clock, devices: devices) { $0.sentMessagesFile = file }
        let again = try await restarted.authenticatedPhone(key: key)
        let answer6 = try await send("6", message: "m1", on: restarted, phone: again)
        XCTAssertTrue(answer6.ok)
        let afterRestart = await sentCount(restarted)
        XCTAssertEqual(afterRestart, 0)
        clock.advance(by: RemoteSentMessages.lifetime)
        let answer7 = try await send("7", message: "m1", on: restarted, phone: again)
        XCTAssertTrue(answer7.ok)
        let afterADay = await sentCount(restarted)
        XCTAssertEqual(afterADay, 1)
        let saved = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(saved.contains("Run the tests"))
    }

    func testAStartAndAForkSentAgainAnswerWithTheTaskTheyMade() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "remote-made-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "sent-messages.json")
        let devices = RemoteDeviceStore(fileURL: nil)
        let key = Data(RemoteRandom.bytes(32))
        let fixture = RemoteFixtureBridge()
        func ask(_ id: String, _ request: RemoteRequest, on harness: ServerHarness, _ phone: TestChannel) async throws -> RemoteResponse {
            await harness.server.receive(RemoteRequestEnvelope(id: id, request: request).encoded(), on: try XCTUnwrap(phone.id))
            return try await phone.response(id)
        }
        func taskCount() async -> Int { await fixture.snapshot().tasks.count }
        let start = RemoteRequest.createTask(RemoteTaskStart(projectID: RemoteFixtureBridge.ID.yardlet, text: "Add a toggle",
                                                             clientMessageID: "m1"))
        let fork = RemoteRequest.forkTask(taskID: RemoteFixtureBridge.ID.history, turnID: nil, clientMessageID: "m1")
        let before = await taskCount()

        let first = try await ServerHarness(serving: fixture, devices: devices) { $0.sentMessagesFile = file }
        let phone = try await first.authenticatedPhone(key: key)
        let started = try await ask("1", start, on: first, phone)
        let made = try XCTUnwrap(started.taskId)
        let startedAgain = try await ask("2", start, on: first, phone)
        XCTAssertEqual(startedAgain.taskId, made)
        let forked = try await ask("3", fork, on: first, phone)
        let copy = try XCTUnwrap(forked.taskId)
        XCTAssertNotEqual(copy, made, "a start and a fork with one ID are two things")
        let forkedAgain = try await ask("4", fork, on: first, phone)
        XCTAssertEqual(forkedAgain.taskId, copy)
        let afterResends = await taskCount()
        XCTAssertEqual(afterResends, before + 2)

        let restarted = try await ServerHarness(serving: fixture, devices: devices) { $0.sentMessagesFile = file }
        let again = try await restarted.authenticatedPhone(key: key)
        let afterRestart = try await ask("5", start, on: restarted, again)
        XCTAssertEqual(afterRestart.taskId, made)
        let archived = try await ask("6", .archiveTask(taskID: copy), on: restarted, again)
        XCTAssertTrue(archived.ok)
        let anew = try await ask("7", fork, on: restarted, again)
        XCTAssertNotNil(anew.taskId)
        XCTAssertNotEqual(anew.taskId, copy, "a task that has gone is made anew")
        let plain = RemoteRequest.createTask(RemoteTaskStart(projectID: RemoteFixtureBridge.ID.yardlet, text: "Add a toggle"))
        let one = try await ask("8", plain, on: restarted, again)
        let two = try await ask("9", plain, on: restarted, again)
        XCTAssertNotEqual(one.taskId, two.taskId, "an older client that names no ID starts one each time")
    }

    func testAStopIsAnsweredWhileASlowReadOfTheSameTaskWaits() async throws {
        let harness = try await ServerHarness()
        let gate = PermissionPersistenceGate()
        await gate.arm()
        await harness.bridge.setRailGate(gate)
        let phone = try await harness.authenticatedPhone()
        let id = try XCTUnwrap(phone.id)
        await harness.server.receive(RemoteRequestEnvelope(id: "rail", request: .taskRail(taskID: "A")).encoded(), on: id)
        try await waitUntil { await gate.isWaiting }
        await harness.server.receive(RemoteRequestEnvelope(id: "send", request: .sendMessage(taskID: "A", text: "Run the tests"))
            .encoded(), on: id)
        await harness.server.receive(RemoteRequestEnvelope(id: "stop", request: .stopTurn(taskID: "A")).encoded(), on: id)
        let stopped = try await phone.response("stop")
        XCTAssertTrue(stopped.ok)
        XCTAssertFalse(phone.responses.contains { $0.re == "rail" })
        let commands = await harness.bridge.commands
        XCTAssertEqual(commands, [.sendMessage(taskID: "A", text: "Run the tests"), .stopTurn(taskID: "A")])
        await gate.release()
        let rail = try await phone.response("rail")
        XCTAssertTrue(rail.ok)
    }

    func testPingIsAnsweredOnceWhileAnEarlierRequestWaitsAndAResendWaitsForTheFirst() async throws {
        let harness = try await ServerHarness()
        let gate = PermissionPersistenceGate()
        await gate.arm()
        await harness.bridge.setPerformGate(gate)
        await harness.bridge.failNext(RemoteError(.busy))
        let key = Data(RemoteRandom.bytes(32))
        let first = try await harness.authenticatedPhone(key: key)
        let second = try await harness.authenticatedPhone(key: key)
        let firstID = try XCTUnwrap(first.id)
        let secondID = try XCTUnwrap(second.id)
        let message = RemoteRequest.sendMessage(taskID: "A", text: "Run the tests", clientMessageID: "m1")
        await harness.server.receive(RemoteRequestEnvelope(id: "first", request: message).encoded(), on: firstID)
        try await waitUntil { await gate.isWaiting }
        await harness.server.receive(RemoteRequestEnvelope(id: "resent", request: message).encoded(), on: secondID)
        await harness.server.receive(RemoteRequestEnvelope(id: "ping", request: .ping).encoded(), on: secondID)
        let pong = try await second.response("ping")
        XCTAssertEqual(pong.pong, true)
        let pings = (0..<40).map { "p\($0)" }
        for ping in pings {
            await harness.server.receive(RemoteRequestEnvelope(id: ping, request: .ping).encoded(), on: firstID)
        }
        let answered = try await first.response("p0")
        XCTAssertEqual(answered.pong, true)
        let limited = try await first.response("p39")
        XCTAssertEqual(limited.error?.code, .rateLimited)
        XCTAssertFalse(first.isClosed)
        XCTAssertFalse(first.responses.contains { $0.re == "first" })
        XCTAssertFalse(second.responses.contains { $0.re == "resent" })

        await gate.release()
        let refused = try await first.response("first")
        XCTAssertEqual(refused.error?.code, .busy)
        let waited = try await second.response("resent")
        XCTAssertEqual(waited.error?.code, .busy)
        await harness.server.receive(RemoteRequestEnvelope(id: "retry", request: message).encoded(), on: secondID)
        let retried = try await second.response("retry")
        XCTAssertTrue(retried.ok)
        let sent = await harness.bridge.commands.filter { if case .sendMessage = $0 { true } else { false } }
        XCTAssertEqual(sent.count, 2)
        for ping in pings {
            XCTAssertEqual(first.responses.filter { $0.re == ping }.count, 1, ping)
        }
    }
}

final class RemoteTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_792_158_000)

    var now: Date { lock.withLock { current } }
    func advance(by seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

final class TestChannel: RemoteChannel, @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    private var closeCode: RemoteCloseCode?
    var id: UUID?

    func send(_ text: String) { lock.withLock { texts.append(text) } }
    func close(_ code: RemoteCloseCode) { lock.withLock { if closeCode == nil { closeCode = code } } }

    var isClosed: Bool { lock.withLock { closeCode != nil } }

    func response(_ id: String, timeout: TimeInterval = testWaitLimitSeconds) async throws -> RemoteResponse {
        try await waitFor(timeout: timeout, "response \(id)") {
            self.decoded(RemoteResponse.self).first { $0.re == id }
        }
    }

    func event(_ name: RemoteEvent.Name, after seq: Int = 0,
               timeout: TimeInterval = testWaitLimitSeconds) async throws -> RemoteEvent {
        try await waitFor(timeout: timeout, "event \(name)") {
            self.decoded(RemoteEvent.self).first { $0.event == name && ($0.seq ?? 0) > seq }
        }
    }

    var responses: [RemoteResponse] { decoded(RemoteResponse.self) }

    func events(_ name: RemoteEvent.Name) -> [RemoteEvent] {
        decoded(RemoteEvent.self).filter { $0.event == name }
    }

    var sentBytes: Int { lock.withLock { texts.reduce(0) { $0 + $1.utf8.count } } }
    var sentTexts: [String] { lock.withLock { texts } }

    func waitUntilClosed(_ code: RemoteCloseCode, timeout: TimeInterval = testWaitLimitSeconds) async throws {
        let closed = try await waitFor(timeout: timeout, "close") { self.lock.withLock { self.closeCode } }
        XCTAssertEqual(closed, code)
    }

    private func decoded<Value: Decodable>(_ type: Value.Type) -> [Value] {
        lock.withLock { texts }.compactMap { try? JSONDecoder().decode(Value.self, from: Data($0.utf8)) }
    }

    private func waitFor<Value>(timeout: TimeInterval, _ what: String, _ read: () -> Value?) async throws -> Value {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let value = read() { return value }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw TimedOut(description: "Timed out waiting for \(what): \(lock.withLock { texts })")
    }

    struct TimedOut: Error, CustomStringConvertible {
        let description: String
    }
}

actor FakeBridge: RemoteBridge {
    private var terminalSinks: [String: @Sendable (RemoteTerminalUpdate) async -> Void] = [:]
    private var terminalPermits: [String: RemoteTerminalPermit] = [:]
    private(set) var closedTerminals: [String] = []
    private var holdTerminalInput = false
    private var terminalInputContinuation: CheckedContinuation<Void, Never>?
    var terminalInputWaiting: Bool { terminalInputContinuation != nil }
    func holdNextTerminalInput() { holdTerminalInput = true }
    func releaseTerminalInput() { terminalInputContinuation?.resume(); terminalInputContinuation = nil }

    func openTerminal(taskID: String, terminalID: String, columns: Int, rows: Int, permit: RemoteTerminalPermit,
                      output: @escaping @Sendable (RemoteTerminalUpdate) async -> Void) async -> RemoteError? {
        guard permit.isValid, taskID == "A" else { return RemoteError(.notAllowed) }
        terminalSinks[terminalID] = output
        terminalPermits[terminalID] = permit
        await output(.output(Data("ready".utf8)))
        return nil
    }
    func terminalInput(taskID: String, terminalID: String, data: Data, permit: RemoteTerminalPermit) async -> RemoteError? {
        if holdTerminalInput {
            holdTerminalInput = false
            await withCheckedContinuation { terminalInputContinuation = $0 }
        }
        guard permit.isValid, let sink = terminalSinks[terminalID] else { return RemoteError(.notAllowed) }
        await sink(.output(data))
        return nil
    }
    func terminalResize(taskID: String, terminalID: String, columns: Int, rows: Int, permit: RemoteTerminalPermit) -> RemoteError? {
        permit.isValid ? nil : RemoteError(.notAllowed)
    }
    func closeTerminal(taskID: String, terminalID: String) {
        terminalSinks[terminalID] = nil
        terminalPermits[terminalID] = nil
        closedTerminals.append(terminalID)
    }
    func terminalPermit(_ id: String) -> RemoteTerminalPermit? { terminalPermits[id] }
    private(set) var detachedTerminals: [String] = []
    func isDetached(_ id: String) -> Bool { terminalPermits[id] != nil && terminalSinks[id] == nil }
    func detachTerminal(taskID: String, terminalID: String, permit: RemoteTerminalPermit,
                        ended: @escaping @Sendable () async -> Void) async {
        guard terminalPermits[terminalID] === permit else { return }
        terminalSinks[terminalID] = nil
        detachedTerminals.append(terminalID)
    }
    func attachTerminal(taskID: String, terminalID: String, columns: Int, rows: Int, permit: RemoteTerminalPermit,
                        output: @escaping @Sendable (RemoteTerminalUpdate) async -> Void) async -> RemoteError? {
        guard permit.isValid else { return RemoteError(.notAllowed) }
        guard terminalPermits[terminalID] != nil, !closedTerminals.contains(terminalID) else { return RemoteError(.notFound) }
        terminalSinks[terminalID] = output
        terminalPermits[terminalID] = permit
        await output(.output(Data("repaint \(columns)x\(rows)".utf8)))
        return nil
    }
    private(set) var completedTerminalBursts = 0
    func floodTerminal(_ id: String, totalBytes: Int = 300 * 1024, chunkBytes: Int = 16 * 1024) async {
        defer { completedTerminalBursts += 1 }
        var left = totalBytes
        while left > 0, let sink = terminalSinks[id] {
            let count = min(left, chunkBytes)
            await sink(.output(Data(repeating: 65, count: count)))
            left -= count
        }
    }
    func terminalStatus(taskID: String, terminalID: String, permit: RemoteTerminalPermit) -> Result<RemoteTerminalStatus, RemoteError> {
        guard permit.isValid, terminalSinks[terminalID] != nil else { return .failure(RemoteError(.notAllowed)) }
        return .success(RemoteTerminalStatus(isAtPrompt: true, isRunningProgram: false))
    }

    static let snapshot = RemoteSnapshot(
        projects: [RemoteProject(id: "P", name: "Yardlet", kind: .project)],
        tasks: [
            RemoteTask(id: "A", title: "Approve the migration", harness: "claude-code", harnessName: "Claude Code",
                       projectId: "P", attention: .active, indicator: .running, running: true, lastActivityAt: 2),
            RemoteTask(id: "B", title: "Fix the footer", harness: "codex", harnessName: "Codex",
                       projectId: "P", attention: .unread, indicator: .unread, unread: true, lastActivityAt: 1)
        ],
        newTask: RemoteNewTask(harness: "codex", harnessName: "Codex"))

    private var handler: (@Sendable (RemoteBridgeChange) -> Void)?
    private var current = FakeBridge.snapshot
    private var shown: Set<String> = []
    private(set) var seenElsewhere: [String] = []

    func show(_ taskIDs: Set<String>) { shown = taskIDs }
    func shownTaskIDs(among taskIDs: Set<String>) -> Set<String> { shown.intersection(taskIDs) }
    func taskSeenElsewhere(_ taskID: String) { seenElsewhere.append(taskID) }
    private var conversations: [String: RemoteConversation] = [:]
    private var fullConversations: [String: RemoteConversation] = [:]
    private var earlier: [String: RemoteConversation] = [:]
    private var nextFailure: RemoteError?
    private(set) var commands: [RemoteCommand] = []
    private(set) var watchedRails: Set<String> = []
    private(set) var watchedTasks: Set<String> = []
    private(set) var preparedTasks: [String] = []
    private(set) var createdTasks: [(projectID: String, text: String)] = []
    private var details: [String: RemoteItemDetail] = [:]
    private var fileScopes: [String: RemoteFileScope] = [:]
    private var outputs: [String: [RemoteOutput]] = [:]
    private var tabs: [RemoteBrowserTab] = [RemoteBrowserTab(tabId: "T1", title: "Sign in", active: true),
                                            RemoteBrowserTab(tabId: "T2", title: "Docs")]
    var picture = Data("one".utf8)
    private(set) var watchedTabs: Set<RemoteTabWatch> = []
    private(set) var captures = 0
    private(set) var captureStarts: [Date] = []
    private var heldCaptures: [CheckedContinuation<Void, Never>]?
    private(set) var tabInputs: [RemoteTabInput] = []
    private(set) var inputPermits: [UUID] = []
    var inputDelay: Duration = .zero
    private(set) var permitsAtEnd: [Bool] = []
    var listDelay: Duration = .zero
    private var listGate: PermissionPersistenceGate?
    func setListGate(_ gate: PermissionPersistenceGate) { listGate = gate }

    func setChangeHandler(_ handler: @escaping @Sendable (RemoteBridgeChange) -> Void) { self.handler = handler }
    func snapshot() -> RemoteSnapshot { current }
    func conversation(of taskID: String) -> RemoteConversation? { conversations[taskID] }
    func conversation(of taskID: String, detail: RemoteConversationDetail) -> RemoteConversation? {
        detail == .full ? fullConversations[taskID] ?? conversations[taskID] : conversations[taskID]
    }
    func prepareConversation(of taskID: String) { preparedTasks.append(taskID) }
    func loadEarlierConversation(of taskID: String) {
        if let earlier = earlier.removeValue(forKey: taskID) { conversations[taskID] = earlier }
    }
    func setWatchedRailTasks(_ taskIDs: Set<String>) { watchedRails = taskIDs }
    private var railGate: PermissionPersistenceGate?
    func setRailGate(_ gate: PermissionPersistenceGate) { railGate = gate }
    func taskRail(taskID: String) async -> Result<RemoteRailFacts, RemoteError> {
        await railGate?.waitIfArmed()
        guard current.tasks.contains(where: { $0.id == taskID }) else { return .failure(RemoteError(.notFound)) }
        var facts = RemoteRailFacts()
        facts.accountName = "Display name only"
        return .success(facts)
    }
    func setWatchedTasks(_ taskIDs: Set<String>) { watchedTasks = taskIDs }
    private var performGate: PermissionPersistenceGate?
    func setPerformGate(_ gate: PermissionPersistenceGate) { performGate = gate }
    func perform(_ command: RemoteCommand) async -> RemoteError? {
        let failure = nextFailure
        nextFailure = nil
        await performGate?.waitIfArmed()
        commands.append(command)
        return failure
    }

    func saveScheduledTask(scheduleID: String?, definition: Data, settings: [String: String], confirmed: Bool) -> Result<String, RemoteError> {
        confirmations.append(confirmed)
        return .success(scheduleID ?? "created-schedule")
    }
    func deleteScheduledTasks(scheduleIDs: [String], completedOnly: Bool, confirmed: Bool) -> RemoteError? {
        confirmed ? nil : RemoteError(.notAllowed)
    }

    func createTask(_ start: RemoteTaskStart) -> Result<String, RemoteError> {
        if let nextFailure { self.nextFailure = nil; return .failure(nextFailure) }
        if let refusal = confirming(start.settings["permissionMode"], start.confirmed) { return .failure(refusal) }
        createdTasks.append((start.projectID, start.text))
        return .success("NEW-\(createdTasks.count)")
    }
    func itemDetail(taskID: String, itemID: String) -> Result<RemoteItemDetail, RemoteError> {
        details["\(taskID)/\(itemID)"].map { .success($0) } ?? .failure(RemoteError(.notFound))
    }
    func setTaskSetting(taskID: String, setting: String, value: String, confirmed: Bool) -> Result<[RemoteSetting], RemoteError> {
        confirming(value, confirmed).map { .failure($0) } ?? .success([])
    }

    private(set) var confirmations: [Bool] = []
    private func confirming(_ value: String?, _ confirmed: Bool) -> RemoteError? {
        confirmations.append(confirmed)
        guard value == "bypassPermissions", !confirmed else { return nil }
        return RemoteError(.notAllowed, "Confirm it first", reason: .confirmation, setting: "permissionMode")
    }

    func taskOutputs(taskID: String) -> Result<[RemoteOutput], RemoteError> {
        guard !fileScopes.isEmpty else { return .failure(RemoteError(.unavailable)) }
        return outputs[taskID].map { .success($0) } ?? .failure(RemoteError(.notFound))
    }
    func fileScope(taskID: String) -> Result<RemoteFileScope, RemoteError> {
        guard !fileScopes.isEmpty else { return .failure(RemoteError(.unavailable)) }
        return fileScopes[taskID].map { .success($0) } ?? .failure(RemoteError(.notFound))
    }
    struct Write: Sendable { var path: String; var data: Data; var permitHeld: Bool }
    private(set) var writes: [Write] = []
    func writeFile(taskID: String, path: String, data: Data, sha256: String, permit: RemoteFileWritePermit) -> RemoteError? {
        writes.append(Write(path: path, data: data, permitHeld: permit.isValid))
        defer { nextFailure = nil }
        return nextFailure
    }

    func browserTabs(taskID: String) async -> Result<[RemoteBrowserTab], RemoteError> {
        await listGate?.waitIfArmed()
        if listDelay > .zero { try? await Task.sleep(for: listDelay) }
        return taskID == "A" ? .success(tabs) : taskID == "B" ? .success([]) : .failure(RemoteError(.notFound))
    }
    private(set) var unopenedLists = 0
    func browserTabList(taskID: String) async -> Result<[RemoteBrowserTab], RemoteError> {
        unopenedLists += 1
        return await browserTabs(taskID: taskID)
    }
    func setWatchedTabs(_ watches: Set<RemoteTabWatch>) { watchedTabs = watches }
    func captureTab(taskID: String, tabID: String, maxWidth: Int, maxHeight: Int) async -> Result<RemoteTabFrame, RemoteError> {
        captures += 1
        let isCoarse = coarseWithin.map { window in captureStarts.last.map { Date().timeIntervalSince($0) < window } ?? false } ?? false
        captureStarts.append(Date())
        if heldCaptures != nil { await withCheckedContinuation { heldCaptures?.append($0) } }
        if failingCaptures > 0 {
            failingCaptures -= 1
            return .failure(RemoteError(.unavailable, "The page moved"))
        }
        return .success(RemoteTabFrame(image: isCoarse ? picture + Data(" coarse".utf8) : picture, width: maxWidth,
                                       height: maxWidth / 2, viewportWidth: 1280, viewportHeight: 640, isCoarse: isCoarse))
    }
    var nextInputError: RemoteError?
    var nextScrollError: RemoteError?
    func tabInput(taskID: String, tabID: String, input: RemoteTabInput, permit: RemoteTabPermit) async -> RemoteError? {
        tabInputs.append(input)
        inputPermits.append(permit.id)
        if inputDelay > .zero { try? await Task.sleep(for: inputDelay) }
        permitsAtEnd.append(permit.isValid)
        if input.kind == .scroll, let error = nextScrollError { nextScrollError = nil; return error }
        defer { nextInputError = nil }
        return nextInputError
    }
    func setDelays(input: Duration = .zero, list: Duration = .zero) {
        inputDelay = input
        listDelay = list
    }
    func setNextInputError(_ error: RemoteError) { nextInputError = error }
    func setNextScrollError(_ error: RemoteError) { nextScrollError = error }
    func holdCaptures() { heldCaptures = heldCaptures ?? [] }
    func releaseCaptures() {
        let held = heldCaptures ?? []
        heldCaptures = nil
        held.forEach { $0.resume() }
    }
    func setTabs(_ tabs: [RemoteBrowserTab]) { self.tabs = tabs }
    func setPicture(_ picture: Data) { self.picture = picture }
    private var coarseWithin: TimeInterval?
    func takeCoarsePictures(within window: TimeInterval) { coarseWithin = window }
    private var failingCaptures = 0
    func failCaptures(_ count: Int) { failingCaptures = count }
    private var tabPermission: RemoteTabPermission? = RemoteTabPermission(prompt: 7, origin: "https://meet.google.com",
                                                                          permissions: ["camera", "microphone"])
    private(set) var permissionAnswers: [RemoteTabPermissionAnswer] = []
    private(set) var printCancels = 0
    func cancelTabPrint(taskID: String, tabID: String, permit: RemoteTabPermit) async -> RemoteError? {
        printCancels += 1
        return nil
    }
    func answerTabPermission(taskID: String, tabID: String, prompt: Int, answer: RemoteTabPermissionAnswer,
                             permit: RemoteTabPermit) async -> Result<RemoteTabPermission, RemoteError> {
        guard taskID == "A", tabID == "T1", let asked = tabPermission, asked.prompt == prompt else {
            return .failure(RemoteError(.notFound))
        }
        tabPermission = nil
        permissionAnswers.append(answer)
        return .success(asked)
    }

    private(set) var watchesHostSettings = false
    private(set) var hostSettingsPage = RemoteHostSettings(
        writable: false,
        values: ["follow_up_behavior": "queue"],
        instructions: .init(text: "Prefer small changes.", hasEvaluation: true))
    private(set) var cliUpdateActions: [(action: String, harness: String?)] = []

    func hostSettings() -> Result<RemoteHostSettings, RemoteError> {
        .success(hostSettingsPage)
    }
    func setWatchesHostSettings(_ watching: Bool) {
        watchesHostSettings = watching
    }
    func setHostSetting(setting: String, value: String, confirmed: Bool) -> Result<RemoteHostSettings, RemoteError> {
        if let nextFailure { self.nextFailure = nil; return .failure(nextFailure) }
        hostSettingsPage.values[setting] = value
        return .success(hostSettingsPage)
    }
    func saveHostInstructions(text: String) -> Result<RemoteHostSettings, RemoteError> {
        if let nextFailure { self.nextFailure = nil; return .failure(nextFailure) }
        hostSettingsPage.instructions?.text = text
        return .success(hostSettingsPage)
    }
    func hostCLIUpdate(action: String, harness: String?) -> Result<RemoteHostSettings, RemoteError> {
        if let nextFailure { self.nextFailure = nil; return .failure(nextFailure) }
        cliUpdateActions.append((action, harness))
        return .success(hostSettingsPage)
    }

    func setDetail(_ detail: RemoteItemDetail, task: String, item: String) { details["\(task)/\(item)"] = detail }
    private(set) var mailFileReads = 0
    private var mailFileReadable = true
    private var mailFilesGeneration = 0
    private var changesMailFilesWhileReading = false
    func mailFileGeneration(data: Data?) -> Int? { mailFileReadable ? mailFilesGeneration : nil }
    func setMailFileReadable(_ readable: Bool) { mailFileReadable = readable }
    func changeMailFilesWhileReading() { changesMailFilesWhileReading = true }
    func mailAttachment(data: Data?) -> Result<RemoteMailFile, RemoteError> {
        mailFileReads += 1
        if changesMailFilesWhileReading {
            changesMailFilesWhileReading = false
            mailFilesGeneration += 1
        }
        return .success(RemoteMailFile(name: "plan.pdf", mediaType: "application/pdf",
                                       data: Data((0..<9_437_184).map { UInt8($0 % 251) })))
    }
    func setFiles(_ scope: RemoteFileScope, outputs: [RemoteOutput], for taskID: String) {
        fileScopes[taskID] = scope
        self.outputs[taskID] = outputs
    }
    func setSnapshot(_ snapshot: RemoteSnapshot) { current = snapshot }
    func setConversation(_ conversation: RemoteConversation?, for taskID: String, detail: RemoteConversationDetail = .basic) {
        if detail == .full { fullConversations[taskID] = conversation } else { conversations[taskID] = conversation }
    }
    func setEarlier(_ conversation: RemoteConversation, for taskID: String) { earlier[taskID] = conversation }
    func failNext(_ error: RemoteError) { nextFailure = error }
    func signal(_ change: RemoteBridgeChange) { handler?(change) }
    func say(each states: [RemoteConversation], for taskID: String) {
        for state in states {
            setConversation(state, for: taskID)
            signal(.conversation(taskID))
        }
    }

    private(set) var watchingHostAccounts = false
    private(set) var hostAccountsRefreshHarnesses: [[String]] = []
    private(set) var hostAccountChanges: [(harness: String?, accountID: String?, automaticAssignment: Bool?, settingID: String?, enabled: Bool?)] = []
    private(set) var hostRuntimeChanges: [(harness: String, choiceID: String)] = []
    private(set) var hostConnectorChanges: [(id: String, enabled: Bool)] = []
    private(set) var hostConnectorActions: [(id: String, action: RemoteConnectorAction, confirmed: Bool)] = []
    private(set) var connectorSetupRequests: [(request: RemoteConnectorSetupRequest, owner: String)] = []
    private(set) var cancelledConnectorSetupOwners: [String] = []
    private var connectorSetupOwners: [String: String] = [:]
    private var holdConnectorSetup = false
    private var connectorSetupContinuation: CheckedContinuation<Void, Never>?
    var connectorSetupWaiting: Bool { connectorSetupContinuation != nil }
    func holdNextConnectorSetup() { holdConnectorSetup = true }
    func releaseConnectorSetup() { connectorSetupContinuation?.resume(); connectorSetupContinuation = nil }
    private var accountsState: RemoteAccountsState = {
        var account = RemoteAccount(id: "acc-1", name: "secret-account@example.com", current: true, available: true)
        account.state = .signedIn
        account.harness = "claude-code"
        return RemoteAccountsState(
            accounts: [account],
            harnesses: [RemoteHarnessRuntime(harness: "claude-code", installed: true, label: "Default — 2.1.80")],
            connectors: [RemoteConnectorInfo(
                id: "00000000-0000-4000-8000-000000000001", name: "GitHub", slug: "github",
                status: "connected", authorization: "oauth", toolCount: 12, enabled: true
            )],
            picksNewTaskAccount: true,
            continuesAtUsageLimit: true,
            movesTasksToAccountWithRoom: false,
            claudeAIConnectors: true
        )
    }()

    func setWatchingHostAccounts(_ watching: Bool) { watchingHostAccounts = watching }
    func hostAccounts(refreshHarnesses: [String]) async -> Result<RemoteAccountsState, RemoteError> {
        hostAccountsRefreshHarnesses.append(refreshHarnesses)
        return .success(accountsState)
    }
    func setHostAccount(harness: String?, accountID: String?, automaticAssignment: Bool?, settingID: String?, enabled: Bool?) -> Result<RemoteAccountsState, RemoteError> {
        hostAccountChanges.append((harness, accountID, automaticAssignment, settingID, enabled))
        return .success(accountsState)
    }
    func setHostHarnessRuntime(harness: String, choiceID: String) -> Result<RemoteAccountsState, RemoteError> {
        hostRuntimeChanges.append((harness, choiceID))
        return .success(accountsState)
    }
    func setHostConnector(id: String, enabled: Bool) -> Result<RemoteAccountsState, RemoteError> {
        hostConnectorChanges.append((id, enabled))
        return .success(accountsState)
    }
    func hostConnectorAction(id: String, action: RemoteConnectorAction, confirmed: Bool) -> Result<RemoteAccountsState, RemoteError> {
        hostConnectorActions.append((id, action, confirmed))
        return .success(accountsState)
    }
    func connectorSetup(_ request: RemoteConnectorSetupRequest, owner: String) async -> Result<RemoteConnectorSetupState, RemoteError> {
        connectorSetupRequests.append((request, owner))
        if holdConnectorSetup {
            holdConnectorSetup = false
            await withCheckedContinuation { connectorSetupContinuation = $0 }
        }
        if request.action == .start { connectorSetupOwners[request.operationID] = owner }
        guard connectorSetupOwners[request.operationID] == owner else { return .failure(RemoteError(.notFound)) }
        return .success(.init(operationID: request.operationID,
                              step: .init(id: UUID().uuidString, kind: .open,
                                          url: "https://example.com/sign-in?state=private-oauth-state")))
    }
    func cancelConnectorSetups(owner: String) {
        cancelledConnectorSetupOwners.append(owner)
        connectorSetupOwners = connectorSetupOwners.filter { $0.value != owner }
    }
}

struct TaskFiles {
    let root: String
    var folder: String { root + "/project" }
    var summary: String { root + "/outside/summary.pdf" }
    var scope: RemoteFileScope {
        RemoteFileScope(folder: URL(filePath: folder, directoryHint: .isDirectory),
                        otherFolders: [URL(filePath: root + "/other", directoryHint: .isDirectory)],
                        outputs: [URL(filePath: summary)])
    }

    init() throws {
        let made = FileManager.default.temporaryDirectory.appending(path: "remote-files-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        root = try XCTUnwrap(RemoteFileReader.realPath(made.path(percentEncoded: false)))
        for (path, text) in [("project/notes.txt", "notes"), ("project/docs/report.md", "# Report"), ("other/data.csv", "a,b\n1,2\n"),
                             ("outside/secret.txt", "secret"), ("outside/summary.pdf", "%PDF-1.4\n"), ("project2/x.txt", "beside")] {
            let url = URL(filePath: root + "/" + path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try FileManager.default.createSymbolicLink(atPath: root + "/project/latest.md", withDestinationPath: "docs/report.md")
        try FileManager.default.createSymbolicLink(atPath: root + "/project/escape.txt", withDestinationPath: "../outside/secret.txt")
        XCTAssertEqual(mkfifo(root + "/project/pipe", 0o600), 0)
    }

    func remove() {
        try? FileManager.default.removeItem(atPath: root)
    }
}

struct ServerHarness {
    let server: RemoteServer
    let bridge = FakeBridge()
    let devices: RemoteDeviceStore
    let audit: RemoteAuditLog
    let auditURL: URL

    init(clock: RemoteTestClock = RemoteTestClock(), serving other: (any RemoteBridge)? = nil,
         devices: RemoteDeviceStore = RemoteDeviceStore(fileURL: nil),
         configure: (inout RemoteServer.Configuration) -> Void = { _ in }) async throws {
        self.devices = devices
        auditURL = FileManager.default.temporaryDirectory.appending(path: "remote-server-\(UUID().uuidString)/audit.log")
        audit = RemoteAuditLog(fileURL: auditURL)
        var configuration = RemoteServer.Configuration(server: RemoteServerInfo(name: "Test Mac", appVersion: "test"))
        configuration.tasksInterval = .milliseconds(10)
        configuration.conversationInterval = .milliseconds(10)
        configuration.sweepInterval = .seconds(3600)
        configuration.olderWait = 2
        configuration.windowLimits = .init(maxTurns: 10)
        configuration.tabFrameInterval = 0.02
        configuration.tabFrameIdleInterval = 0.08
        configure(&configuration)
        server = RemoteServer(configuration: configuration, bridge: other ?? bridge, devices: devices, audit: audit,
                              now: { clock.now })
        await server.start()
    }

    func send(_ text: String, on channel: TestChannel) async {
        guard let id = channel.id else { return }
        await server.receive(Data(text.utf8), on: id)
    }

    func authenticatedPhone(proving: Bool = true, key: Data = Data(RemoteRandom.bytes(32))) async throws -> TestChannel {
        _ = await devices.addSecure(name: "Phone", publicKey: key, platform: nil)
        let phone = TestChannel()
        guard case let .accepted(id, _) = await server.acceptHandshake(RemoteHandshakeHello(name: "Phone"), publicKey: key,
                                                                      channel: phone, path: .local) else {
            throw TestChannel.TimedOut(description: "The handshake was refused")
        }
        phone.id = id
        if proving {
            await send(#"{"id":"proof","type":"ping"}"#, on: phone)
            _ = try await phone.response("proof")
        }
        return phone
    }
}

final class PermissionEvents: @unchecked Sendable {
    struct Value: Equatable { var device: String; var permissions: RemoteDevicePermissions }
    private let lock = NSLock()
    private var recorded: [Value] = []
    var values: [Value] { lock.withLock { recorded } }
    func append(_ device: String, _ permissions: RemoteDevicePermissions) {
        lock.withLock { recorded.append(Value(device: device, permissions: permissions)) }
    }
}

actor PermissionPersistenceGate {
    private var armed = false
    private var continuation: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { continuation != nil }
    func arm() { armed = true }
    func waitIfArmed() async {
        guard armed else { return }
        armed = false
        await withCheckedContinuation { continuation = $0 }
    }
    func release() { continuation?.resume(); continuation = nil }
}

private final class PermissionCommitGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var armed = false
    private var waiting = false
    var isWaiting: Bool {
        condition.lock()
        defer { condition.unlock() }
        return waiting
    }
    func arm() { condition.lock(); armed = true; condition.unlock() }
    func waitIfArmed() {
        condition.lock()
        defer { condition.unlock() }
        guard armed else { return }
        armed = false
        waiting = true
        while waiting { condition.wait() }
    }
    func release() { condition.lock(); waiting = false; condition.broadcast(); condition.unlock() }
}
