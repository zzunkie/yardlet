import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

final class WindowsRemoteReachTests: XCTestCase {
    private let source = TranscriptEntry(id: UUID(), createdAt: .distantPast, content: .user(text: ""))

    private func item(_ id: String, _ kind: ConversationItemKind, _ phase: ConversationItemPhase = .completed) -> ConversationItem {
        ConversationItem(id: id, kind: kind, phase: phase, source: .transcript(source))
    }

    private func turn(_ number: Int, lines: Int = 2, output: Int = 20) -> ConversationTurn {
        let id = "t\(number)"
        var work = (0..<lines).map { line in
            item("\(id)-line-\(line)", .command(ConversationCommand(
                command: "echo \(line)", status: "completed", output: String(repeating: "o", count: output))))
        }
        var turn = ConversationTurn(id: id, status: .completed, timing: .init(durationMilliseconds: Int64(number)),
                                    prompt: [item("\(id)-ask", .userMessage(text: "Message \(number)", images: []))])
        switch number % 6 {
        case 1:
            turn.plan = ConversationPlan(explanation: "Why \(number)", steps: [
                .init(id: "1", text: "Read", status: .completed), .init(id: "2", text: "Write", status: .inProgress)])
        case 2:
            work.append(item("\(id)-agent", .subagent(ConversationSubagent(
                title: "Look", status: "done", detail: "All files", routes: [], input: "Find it", output: "Found"))))
        case 3:
            turn.notices = [item("\(id)-compaction", .compaction(HarnessContextCompaction(
                phase: .completed, tokensBefore: 90_000, tokensAfter: 9_000)))]
        case 4:
            work.append(item("\(id)-asked", .request(request("\(id)-question", .answered))))
        case 5:
            turn.outcome = .error(ConversationTurnError(title: "Stopped", message: "No line", isRecoverable: true))
        default:
            work.append(item("\(id)-thought", .reasoning(summary: nil, detail: nil, isStreaming: false)))
        }
        turn.work = work
        turn.answers = [item("\(id)-answer", .answer(text: "Done \(number)", isStreaming: false))]
        return turn
    }

    private func request(_ id: String, _ state: ConversationRequestState) -> ConversationRequest {
        ConversationRequest(id: id, title: "Choose", form: .planReview("The plan"), state: state, source: .transcript(source))
    }

    private func running(_ number: Int) -> ConversationTurn {
        var turn = turn(number)
        turn.status = .running
        turn.progress = .thinking
        turn.answers = [item("t\(number)-answer", .answer(text: "Half an", isStreaming: true), .running)]
        turn.requests = [request("t\(number)-now", .pending)]
        return turn
    }

    private func presentation(_ turns: [ConversationTurn], earlier: ConversationEarlierTurns = .none) -> ConversationPresentation {
        ConversationPresentation(harness: .codex, turns: turns, earlier: earlier)
    }

    private func project(_ turn: ConversationTurn) -> RemoteTurn {
        RemoteConversationProjection.turn(turn, harness: .codex, workspaceURL: nil, full: .init())
    }

    private func bytes(_ page: RemoteConversationWindow.Page) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var response = RemoteResponse(re: "1")
        response.items = page.items
        response.cursor = page.cursor
        response.hasOlder = page.hasOlder
        return String(decoding: try encoder.encode(response), as: UTF8.self)
    }

    private func whole(_ presentation: ConversationPresentation) -> RemoteConversation {
        RemoteConversationProjection.conversation(presentation, workspaceURL: nil, project: project)
    }

    private func compare(_ first: ConversationPresentation, then next: ConversationPresentation? = nil,
                         limits: RemoteConversationWindow.Limits = .init(), line: UInt = #line) throws {
        func cut(_ presentation: ConversationPresentation, _ reach: RemoteConversationReach) -> RemoteConversation {
            let made = RemoteConversationProjection.conversation(presentation, reach: reach, project: project)
            XCTAssertTrue(reach.isHeld(by: made, gone: reach.turnIDs), line: line)
            return made
        }
        var today = RemoteConversationWindow(limits: limits), light = RemoteConversationWindow(limits: limits)
        let all = whole(first)
        XCTAssertEqual(try bytes(light.open(cut(first, .init(limits: limits)))), try bytes(today.open(all)), line: line)
        for step in 0..<1_000 {
            if let next {
                var before = today, after = light
                XCTAssertEqual(after.update(cut(next, .init(limits: limits, starts: Set([light.startTurnID].compactMap(\.self))))),
                               before.update(whole(next)), "step \(step)", line: line)
                XCTAssertEqual(after.sent, before.sent, line: line)
            }
            guard let start = today.startTurnID else { return XCTAssertNil(light.startTurnID, line: line) }
            let cursor = RemoteConversationWindow.cursor(for: start)
            let expected = today.older(cursor, in: all)
            let answer = light.older(cursor, in: cut(first, .init(limits: limits, olderThan: light.startTurnID)))
            XCTAssertEqual(answer, expected, "step \(step)", line: line)
            guard case let .page(one) = answer, case let .page(other) = expected else { return }
            XCTAssertEqual(try bytes(one), try bytes(other), line: line)
            guard other.hasOlder else { return XCTAssertEqual(light.sent, today.sent, line: line) }
            if other.items.isEmpty { return XCTFail("no way back", line: line) }
        }
    }

    func testTheWindowMadeFromTheEndIsTheOneMadeFromAllTurns() throws {
        let turns = (1...47).map { turn($0) }
        try compare(presentation([]))
        try compare(presentation([turn(1)]))
        try compare(presentation([ConversationTurn(id: "empty", status: .completed, timing: .init())]))
        try compare(presentation(turns), then: presentation(turns + [running(48)]))
        try compare(presentation(turns + [running(48)]), then: presentation(turns + [turn(48), running(49)]))
        try compare(presentation(turns, earlier: .local(hiddenCount: 3)), then: presentation(Array(turns.dropFirst(20))))
        try compare(presentation(turns), then: presentation(Array(turns.prefix(12))))
        try compare(presentation(turns), then: presentation([]))
    }

    func testPagesCutByItemsBytesAndTurnsAreTheSame() throws {
        let turns = (1...30).map { turn($0, lines: $0 % 7 * 4, output: $0 % 5 * 900) }
        for limits in [RemoteConversationWindow.Limits(maxTurns: 3), .init(maxTurns: 1), .init(maxItems: 25), .init(maxItems: 1),
                       .init(maxBytes: 9_000), .init(maxChanges: 2), .init(maxBytes: 6_000, maxTurnBytes: 5_000)] {
            try compare(presentation(turns), then: presentation(turns + [running(31)]), limits: limits)
        }
    }

    func testAnIDThatComesTwiceKeepsItsNumber() throws {
        var turns = (1...40).map { turn($0) }
        turns[39].work.append(item("t2-line-0", .reasoning(summary: "Again", detail: nil, isStreaming: false)))
        try compare(presentation(turns))
        let made = RemoteConversationProjection.conversation(presentation(turns), reach: .init(), project: project)
        XCTAssertFalse(made.leavesOutOlder)
        XCTAssertTrue(made.turns[39].items.contains { $0.id == "i:t2-line-0#2" })
        turns[38].work.append(item("t40-ask", .reasoning(summary: "Near", detail: nil, isStreaming: false)))
        turns[39].work.removeLast()
        try compare(presentation(turns))
    }

    func testOnlyTheTurnsOfThePageAreMade() {
        let turns = (1...400).map { turn($0) }
        var made: [String] = []
        let count = { (reach: RemoteConversationReach) -> Int in
            made = []
            _ = RemoteConversationProjection.conversation(self.presentation(turns), reach: reach) {
                made.append($0.id)
                return self.project($0)
            }
            XCTAssertEqual(Set(made).count, made.count)
            return made.count
        }
        XCTAssertEqual(count(.init()), 10)
        XCTAssertEqual(count(.init(olderThan: "t391")), 20)
        XCTAssertEqual(count(.init(starts: ["t371", "t391", "gone"])), 30)
    }

    func testAHeldPageKnowsWhatItLeavesOut() {
        let turns = (1...40).map { turn($0) }
        let made = RemoteConversationProjection.conversation(presentation(turns), reach: .init(), project: project)
        XCTAssertTrue(made.leavesOutOlder)
        XCTAssertTrue(RemoteConversationReach().isHeld(by: made))
        XCTAssertTrue(RemoteConversationReach(starts: ["t31"]).isHeld(by: made))
        XCTAssertFalse(RemoteConversationReach(starts: ["t30"]).isHeld(by: made))
        XCTAssertFalse(RemoteConversationReach(olderThan: "t31").isHeld(by: made))
        XCTAssertFalse(RemoteConversationReach(limits: .init(maxTurns: 20)).isHeld(by: made))
        XCTAssertTrue(RemoteConversationReach(starts: ["gone"]).isHeld(by: made, gone: ["gone"]))
        XCTAssertTrue(RemoteConversationReach(olderThan: "t1").isHeld(by: whole(presentation(turns))))
    }

    func testTwoDevicesWithDifferentWindowsBothFollow() async throws {
        let line = try await HostLine()
        let near = try await line.device(), far = try await line.device(named: "Phone")
        func items(_ turns: Int, last: String = "Said") -> [RemoteItem] {
            (1...turns).flatMap { number in
                (0..<2).map { part in
                    var item = RemoteItem(id: "\(number)-\(part)", turnId: "t\(number)", kind: .assistant)
                    item.text = number == turns ? last : "Said \(number)"
                    return item
                }
            }
        }
        await line.bridge.cutsOlder()
        await line.bridge.say(items(40), in: "A")
        for (device, name) in [(near, "near"), (far, "far")] {
            await line.send(.subscribeTask(taskID: "A"), id: name, on: device)
            let page = try await line.answered(name, on: device)
            XCTAssertEqual(page.items?.map(\.id), items(40).suffix(20).map(\.id))
            XCTAssertEqual(page.cursor, "t:t31")
            XCTAssertEqual(page.hasOlder, true)
        }
        await line.send(.loadOlder(taskID: "A", cursor: "t:t31"), id: "older", on: far)
        let older = try await line.answered("older", on: far)
        XCTAssertEqual(older.items, Array(items(40)[40..<60]))
        XCTAssertEqual(older.cursor, "t:t21")
        await line.bridge.say(items(40, last: "Changed"), in: "A")
        for device in [near, far] {
            let event = try await line.event(.conversation, on: device)
            XCTAssertEqual(event.changes?.compactMap(\.item), items(40, last: "Changed").suffix(2).map(\.self))
            XCTAssertFalse(device.decoded(RemoteEvent.self).contains { $0.event == .conversationReset })
        }
        await line.send(.loadOlder(taskID: "A", cursor: "t:t21"), id: "oldest", on: far)
        let oldest = try await line.answered("oldest", on: far)
        XCTAssertEqual(oldest.items, Array(items(40)[20..<40]))
        let left = await line.bridge.leftOut
        XCTAssertGreaterThan(left, 3)
    }
}
