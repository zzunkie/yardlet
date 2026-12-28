import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import NativeHarnessClient

final class HermesPersonalAgentTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "hermes-\(UUID().uuidString)", directoryHint: .isDirectory)
        for name in ["alpha", "beta"] {
            try FileManager.default.createDirectory(at: root.appending(path: "profiles/\(name)"), withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var memory: HermesMemoryFiles { HermesMemoryFiles(folders: HermesProfileFolders(root: root)) }

    private func path(_ profile: String) -> JSONValue {
        .string(root.appending(path: "profiles/\(profile)").path(percentEncoded: false))
    }

    private func rootGateway(_ names: [String] = ["alpha"]) -> FakeHermesGateway {
        var rows: [JSONValue] = [.object(["name": .string("default"), "path": .string(root.path(percentEncoded: false)),
                                          "is_default": .bool(true)])]
        for name in names {
            rows.append(.object(["name": .string(name), "path": path(name), "display_name": .string(name.capitalized),
                                 "canonical_session": .object(["id": .string("s-\(name)"), "resolved_id": .string("s-\(name)")])]))
        }
        rows.append(.object(["name": .string("outside"), "path": .string("/tmp/elsewhere")]))
        return FakeHermesGateway(["profiles.list": .object(["profiles": .array(rows), "install_id": .string("mac")])])
    }

    private func service(_ host: FakeHermesHost) -> HermesPersonalAgentService {
        HermesPersonalAgentService(attacher: host, dialer: host, memory: memory, clientVersion: "1.0.0",
            timing: HermesGatewayTiming(firstRetry: .milliseconds(20), longestRetry: .milliseconds(80),
                                        changeInterval: .milliseconds(10)))
    }

    func testAttachReplyIsCheckedBeforeAnythingDialsIt() {
        let ticket = HermesGatewayEndpoint.ticketPrefix + "abc"
        let good = #"{"url":"ws://127.0.0.1:9119/api/ws","protocol":"hermes-gateway-v1","protocols":["hermes-gateway-v1","\#(ticket)"],"endpoint":{"profile_id":"p","instance_id":"i"}}"#
        guard case let .attached(endpoint) = HermesGatewayAttachReply.outcome(exitCode: 0, stdout: "notice\n" + good) else {
            return XCTFail("A loopback attach reply attaches")
        }
        XCTAssertEqual(endpoint.profileID, "p")
        XCTAssertFalse(String(describing: endpoint).contains("abc"), "The ticket stays out of descriptions")
        XCTAssertEqual(HermesGatewayAttachReply.outcome(exitCode: 2, stdout: ""), .unsupported,
                       "An older Hermes without gateway attach is left out quietly")
        XCTAssertEqual(HermesGatewayAttachReply.outcome(exitCode: 3, stdout: #"{"state":"absent","message":"gateway absent"}"#),
                       .notRunning)
        for url in ["ws://example.com:9119/api/ws", "http://127.0.0.1:9119/api/ws", "ws://127.0.0.1:9119/other",
                    "ws://user@127.0.0.1:9119/api/ws", "ws://127.0.0.1:9119/api/ws?ticket=abc"] {
            let reply = good.replacingOccurrences(of: "ws://127.0.0.1:9119/api/ws", with: url)
            XCTAssertEqual(HermesGatewayAttachReply.outcome(exitCode: 0, stdout: reply), .notRunning, url)
        }
        XCTAssertTrue(HermesGatewayEndpoint.isAllowed(URL(string: "wss://hermes.example.com/api/ws")!))
        XCTAssertNil(HermesGatewayEndpoint(url: URL(string: "ws://[::1]:1/api/ws")!, protocols: ["hermes-gateway-v1", "other"]))
    }

    func testGatewayRoundTripCoversRoomsRequestsAndSchedules() async throws {
        let alpha = FakeHermesGateway([
            "session.resume": .object([
                "session_id": .string("s-alpha"), "execution_generation": .integer(3), "running": .bool(true),
                "messages": .array([
                    .object(["role": .string("user"), "text": .string("Plan my week"), "row_id": .integer(1), "timestamp": .number(10)]),
                    .object(["role": .string("assistant"), "text": .string("Sure."), "row_id": .integer(2)]),
                    .object(["role": .string("tool"), "text": .string("tool output")]),
                    .object(["role": .string("user"), "text": .string("hidden"), "display_kind": .string("hidden")])
                ]),
                "inflight": .object(["assistant": .string("Checking your calendar"), "streaming": .bool(true), "user": .string("")]),
                "prompts": .array([.object(["kind": .string("approval"), "prompt_id": .string("p1"),
                    "execution_generation": .integer(3), "choices": .array([.string("once"), .string("deny")]),
                    "command": .string("rm -rf build"), "description": .string("Remove the build folder")])]),
                "open_requests": .array([.object(["id": .string("srq-1"), "method": .string("approval"),
                    "params": .object(["request_id": .string("r9"), "command": .string("ls"), "description": .string("List files")])])])
            ]),
            "session.steer": .object(["status": .string("queued"), "text": .string("Also Friday"),
                                      "execution_generation": .integer(3), "authority_epoch": .integer(1)]),
            "prompt.submit": .object(["admission_id": .string("a1"), "status": .string("queued")]),
            "approval.respond": .object(["status": .string("resolved"), "prompt_id": .string("p1")]),
            "clarify.respond": .object(["status": .string("resolved"), "prompt_id": .string("q1")]),
            "cron.manage": .object(["jobs": .array([
                .object(["job_id": .string("j1"), "name": .string("Morning brief"), "enabled": .bool(true),
                         "schedule": .string("0 8 * * *"), "provider": .string("openrouter"), "model": .string("small-model")]),
                .object(["job_id": .string("j2"), "prompt_preview": .string("Check mail"), "enabled": .bool(false)]),
                .object(["job_id": .string("j3"), "name": .string("Post digest"), "enabled": .bool(true),
                         "last_status": .string("blocked_config"),
                         "last_error": .string("[blocked_config] Missing credential for the notion toolset")])])]),
            "session.control.read": .object(["control": .object(["heartbeat": .object([
                "prompt": .string("Check the deploy"), "status": .string("active"), "interval_seconds": .integer(600),
                "fire_count": .integer(2)])])]),
            "cron.status": .object(["status": .string("completed"), "result": .null]),
            "cron.submit": .object(["session_id": .string("s-alpha"), "admission_id": .string("c1")]),
            "cron.cancel": .object(["ok": .bool(true)])
        ])
        let roots = rootGateway()
        let host = FakeHermesHost(["default": roots, "alpha": alpha])
        let hermes = service(host)

        let agents = try await hermes.agents()
        XCTAssertEqual(agents.map(\.id), [PersonalAgentIdentity(accountID: "mac", userID: "local", agentID: "alpha",
                                                                roomID: "alpha", provider: .hermes)],
                       "The default profile and a profile outside the Hermes folder are not personal agents")
        let agent = try XCTUnwrap(agents.first)
        XCTAssertEqual(agent.name, "Alpha")
        XCTAssertEqual(agent.rootThreadID, "s-alpha")
        XCTAssertEqual(agent.capabilities, .hermes)
        XCTAssertEqual(host.attachments.first?.mode, .start)
        XCTAssertEqual(roots.calls("profiles.list").first?["include_sessions"], .bool(true))
        let hello = try XCTUnwrap(roots.calls("client.capabilities").first)
        XCTAssertEqual(hello["server_requests"], .bool(true))
        XCTAssertEqual(hello["client"]?["name"], .string("yardlet"))
        XCTAssertEqual(roots.liveSockets, 0, "Listing closes its connection")

        var changes = await hermes.updates(for: agent).makeAsyncIterator()
        let live = await hermes.liveState(for: agent)
        let page = try await hermes.messages(for: agent, before: nil)
        XCTAssertEqual(page.messages.map(\.id), ["row-1", "row-2", "inflight-s-alpha", "prompt-p1", "prompt-r9"])
        XCTAssertEqual(page.messages.map(\.author), [.person, .agent, .agent, .agent, .agent])
        XCTAssertEqual(page.messages[2].text, "Checking your calendar", "The running turn comes back after a reconnect")
        let approval = try XCTUnwrap(page.messages[3].inputRequest.flatMap(DotsInputRequest.init))
        guard case let .approval(shown) = approval.kind else { return XCTFail("An approval shows as an approval card") }
        XCTAssertTrue(shown.persist.isEmpty, "Hermes approvals never offer Always allow")
        XCTAssertEqual(alpha.calls("session.resume").first?["session_id"], .string("s-alpha"))
        var states = live.makeAsyncIterator()
        _ = await states.next()

        alpha.push(request: "srq-2", method: "sudo", params: .object(["command": .string("whoami")]))
        try await waitUntil { alpha.clientReplies.contains { $0["id"] == .string("srq-2") } }
        XCTAssertEqual(alpha.clientReplies.first { $0["id"] == .string("srq-2") }?["error"]?["code"], .integer(-32601),
                       "Yardlet never answers for a password or a secret")

        let steer = PersonalAgentSubmission(text: "Also Friday")
        let steered = try await hermes.send(steer, to: agent)
        XCTAssertEqual(steered.id, "sent-" + steer.requestID)
        let steerCall = try XCTUnwrap(alpha.calls("session.steer").first)
        XCTAssertEqual(steerCall["execution_generation"], .integer(3))
        XCTAssertTrue(alpha.calls("prompt.submit").isEmpty, "Text sent while the agent works steers its turn")

        alpha.answer("session.history", .object(["count": .integer(4), "messages": .array([
            .object(["role": .string("user"), "text": .string("Plan my week"), "row_id": .integer(1)]),
            .object(["role": .string("assistant"), "text": .string("Sure."), "row_id": .integer(2)]),
            .object(["role": .string("user"), "text": .string("Also Friday"), "row_id": .integer(3)]),
            .object(["role": .string("assistant"), "text": .string("Done."), "row_id": .integer(4)])])]))
        alpha.push(event: "message.delta", session: "s-alpha", payload: .object(["text": .string("…")]))
        alpha.push(event: "message.complete", session: "s-alpha", payload: .object(["text": .string("Done."),
            "persisted_turn": .object(["row_ids": .array([]), "complete": .bool(true), "user_row_id": .integer(3),
                                       "submission_id": .string(steer.requestID)])]))
        try await waitUntil { !alpha.calls("session.history").isEmpty }
        try await waitUntil {
            let ids = try await hermes.messages(for: agent, before: nil).messages.map(\.id)
            return ids == ["row-1", "row-2", "sent-" + steer.requestID, "row-4", "prompt-r9"]
        }
        let changed = await changes.next()
        XCTAssertNotNil(changed)

        let next = PersonalAgentSubmission(text: "Thanks")
        _ = try await hermes.send(next, to: agent)
        XCTAssertEqual(alpha.calls("prompt.submit").first?["submission_id"], .string(next.requestID))
        XCTAssertEqual(alpha.calls("prompt.submit").first?["session_id"], .string("s-alpha"))

        let always = DotsInputResult(action: .accept, content: .null, meta: .object(["persist": .string("always")]))
        let inspected = try await hermes.inspectRequest(in: "prompt-r9", for: agent)
        XCTAssertTrue(inspected.isAnswerable)
        await XCTAssertThrowsErrorAsync(try await hermes.respond(always, fingerprint: try XCTUnwrap(inspected.fingerprint),
                                                                in: "prompt-r9", for: agent))
        let declined = try await hermes.respond(.decline, fingerprint: try XCTUnwrap(inspected.fingerprint),
                                                in: "prompt-r9", for: agent)
        XCTAssertEqual(declined, .applied)
        try await waitUntil { alpha.clientReplies.contains { $0["id"] == .string("srq-1") } }
        XCTAssertEqual(alpha.clientReplies.first { $0["id"] == .string("srq-1") }?["result"]?["choice"], .string("deny"))

        alpha.push(event: "clarify.request", session: "s-alpha", payload: .object(["kind": .string("clarify"),
            "prompt_id": .string("q1"), "execution_generation": .integer(4), "question": .string("Which day?"),
            "choices": .array([.string("Thursday"), .string("Friday")])]))
        try await waitUntil { try await hermes.messages(for: agent, before: nil).messages.contains { $0.id == "prompt-q1" } }
        let question = try await hermes.messages(for: agent, before: nil).messages.first { $0.id == "prompt-q1" }
        guard case .form = try XCTUnwrap(question?.inputRequest.flatMap(DotsInputRequest.init)).kind else {
            return XCTFail("A clarify question with choices shows as a form")
        }
        let asked = try await hermes.inspectRequest(in: "prompt-q1", for: agent)
        _ = try await hermes.respond(DotsInputResult(action: .accept, content: .object(["answer": .string("Friday")]), meta: .null),
                                     fingerprint: try XCTUnwrap(asked.fingerprint), in: "prompt-q1", for: agent)
        let clarified = try XCTUnwrap(alpha.calls("clarify.respond").first)
        XCTAssertEqual(clarified["answer"], .string("Friday"))
        XCTAssertEqual(clarified["execution_generation"], .integer(4))

        alpha.push(event: "approval.request", session: "s-alpha", payload: .object(["kind": .string("approval"),
            "prompt_id": .string("p2"), "execution_generation": .integer(4), "command": .string("git push")]))
        try await waitUntil { try await hermes.messages(for: agent, before: nil).messages.contains { $0.id == "prompt-p2" } }
        let pushing = try await hermes.inspectRequest(in: "prompt-p2", for: agent)
        _ = try await hermes.respond(DotsInputResult(action: .accept, content: .null, meta: .null),
                                     fingerprint: try XCTUnwrap(pushing.fingerprint), in: "prompt-p2", for: agent)
        XCTAssertEqual(alpha.calls("approval.respond").first?["choice"], .string("once"))
        XCTAssertEqual(alpha.calls("approval.respond").first?["prompt_id"], .string("p2"))
        let gone = try await hermes.inspectRequest(in: "prompt-p2", for: agent)
        XCTAssertTrue(gone.isClosed)

        alpha.push(request: "srq-3", method: "clarify", params: .object(["questions": .array([
            .object(["qid": .string("day"), "question": .string("Which day?"), "choices": .array([.string("Mon"), .string("Tue")])]),
            .object(["qid": .string("note"), "question": .string("Anything else?")])])]))
        alpha.push(request: "srq-4", method: "clarify", params: .object(["session_id": .string("someone-else"),
            "questions": .array([.object(["qid": .string("x"), "question": .string("Other session")])])]))
        try await waitUntil { try await hermes.messages(for: agent, before: nil).messages.contains { $0.id == "prompt-request-srq-3" } }
        try await waitUntil { alpha.clientReplies.contains { $0["id"] == .string("srq-4") } }
        XCTAssertEqual(alpha.clientReplies.first { $0["id"] == .string("srq-4") }?["error"]?["code"], .integer(-32601),
                       "A question for another session is refused, not left waiting")
        let batch = try await hermes.inspectRequest(in: "prompt-request-srq-3", for: agent)
        await XCTAssertThrowsErrorAsync(try await hermes.respond(DotsInputResult(action: .accept,
            content: .object(["day": .string("Sun"), "note": .string("no")]), meta: .null),
            fingerprint: try XCTUnwrap(batch.fingerprint), in: "prompt-request-srq-3", for: agent))
        _ = try await hermes.respond(DotsInputResult(action: .accept, content: .object(["day": .string("Tue"),
            "note": .string("Bring snacks")]), meta: .null), fingerprint: try XCTUnwrap(batch.fingerprint),
            in: "prompt-request-srq-3", for: agent)
        try await waitUntil { alpha.clientReplies.contains { $0["id"] == .string("srq-3") } }
        XCTAssertEqual(alpha.clientReplies.first { $0["id"] == .string("srq-3") }?["result"]?["answers"],
                       .object(["day": .string("Tue"), "note": .string("Bring snacks")]))

        let schedules = try await hermes.schedules(for: agent)
        XCTAssertEqual(schedules.map(\.title), ["Check the deploy", "Morning brief", "Check mail", "Post digest"])
        XCTAssertEqual(schedules.map(\.kind), [.heartbeat, .scheduled, .scheduled, .scheduled])
        XCTAssertEqual(schedules.map(\.isEnabled), [true, true, false, true])
        XCTAssertEqual(schedules[0].interval, 600)
        XCTAssertEqual(schedules[1].model, "openrouter · small-model", "A job shows the model it was pinned to")
        XCTAssertEqual(schedules[1].timing, "0 8 * * *")
        XCTAssertFalse(schedules[1].isBlocked)
        XCTAssertEqual(schedules[3].blockedReason, "Missing credential for the notion toolset")
        XCTAssertNil(HermesPersonalAgentService.heartbeat(.object(["control": .object(["heartbeat": .null])])))
        XCTAssertEqual(HermesPersonalAgentService.heartbeat(.object(["heartbeat": .object(["status": .string("active"),
            "interval_seconds": .number(90)])]))?.interval, 90)
        let status = try await hermes.cronStatus(session: "s-alpha", admission: "c1", for: agent)
        XCTAssertEqual(status["status"], .string("completed"))
        let submitted = try await hermes.submitCron(job: "j1", request: "r1", for: agent)
        XCTAssertEqual(submitted["admission_id"], .string("c1"))
        let cancelled = try await hermes.cancelCron(session: "s-alpha", admission: "c1", for: agent)
        XCTAssertTrue(cancelled)
        XCTAssertEqual(alpha.calls("cron.submit").first?["job_id"], .string("j1"))

        alpha.push(event: "message.start", session: "s-alpha")
        try await waitUntil {
            guard case let .state(state)? = await states.next() else { return false }
            return state?.threads.first?.isInProgressTurn == true
        }
        try await hermes.cancelTurn(for: agent)
        XCTAssertEqual(alpha.calls("session.interrupt").first?["execution_generation"], .integer(4))

        await hermes.stop()
        XCTAssertEqual(alpha.liveSockets, 0, "Stopping closes every gateway connection")
    }

    func testANewRoomStartsItsSessionAndAMissingGatewayStaysOffline() async throws {
        let roots = rootGateway(["beta"])
        roots.answer("profiles.list", .object(["profiles": .array([.object(["name": .string("beta"), "path": path("beta")])])]))
        let beta = FakeHermesGateway([
            "runtime.describe": .object(["session_create": .object(["sources": .array([.string("tui"), .string("gui")]),
                                                                    "parameters": .array([.string("client")])])]),
            "session.create": .object(["session_id": .string("s-new"), "execution_generation": .integer(1),
                                       "running": .bool(false), "messages": .array([])]),
            "prompt.submit": .object(["admission_id": .string("a1"), "status": .string("queued")])
        ])
        let host = FakeHermesHost(["default": roots, "beta": beta])
        let hermes = service(host)
        let listed = try await hermes.agents()
        let agent = try XCTUnwrap(listed.first)
        XCTAssertNil(agent.rootThreadID)
        let empty = try await hermes.messages(for: agent, before: nil)
        XCTAssertTrue(empty.messages.isEmpty)
        XCTAssertTrue(beta.calls("session.resume").isEmpty)
        _ = try await hermes.send(PersonalAgentSubmission(text: "Hello"), to: agent)
        let created = try XCTUnwrap(beta.calls("session.create").first)
        XCTAssertEqual(created["source"], .string("gui"))
        XCTAssertEqual(created["client"]?["name"], .string("yardlet"))
        XCTAssertEqual(beta.calls("prompt.submit").first?["session_id"], .string("s-new"))
        let withFile = PersonalAgentSubmission(text: "x", attachments: [
            PersonalAgentUploadedFile(fileID: "f", name: "a.txt", mimeType: "text/plain", sizeBytes: 1)])
        await XCTAssertThrowsErrorAsync(try await hermes.send(withFile, to: agent))

        beta.push(request: "srq-9", method: "approval", params: .object(["request_id": .string("r1"), "command": .string("ls")]))
        try await waitUntil { try await hermes.messages(for: agent, before: nil).messages.contains { $0.id == "prompt-r1" } }
        let pending = try await hermes.inspectRequest(in: "prompt-r1", for: agent)

        var updates = await hermes.updates(for: agent).makeAsyncIterator()
        beta.dropConnections()
        let reconnecting = await updates.next()
        guard case .reconnecting? = reconnecting else { return XCTFail("A dropped gateway reads as reconnecting") }
        var connected = false
        while let update = await updates.next() { if case .connected = update { connected = true; break } }
        XCTAssertTrue(connected)
        XCTAssertTrue(host.attachments.contains { $0.profile == "beta" && $0.mode == .recover }, "A reconnect recovers the gateway")
        XCTAssertEqual(beta.calls("session.resume").last?["session_id"], .string("s-new"), "A reconnect resumes the same session")
        do {
            _ = try await hermes.respond(.decline, fingerprint: try XCTUnwrap(pending.fingerprint), in: "prompt-r1", for: agent)
            XCTFail("A request the dropped connection carried cannot be answered on the new one")
        } catch {}
        _ = await hermes.roomUpdates(for: [agent])
        try await waitUntil { beta.liveSockets == 1 }
        await hermes.stop()
        XCTAssertEqual(beta.liveSockets, 0, "Stopping closes the watch's connection too")

        let old = FakeHermesHost(["default": roots])
        old.set(nil, outcome: .unsupported)
        let older = try await service(old).agents()
        XCTAssertTrue(older.isEmpty, "Without gateway attach Hermes adds nothing")
        let idle = FakeHermesHost(["default": roots])
        idle.set(nil, outcome: .notRunning)
        do {
            _ = try await service(idle).agents()
            XCTFail("A gateway that cannot start is a failure of this provider")
        } catch {
            XCTAssertEqual(error as? PersonalAgentFailure, .gatewayUnavailable)
        }
    }

    func testOnlyAHermesWithGatewayAttachIsOffered() async throws {
        let bin = root.appending(path: "bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        func script(_ name: String, _ body: String) throws -> URL {
            let url = bin.appending(path: name)
            try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path())
            return url
        }
        let current = try script("hermes-new", #"echo "usage: hermes gateway attach [--json] [--start] [--recover]""#)
        let older = try script("hermes-old", #"echo "invalid choice: 'attach'" >&2; exit 2"#)
        let support = HermesGatewaySupport()
        async let first = support.supportsAttach(current)
        async let second = support.supportsAttach(current)
        let both = await (first, second)
        XCTAssertTrue(both.0 && both.1, "Two windows asking at once share one check")
        let old = await support.supportsAttach(older)
        XCTAssertFalse(old, "A Hermes without gateway attach adds no provider")
        let attach = HermesGatewayCLIAttach(executable: try script("hermes-attach",
            #"echo '{"state":"absent","message":"gateway absent: not_running"}'; exit 3"#))
        let attached = await attach.attach(profile: "alpha", mode: .discover)
        XCTAssertEqual(attached, .notRunning)
        let slow = try script("hermes-slow", "sleep 30")
        let clock = ContinuousClock.now
        let stopped = Task { await HermesCLIRun.run(slow, arguments: [], timeout: .seconds(60)) }
        stopped.cancel()
        let ended = await stopped.value
        XCTAssertEqual(ended.exitCode, -1)
        XCTAssertLessThan(ContinuousClock.now - clock, .seconds(10), "Cancelling the attach ends the CLI it started")
        let refused = await attach.attach(profile: "../alpha", mode: .start)
        XCTAssertEqual(refused, .notRunning, "A profile name outside Hermes's naming never reaches the CLI")
    }

    func testMemoryFilesStayInsideTheProfile() throws {
        let files = memory
        let empty = try files.readAll(profile: "alpha")
        XCTAssertEqual(empty.map(\.kind), [.soul, .user, .memory])
        XCTAssertEqual(empty.map(\.characterLimit), [nil, 1_375, 2_200])
        let saved = try files.write(.memory, text: "- prefers mornings", replacing: empty[2].revision, profile: "alpha")
        XCTAssertEqual(try String(contentsOf: root.appending(path: "profiles/alpha/memories/MEMORY.md"), encoding: .utf8),
                       "- prefers mornings")
        let soul = try files.write(.soul, text: "Be brief.", replacing: empty[0].revision, profile: "alpha")
        XCTAssertEqual(try files.read(.soul, profile: "alpha"), soul)
        XCTAssertThrowsError(try files.write(.memory, text: "stale", replacing: empty[2].revision, profile: "alpha")) {
            XCTAssertEqual($0 as? PersonalAgentFailure, .memoryChanged, "An edit over the agent's newer write is refused")
        }
        XCTAssertEqual(try files.read(.memory, profile: "alpha"), saved)

        let outside = root.appending(path: "outside.md")
        try "secret".write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: root.appending(path: "profiles/beta/memories"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "profiles/beta/memories/USER.md"),
                                                   withDestinationURL: outside)
        XCTAssertThrowsError(try files.read(.user, profile: "beta")) {
            XCTAssertEqual($0 as? PersonalAgentFailure, .memoryRefused)
        }
        XCTAssertThrowsError(try files.write(.user, text: "x", replacing: "absent", profile: "beta"))
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "secret", "A linked file is never written through")

        try FileManager.default.createSymbolicLink(at: root.appending(path: "profiles/linked"),
                                                   withDestinationURL: root.appending(path: "profiles/alpha"))
        let elsewhere = root.appending(path: "elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appending(path: "profiles/gamma"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "profiles/gamma/memories"), withDestinationURL: elsewhere)
        for (profile, kind) in [("linked", PersonalAgentMemoryFile.Kind.soul), ("gamma", .memory), ("../alpha", .soul),
                                ("alpha/..", .soul), ("", .soul), ("Alpha", .soul), (".hidden", .soul)] {
            XCTAssertThrowsError(try files.read(kind, profile: profile), profile) {
                XCTAssertEqual($0 as? PersonalAgentFailure, .memoryRefused, profile)
            }
        }
        XCTAssertFalse(HermesProfileFolders(root: root).isProfileFolder(root.appending(path: "profiles/alpha/..").path(), named: "alpha"))

        let created = try FileManager.default.attributesOfItem(atPath: root.appending(path: "profiles/alpha/SOUL.md").path())
        XCTAssertEqual((created[.posixPermissions] as? NSNumber)?.intValue, 0o600, "A file Yardlet creates is private")
        let memories = try FileManager.default.attributesOfItem(atPath: root.appending(path: "profiles/alpha/memories").path())
        XCTAssertEqual((memories[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        let note = try FileManager.default.attributesOfItem(atPath: root.appending(path: "profiles/alpha/memories/MEMORY.md").path())
        XCTAssertEqual((note[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let delta = root.appending(path: "profiles/delta")
        try FileManager.default.createDirectory(at: delta.appending(path: "memories"), withIntermediateDirectories: true)
        try Data([0xff, 0xfe, 0x00]).write(to: delta.appending(path: "memories/USER.md"))
        try Data(count: HermesMemoryFiles.byteLimit + 1).write(to: delta.appending(path: "memories/MEMORY.md"))
        XCTAssertEqual(mkfifo(delta.appending(path: "SOUL.md").path(), 0o600), 0)
        let mixed = try files.readAll(profile: "delta")
        XCTAssertEqual(mixed.map(\.failure), [.memoryRefused, .memoryUnreadable, .fileTooLarge],
                       "A pipe, non-UTF-8 text and an oversized file each fail on their own, without blocking")
        XCTAssertThrowsError(try files.write(.soul, text: "x", replacing: "absent", profile: "delta"))
    }

    @MainActor
    func testHermesRoomAndMemoryEditorRenderInBothAppearances() async throws {
        let alphaFolder = root.appending(path: "profiles/alpha")
        try FileManager.default.createDirectory(at: alphaFolder.appending(path: "memories"), withIntermediateDirectories: true)
        try "You are Alpha, a calm planning assistant. Answer in short paragraphs.".write(
            to: alphaFolder.appending(path: "SOUL.md"), atomically: true, encoding: .utf8)
        try String(repeating: "- Prefers meetings after 10 am and short written summaries.\n§\n", count: 24).write(
            to: alphaFolder.appending(path: "memories/MEMORY.md"), atomically: true, encoding: .utf8)
        try "Name: Sam. Works on the launch team.".write(to: alphaFolder.appending(path: "memories/USER.md"),
                                                     atomically: true, encoding: .utf8)
        let alpha = FakeHermesGateway([
            "session.resume": .object([
                "session_id": .string("s-alpha"), "execution_generation": .integer(2), "running": .bool(false),
                "messages": .array([
                    .object(["role": .string("user"), "text": .string("Can you tidy the build folder before the release?"),
                             "row_id": .integer(1), "timestamp": .number(Date().timeIntervalSince1970 - 600)]),
                    .object(["role": .string("assistant"), "text": .string("Yes. I need your approval to remove it first."),
                             "row_id": .integer(2), "timestamp": .number(Date().timeIntervalSince1970 - 540)])]),
                "prompts": .array([.object(["kind": .string("approval"), "prompt_id": .string("p1"),
                    "execution_generation": .integer(2), "choices": .array([.string("once"), .string("deny")]),
                    "command": .string("rm -rf build"), "description": .string("Remove the build folder")])])]),
            "cron.manage": .object(["jobs": .array([.object(["job_id": .string("j1"), "name": .string("Morning brief"),
                                                             "enabled": .bool(true)])])])
        ])
        let beta = FakeHermesGateway(["session.resume": .object(["session_id": .string("s-beta"), "messages": .array([])])])
        let host = FakeHermesHost(["default": rootGateway(["alpha", "beta"]), "alpha": alpha, "beta": beta])
        let directory = try WindowlessRender.directory("hermes-personal-agent-qa")
        let size = NSSize(width: 1180, height: 760)
        for appearance in WindowlessRender.Appearance.allCases {
            let center = PersonalAgentCenter()
            await center.connect(sourceKey: "hermes", providers: [.hermes { self.service(host) }])
            XCTAssertEqual(center.agents.map(\.name), ["Alpha", "Beta"])
            center.setVisible(true)
            let view = PersonalAgentsContent(center: center, showsDetails: .constant(true), onRetry: {}, onAccounts: {})
                .environment(\.colorScheme, appearance.colorScheme)
                .frame(width: size.width, height: size.height)
            let rendered = WindowlessRender.Host(view, size: size, appearance: appearance)
            defer { rendered.close() }
            let visible = { (label: String) in rendered.accessibilityElements(visibleOnly: true).contains { $0.label == label } }
            let shows = { (text: String) in
                rendered.accessibilityElements(visibleOnly: true).contains { $0.label.contains(text) || $0.value.contains(text) }
            }
            await rendered.settle(until: {
                visible("SOUL.md") && visible("MEMORY.md") && shows("Morning brief") && visible(L10n.string("Allow"))
            })
            XCTAssertTrue(visible(L10n.string("Memory")))
            XCTAssertFalse(visible(L10n.string("Outputs")), "A provider without files shows no Outputs")
            XCTAssertTrue(rendered.hosting.pressAccessibilityElement(labelled: "MEMORY.md"))
            await rendered.settle(until: { visible(L10n.string("Save")) && visible(L10n.string("Revert")) })
            rendered.settle(passes: 12)
            let capture = try rendered.capture()
            XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 6))
            try WindowlessRender.writePNG(capture.bitmap, to: directory.appending(path: "hermes-room-memory-\(appearance.suffix).png"))

            let editor = try XCTUnwrap(Self.views(NSTextView.self, in: rendered.hosting).first { $0.string.contains("Prefers meetings") })
            XCTAssertTrue(rendered.window.makeFirstResponder(editor))
            editor.insertText("- New note\n", replacementRange: NSRange(location: 0, length: 0))
            let edited = { rendered.accessibilityElements().contains { $0.label == "MEMORY.md" && $0.value == L10n.string("Edited") } }
            await rendered.settle(until: edited)
            await center.select(try XCTUnwrap(center.agents.last).id)
            await rendered.settle(until: { visible("MEMORY.md") && !visible(L10n.string("Save")) })
            XCTAssertFalse(edited(), "An unsaved edit stays with the agent it was typed for")
            center.setVisible(false)
            await center.disconnect()
        }
    }

    @MainActor
    func testDotsAndHermesShareTheSectionWithoutCrossingOver() async throws {
        let dot = PersonalAgent(id: .init(accountID: "account", userID: "person", agentID: "dot", roomID: "alpha"),
                                name: "Atlas", rootThreadID: nil, isPaused: false, isPrimary: true)
        let dots = FixturePersonalAgentReader(agents: [dot])
        await dots.setRoom([PersonalAgentMessage(id: "row-1", author: .agent, text: "From the dot", createdAt: nil,
                                                 isDeleted: false, attachments: [])])
        let alpha = FakeHermesGateway([
            "session.resume": .object(["session_id": .string("s-alpha"), "execution_generation": .integer(1),
                "running": .bool(false), "messages": .array([.object(["role": .string("assistant"),
                    "text": .string("From Hermes"), "row_id": .integer(1)])])]),
            "prompt.submit": .object(["admission_id": .string("a1"), "status": .string("queued")])
        ])
        let host = FakeHermesHost(["default": rootGateway(), "alpha": alpha])
        let providers: [PersonalAgentProvider] = [.dots { dots }, .hermes { self.service(host) }]
        let center = PersonalAgentCenter()
        await center.connect(sourceKey: "home", providers: providers)
        XCTAssertEqual(center.agents.map(\.provider), [.dots, .hermes])
        let bot = try XCTUnwrap(center.agents.last)
        XCTAssertNotEqual(dot.id.roomKey, bot.id.roomKey, "The same room name in two providers stays two rooms")
        await center.select(bot.id)
        XCTAssertEqual(center.conversation?.messages.map(\.text), ["From Hermes"])
        center.conversation?.draft.editor.text = "For Hermes"
        await center.send()
        XCTAssertEqual(alpha.calls("prompt.submit").first?["text"], .string("For Hermes"))
        let dotSends = await dots.sentRequests()
        XCTAssertTrue(dotSends.isEmpty)

        let watch = PersonalAgentWatch()
        watch.coalescing = .milliseconds(20)
        var announced: [PersonalAgentAnnouncement] = []
        watch.announce = { announced.append($0) }
        watch.follow(.init(key: "home", accountChoiceID: "account")) { providers.makeRouter() }
        try await waitUntil {
            let watched = await dots.watchedRooms
            return alpha.connections >= 2 && watched == ["alpha"]
        }
        alpha.answer("session.history", .object(["messages": .array([
            .object(["role": .string("assistant"), "text": .string("From Hermes"), "row_id": .integer(1)]),
            .object(["role": .string("assistant"), "text": .string("New from Hermes"), "row_id": .integer(2),
                     "timestamp": .number(Date().timeIntervalSince1970)])])]))
        alpha.push(event: "message.complete", session: "s-alpha", payload: .object(["text": .string("New from Hermes")]))
        try await waitUntil { announced.contains { $0.agent.provider == .hermes } }
        XCTAssertFalse(announced.contains { $0.agent.provider == .dots }, "A Hermes message does not mark the dot")
        XCTAssertNotEqual(announced.first?.identifier, PersonalAgentAnnouncement.identifier(room: dot.id, isRequest: false))
        watch.stop()

        host.set("alpha", outcome: .notRunning)
        host.set(nil, outcome: .notRunning)
        await center.disconnect()
        await center.connect(sourceKey: "home", providers: [.dots { dots }, .hermes { self.service(host) }])
        XCTAssertNil(center.failure, "Hermes being offline leaves the dots in place")
        XCTAssertEqual(center.providerFailures, [.hermes: .gatewayUnavailable])
        XCTAssertEqual(center.agents.map(\.connection), [.online, .offline])
        await center.disconnect()
    }

    @MainActor
    func testReturningToHermesRoomRereadsHistoryWhenIdleWithoutInterruptingActiveTurn() async throws {
        let alpha = FakeHermesGateway([
            "session.resume": .object([
                "session_id": .string("s-alpha"),
                "execution_generation": .integer(1),
                "running": .bool(false),
                "messages": .array([
                    .object(["role": .string("assistant"), "text": .string("First"), "row_id": .integer(1)])
                ])
            ])
        ])
        let host = FakeHermesHost(["default": rootGateway(), "alpha": alpha])
        var clock = Date(timeIntervalSince1970: 1_000)
        let center = PersonalAgentCenter()
        center.now = { clock }
        center.revealRefreshCooldown = 5
        await center.connect(sourceKey: "hermes", providers: [.hermes { self.service(host) }])
        XCTAssertEqual(center.conversation?.messages.map(\.text), ["First"])

        center.setVisible(true)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(alpha.calls("session.history").isEmpty, "Initial visibility within cooldown skips session.history")

        alpha.answer("session.history", .object(["messages": .array([
            .object(["role": .string("assistant"), "text": .string("First"), "row_id": .integer(1)]),
            .object(["role": .string("assistant"), "text": .string("Updated elsewhere"), "row_id": .integer(2)])
        ])]))
        center.setVisible(false)
        clock.addTimeInterval(6)
        center.setVisible(true)
        try await waitUntil { center.conversation?.messages.map(\.text) == ["First", "Updated elsewhere"] }
        XCTAssertEqual(alpha.calls("session.history").count, 1)

        alpha.push(event: "message.start", session: "s-alpha", payload: .object([:]))
        alpha.push(event: "message.delta", session: "s-alpha", payload: .object(["text": .string("Working on it")]))
        try await waitUntil { center.conversation?.messages.last?.text == "Working on it" }
        let historyCallsBefore = alpha.calls("session.history").count
        center.setVisible(false)
        clock.addTimeInterval(10)
        center.setVisible(true)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(alpha.calls("session.history").count, historyCallsBefore,
                       "Returning during an active turn does not call session.history or interrupt it")
        XCTAssertEqual(center.conversation?.messages.last?.text, "Working on it")
        await center.disconnect()
    }
}

extension HermesPersonalAgentTests {
    static func views<View: NSView>(_ type: View.Type, in view: NSView) -> [View] {
        ((view as? View).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }
}

private func XCTAssertThrowsErrorAsync<T>(_ expression: @autoclosure () async throws -> T, file: StaticString = #filePath,
                                  line: UInt = #line) async {
    do {
        _ = try await expression()
        XCTFail("Expected an error", file: file, line: line)
    } catch {}
}
