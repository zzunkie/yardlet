import Foundation
import XCTest
@testable import NativeHarnessClient

final class ConversationProjectionCacheTests: XCTestCase {
    private let decoder = CodexTaskDecoder()
    private let workspace = URL(filePath: "/tmp/yardlet-projection-performance", directoryHint: .isDirectory)

    func testAnUpdateToOneOfThreeHundredTurnsProjectsOnlyThatTurn() {
        var state = longThread(turns: 300)
        let cache = ConversationProjectionCache()
        let clock = ContinuousClock()

        var presentation = ConversationPresentation(harness: .codex, turns: [])
        let first = clock.measure { presentation = project(state, with: cache) }
        XCTAssertEqual(cache.counts, .init(reused: 0, projected: 300))
        XCTAssertEqual(presentation.turns.count, 300)

        _ = project(state, with: cache)
        XCTAssertEqual(cache.counts, .init(reused: 300, projected: 300), "An unchanged update projects nothing")

        state.thread?.turns[150].items[9] = decoder.item(
            from: message("history-150-item-9", "A longer answer.", phase: "final_answer"),
            fallbackID: "history-150-item-9", lifecycle: .completed
        )
        let update = clock.measure { presentation = project(state, with: cache) }
        XCTAssertEqual(cache.counts, .init(reused: 599, projected: 301), "Only the changed turn is projected")
        XCTAssertEqual(presentation, fresh(state), "Kept turns are the turns a fresh projection makes")
        guard case let .answer(text, _)? = presentation.turns[150].answers.last?.kind else {
            return XCTFail("the grown answer should stay the turn's answer")
        }
        XCTAssertEqual(text, "A longer answer.")

        print(String(format: "[perf] conversation projection: 300 turns %.2f ms, one changed turn %.2f ms",
                     first.milliseconds, update.milliseconds))
        XCTAssertLessThan(update, .seconds(1), "An update to one turn of a long thread stays cheap")
    }

    func testATurnStreamingAndAnsweredProjectsOnlyTheTurnsItTouches() {
        var state = longThread(turns: 300)
        let cache = ConversationProjectionCache()
        _ = project(state, with: cache)
        var counts = cache.counts

        func expectProjected(_ expected: Int, _ step: String, file: StaticString = #filePath, line: UInt = #line) {
            let presentation = project(state, with: cache)
            XCTAssertEqual(cache.counts.projected - counts.projected, expected, step, file: file, line: line)
            XCTAssertEqual(presentation, fresh(state), step, file: file, line: line)
            counts = cache.counts
        }

        state.thread?.turns.append(decoder.turn(from: .object([
            "id": .string("live"), "status": .string("inProgress"),
            "items": .array([user("live-user", "Keep going")])
        ]), fallbackID: "live")!)
        expectProjected(2, "turn starts")

        state.thread?.turns[300].items.append(decoder.item(from: command("live-command", output: "Compiling\n"),
                                                           fallbackID: "live-command", lifecycle: .inProgress))
        expectProjected(1, "command starts")
        for line in 0..<5 {
            guard case var .commandExecution(running) = state.thread?.turns[300].items[1].content else {
                return XCTFail("the command should stay a command")
            }
            running.aggregatedOutput = (running.aggregatedOutput ?? "") + "Line \(line)\n"
            state.thread?.turns[300].items[1].content = .commandExecution(running)
            let items = cache.codexItems.projected
            expectProjected(1, "output \(line)")
            XCTAssertEqual(cache.codexItems.projected - items, 1, "output \(line)")
        }

        state.approvalsByID["late"] = CodexApprovalState(
            id: "late", method: "item/commandExecution/requestApproval", threadID: "long",
            turnID: "history-100", itemID: nil, resolution: .pending, raw: nil
        )
        expectProjected(1, "approval for an earlier turn")
        state.approvalsByID["late"]?.resolution = .resolved(nil)
        expectProjected(1, "approval answered")

        state.thread?.turns[300].status = .completed
        expectProjected(1, "turn finishes")

        let presentation = cache.codex(
            state, workspaceURL: workspace, historySelection: CodexHistorySearchSelection(query: "history-42", snippet: nil)
        )
        XCTAssertEqual(cache.counts.projected - counts.projected, 301)
        XCTAssertEqual(presentation.turns[42].prompt.first?.isHistoryMatch, true)
    }

    func testATranscriptUpdateProjectsOnlyTheTurnsItTouches() {
        var entries = (0..<300).flatMap { index -> [TranscriptEntry] in
            [
                TranscriptEntry(content: .user(text: "Request \(index)")),
                TranscriptEntry(content: .assistant(text: "Looking at \(index).", isStreaming: false)),
                TranscriptEntry(content: .activity(HarnessActivity(id: "call-\(index)", kind: "Bash", title: "Run \(index)",
                                                                   input: "swift test", output: "ok"), state: .completed)),
                TranscriptEntry(content: .permission(PermissionRequest(id: "request-\(index)", title: "Run", detail: nil,
                                                                       command: "swift test", toolCallID: "call-\(index)"),
                                                     state: .allowed)),
                TranscriptEntry(content: .assistant(text: "Done \(index).", isStreaming: false))
            ]
        }
        let cache = ConversationProjectionCache()
        let clock = ContinuousClock()
        var status = SessionStatus.ready
        var counts = cache.counts
        var presentation = ConversationPresentation(harness: .claudeCode, turns: [])

        @discardableResult
        func expectProjected(_ expected: Int, _ step: String, file: StaticString = #filePath, line: UInt = #line) -> Duration {
            let time = clock.measure {
                presentation = cache.transcript(entries, harness: .claudeCode, status: status, latestTurnIsComplete: true)
            }
            XCTAssertEqual(cache.counts.projected - counts.projected, expected, step, file: file, line: line)
            XCTAssertEqual(presentation, TranscriptConversationProjection.presentation(
                from: entries, harness: .claudeCode, status: status, latestTurnIsComplete: true
            ), step, file: file, line: line)
            counts = cache.counts
            return time
        }

        let first = expectProjected(300, "first projection")
        XCTAssertEqual(presentation.turns.count, 300)
        XCTAssertTrue(presentation.turns.allSatisfy(\.foldsWork))
        expectProjected(0, "unchanged")

        entries[754].content = .assistant(text: "Done 150, with more.", isStreaming: false)
        let update = expectProjected(1, "answer grows")

        status = .running
        entries.append(TranscriptEntry(content: .user(text: "Keep going")))
        expectProjected(2, "turn starts")
        entries.append(TranscriptEntry(content: .activity(HarnessActivity(id: "live", kind: "Bash", title: "Build"),
                                                          state: .running)))
        expectProjected(1, "its tool starts")
        entries.append(TranscriptEntry(content: .permission(PermissionRequest(id: "live-request", title: "Build",
            detail: nil, command: nil, toolCallID: "live"), state: .allowed)))
        expectProjected(1, "its request is allowed")
        XCTAssertEqual(presentation.turns.last?.work.count, 1, "The allowed request folds into the tool")
        status = .ready
        expectProjected(1, "the task stops")
        entries.append(TranscriptEntry(content: .activity(HarnessActivity(id: "late", kind: "Bash", title: "Deploy"),
                                                          state: .completed)))
        expectProjected(1, "a call nothing allowed yet")
        entries.append(TranscriptEntry(content: .user(text: "Allow the deploy")))
        expectProjected(2, "the next request")
        entries.append(TranscriptEntry(content: .permission(PermissionRequest(id: "late-request", title: "Deploy",
            detail: nil, command: nil, toolCallID: "late"), state: .allowed)))
        expectProjected(2, "a later turn allows an earlier turn's call")

        print(String(format: "[perf] transcript projection: 300 turns %.2f ms, one changed turn %.2f ms",
                     first.milliseconds, update.milliseconds))
        XCTAssertLessThan(update, .seconds(1), "An update to one turn of a long transcript stays cheap")
    }

    func testATranscriptPublishedFromItsBuilderSplitsAndProjectsOnlyTheTurnsItChanged() throws {
        var builder = TranscriptBuilder(entries: (0..<150).flatMap { index -> [TranscriptEntry] in
            [
                TranscriptEntry(content: .user(text: "Request \(index)")),
                TranscriptEntry(content: .reasoning(text: "Thinking \(index).", isStreaming: false)),
                TranscriptEntry(content: .activity(HarnessActivity(id: "call-\(index)", kind: "Bash", title: "Run \(index)",
                                                                   input: "swift test", output: "ok"), state: .completed)),
                TranscriptEntry(content: .assistant(text: "Done \(index).", isStreaming: false))
            ]
        }, limit: 400)
        let cache = ConversationProjectionCache()
        var transcript = TranscriptTurns(builder.entries)
        _ = builder.takeChange()
        _ = cache.transcript(transcript, harness: .claudeCode, status: .running, latestTurnIsComplete: false)
        var counts = cache.counts

        func publish(keeping kept: Int, projecting projected: Int, _ step: String,
                     file: StaticString = #filePath, line: UInt = #line) {
            let earlier = transcript.turns
            transcript = transcript.updated(to: builder.entries, change: builder.takeChange())
            XCTAssertEqual(transcript.turns.map(\.entries), TranscriptTurns(builder.entries).turns.map(\.entries), step,
                           file: file, line: line)
            let keptTurns = transcript.turns.filter { turn in earlier.contains { $0 === turn } }
            XCTAssertEqual(keptTurns.count, kept, "\(step): turns kept", file: file, line: line)
            let presentation = cache.transcript(transcript, harness: .claudeCode, status: .running,
                                                latestTurnIsComplete: false)
            XCTAssertEqual(cache.counts.projected - counts.projected, projected, "\(step): turns projected",
                           file: file, line: line)
            XCTAssertEqual(presentation, TranscriptConversationProjection.presentation(
                from: builder.entries, harness: .claudeCode, status: .running, latestTurnIsComplete: false
            ), step, file: file, line: line)
            counts = cache.counts
        }

        builder.appendUser("Write it up.")
        publish(keeping: 99, projecting: 3, "request")
        builder.apply(.assistantDelta("Working "))
        publish(keeping: 99, projecting: 2, "the answer starts")
        for fragment in 0..<5 {
            builder.apply(.assistantDelta("word\(fragment) "))
            publish(keeping: 100, projecting: 1, "fragment \(fragment)")
        }
        builder.apply(.activityStarted(HarnessActivity(id: "live", kind: "Bash", title: "Build")))
        publish(keeping: 99, projecting: 2, "a call")
        builder.apply(.assistantDelta("more "))
        publish(keeping: 99, projecting: 1, "the answer goes on")
        builder.apply(.assistantMessageCompleted("Working word0 word1 word2 word3 word4 more "))
        publish(keeping: 99, projecting: 1, "the answer completes")
        builder.apply(.activityCompleted(HarnessActivity(id: "call-120", kind: "Bash", title: "Run 120",
                                                         input: "swift test", output: "ok, again")))
        publish(keeping: 99, projecting: 1, "an earlier call")
        let oldest = try XCTUnwrap(builder.entries.first)
        let earlierHistory = (0..<3).flatMap { index -> [TranscriptEntry] in
            [TranscriptEntry(content: .user(text: "Earlier \(index)")),
             TranscriptEntry(content: .assistant(text: "Earlier answer \(index).", isStreaming: false))]
        }
        builder.raiseLimit(to: builder.entries.count + earlierHistory.count)
        builder.replaceEntries(before: oldest.id, with: earlierHistory)
        publish(keeping: 100, projecting: 3, "earlier history")
    }

    @MainActor
    func testAStreamingTranscriptTurnProjectsOnlyChangedItemsAndReusesRailEntries() {
        let oldBody = (0..<40).map { "let line\($0) = \($0)" }.joined(separator: "\n")
        var entries: [TranscriptEntry] = [TranscriptEntry(content: .user(text: "Refactor"))]
        for index in 0..<60 {
            if index.isMultiple(of: 3) {
                let diff = HarnessActivityDiff(path: "Sources/M\(index).swift",
                                               oldText: oldBody, newText: oldBody + "\nlet added = \(index)\n")
                entries.append(TranscriptEntry(content: .activity(HarnessActivity(
                    id: "diff-\(index)", kind: "Edit", title: "Edit Sources/M\(index).swift",
                    input: "{\"path\":\"Sources/M\(index).swift\"}", output: "ok", diff: diff
                ), state: .completed)))
            } else if index % 3 == 1 {
                entries.append(TranscriptEntry(content: .activity(HarnessActivity(
                    id: "mcp-\(index)", kind: "mcp_yardlet_67cf7ec2_call_yardlet_tool",
                    title: "Run mcp_yardlet_67cf7ec2_call_yardlet_tool",
                    input: "{\"tool\":\"search\"}", output: "found \(index)"
                ), state: .completed)))
            } else {
                entries.append(TranscriptEntry(content: .plan("1. [x] Step \(index)")))
            }
        }
        var builder = TranscriptBuilder(entries: entries, limit: 500)
        builder.apply(.assistantDelta("Working"))
        let turnsCache = TranscriptTurnsCache()
        let projectionCache = ConversationProjectionCache()
        let taskID = UUID()

        turnsCache.willPublish(builder.takeChange(), for: taskID)
        _ = turnsCache.transcriptChanged(taskID)
        var transcript = turnsCache.turns(builder.entries, of: taskID)
        let firstRail = transcript.railEntries
        XCTAssertEqual(firstRail.count, 20)
        XCTAssertTrue(transcript.railEntries.sharesStorage(with: firstRail))

        var presentation = projectionCache.transcript(
            transcript, harness: .claudeCode, status: .running, latestTurnIsComplete: false
        )
        XCTAssertEqual(presentation, TranscriptConversationProjection.presentation(
            from: builder.entries, harness: .claudeCode, status: .running, latestTurnIsComplete: false
        ))

        let itemsBefore = projectionCache.transcriptItems.projected
        for step in 0..<10 {
            builder.apply(.assistantDelta(" word\(step)"))
            turnsCache.willPublish(builder.takeChange(), for: taskID)
            _ = turnsCache.transcriptChanged(taskID)
            transcript = turnsCache.turns(builder.entries, of: taskID)
            XCTAssertTrue(transcript.railEntries.sharesStorage(with: firstRail), "text delta keeps rail entries")
            presentation = projectionCache.transcript(
                transcript, harness: .claudeCode, status: .running, latestTurnIsComplete: false
            )
            XCTAssertEqual(presentation, TranscriptConversationProjection.presentation(
                from: builder.entries, harness: .claudeCode, status: .running, latestTurnIsComplete: false
            ))
        }
        XCTAssertEqual(projectionCache.transcriptItems.projected - itemsBefore, 10,
                       "each streaming delta projects only the changed entry")

        builder.apply(.activityStarted(HarnessActivity(id: "live-call", kind: "Bash", title: "Bash")))
        turnsCache.willPublish(builder.takeChange(), for: taskID)
        _ = turnsCache.transcriptChanged(taskID)
        transcript = turnsCache.turns(builder.entries, of: taskID)
        let beforeCall = projectionCache.transcriptItems.projected
        presentation = projectionCache.transcript(
            transcript, harness: .claudeCode, status: .running, latestTurnIsComplete: false
        )
        XCTAssertEqual(projectionCache.transcriptItems.projected - beforeCall, 2,
                       "starting a call projects the finished answer and the new call")
        XCTAssertEqual(presentation, TranscriptConversationProjection.presentation(
            from: builder.entries, harness: .claudeCode, status: .running, latestTurnIsComplete: false
        ))
    }

    @MainActor
    func testEvictedTranscriptTurnsStillReusesUnchangedTurnsAfterRailEntriesRead() throws {
        let history = (0..<40).flatMap { index -> [TranscriptEntry] in
            [
                TranscriptEntry(content: .user(text: "Request \(index)")),
                TranscriptEntry(content: .plan("1. [x] Step \(index)")),
                TranscriptEntry(content: .assistant(text: "Done \(index).", isStreaming: false))
            ]
        }
        var builder = TranscriptBuilder(entries: history, limit: 500)
        builder.appendUser("Latest")
        builder.apply(.activityStarted(HarnessActivity(id: "live-call", kind: "Bash", title: "Bash")))
        builder.apply(.activityCompleted(HarnessActivity(id: "live-call", kind: "Bash", title: "Bash", output: "ok")))
        builder.apply(.assistantDelta("Working"))
        let turnsCache = TranscriptTurnsCache()
        let projectionCache = ConversationProjectionCache()
        let taskID = UUID()

        turnsCache.willPublish(builder.takeChange(), for: taskID)
        _ = turnsCache.transcriptChanged(taskID)
        let initial = turnsCache.turns(builder.entries, of: taskID)
        _ = projectionCache.transcript(initial, harness: .claudeCode, status: .running, latestTurnIsComplete: false)
        let projectedBefore = projectionCache.counts.projected

        for _ in 0..<(TranscriptTurnsCache.limit + 2) {
            _ = turnsCache.turns([TranscriptEntry(content: .user(text: "Other"))], of: UUID())
        }

        builder.apply(.assistantDelta(" more"))
        turnsCache.willPublish(builder.takeChange(), for: taskID)
        _ = turnsCache.transcriptChanged(taskID)
        let rebuilt = turnsCache.turns(builder.entries, of: taskID)
        XCTAssertEqual(rebuilt.railEntries.count, 40)
        let updated = projectionCache.transcript(
            rebuilt, harness: .claudeCode, status: .running, latestTurnIsComplete: false
        )
        XCTAssertEqual(projectionCache.counts.projected - projectedBefore, 1,
                       "reading railEntries on a rebuilt TranscriptTurns must not invalidate earlier turns")
        XCTAssertEqual(updated, TranscriptConversationProjection.presentation(
            from: builder.entries, harness: .claudeCode, status: .running, latestTurnIsComplete: false
        ))

        let railAfterEviction = rebuilt.railEntries
        let turnAfterEviction = try XCTUnwrap(rebuilt.turns.last)
        let itemsBefore = projectionCache.transcriptItems.projected
        for step in 2...4 {
            builder.apply(.assistantDelta(" delta\(step)"))
            turnsCache.willPublish(builder.takeChange(), for: taskID)
            _ = turnsCache.transcriptChanged(taskID)
            let next = turnsCache.turns(builder.entries, of: taskID)
            let nextTurn = try XCTUnwrap(next.turns.last)
            XCTAssertTrue(nextTurn.sharesRequestIndex(with: turnAfterEviction),
                          "delta \(step) after eviction keeps incremental request index")
            XCTAssertTrue(next.railEntries.sharesStorage(with: railAfterEviction),
                          "delta \(step) after eviction reuses railEntries storage")
            let kept = next.keepingTurns(of: rebuilt)
            XCTAssertTrue(try XCTUnwrap(kept.turns.last) === nextTurn,
                          "delta \(step) after eviction does not fall back to unknown rescan")
            let beforeDelta = projectionCache.counts.projected
            let nextPresentation = projectionCache.transcript(
                next, harness: .claudeCode, status: .running, latestTurnIsComplete: false
            )
            XCTAssertEqual(projectionCache.counts.projected - beforeDelta, 1,
                           "delta \(step) after eviction projects only the running turn")
            XCTAssertEqual(nextPresentation, TranscriptConversationProjection.presentation(
                from: builder.entries, harness: .claudeCode, status: .running, latestTurnIsComplete: false
            ))
        }
        XCTAssertEqual(projectionCache.transcriptItems.projected - itemsBefore, 3)
    }

    @MainActor
    func testEmptyTaskTransitioningToFirstMessageKeepsIncrementalLineage() throws {
        let turnsCache = TranscriptTurnsCache()
        let projectionCache = ConversationProjectionCache()
        let taskID = UUID()

        let empty = projectionCache.transcript(
            .empty, harness: .claudeCode, status: .ready, latestTurnIsComplete: true
        )
        XCTAssertTrue(empty.turns.isEmpty)

        var builder = TranscriptBuilder(entries: [], limit: 500)
        builder.appendUser("Start")
        builder.apply(.planUpdated("1. [ ] Step"))
        builder.apply(.activityStarted(HarnessActivity(id: "call-1", kind: "Bash", title: "Bash")))
        builder.apply(.activityCompleted(HarnessActivity(id: "call-1", kind: "Bash", title: "Bash", output: "ok")))
        builder.apply(.assistantDelta("Working"))
        turnsCache.willPublish(builder.takeChange(), for: taskID)
        _ = turnsCache.transcriptChanged(taskID)

        let first = turnsCache.turns(builder.entries, of: taskID)
        let firstRail = first.railEntries
        XCTAssertEqual(firstRail.count, 1)
        let firstPresentation = projectionCache.transcript(
            first, harness: .claudeCode, status: .running, latestTurnIsComplete: false
        )
        XCTAssertEqual(firstPresentation.turns.count, 1)
        let firstTurn = try XCTUnwrap(first.turns.last)
        let itemsBefore = projectionCache.transcriptItems.projected

        var previous = first
        for step in 1...4 {
            builder.apply(.assistantDelta(" word\(step)"))
            turnsCache.willPublish(builder.takeChange(), for: taskID)
            _ = turnsCache.transcriptChanged(taskID)
            let next = turnsCache.turns(builder.entries, of: taskID)
            let nextTurn = try XCTUnwrap(next.turns.last)
            XCTAssertTrue(nextTurn.sharesRequestIndex(with: firstTurn),
                          "stream delta \(step) after empty task keeps incremental request index")
            XCTAssertTrue(next.railEntries.sharesStorage(with: firstRail),
                          "stream delta \(step) after empty task reuses railEntries storage")
            XCTAssertTrue(try XCTUnwrap(next.keepingTurns(of: previous).turns.last) === nextTurn,
                          "stream delta \(step) after empty task keeps the same lineage")
            let projected = projectionCache.transcript(
                next, harness: .claudeCode, status: .running, latestTurnIsComplete: false
            )
            XCTAssertEqual(projected, TranscriptConversationProjection.presentation(
                from: builder.entries, harness: .claudeCode, status: .running, latestTurnIsComplete: false
            ))
            previous = next
        }
        XCTAssertEqual(projectionCache.transcriptItems.projected - itemsBefore, 4)
    }

    private func project(_ state: CodexTaskState, with cache: ConversationProjectionCache) -> ConversationPresentation {
        cache.codex(state, workspaceURL: workspace, historySelection: nil)
    }

    private func fresh(_ state: CodexTaskState) -> ConversationPresentation {
        CodexConversationProjection.presentation(state, workspaceURL: workspace, historySelection: nil)
    }

    private func longThread(turns: Int) -> CodexTaskState {
        var thread = decoder.thread(from: .object(["id": .string("long")]))!
        thread.turns = (0..<turns).map { index in
            let turnID = "history-\(index)"
            let items: [JSONValue] = (0..<10).map { slot in
                let id = "\(turnID)-item-\(slot)"
                switch slot {
                case 0: return user(id, "Request \(turnID): read the module and fix the failing case.")
                case 1, 7: return .object(["id": .string(id), "type": .string("reasoning"),
                                           "summary": .array([.string("Reading \(id)")]), "content": .array([])])
                case 3: return message(id, "Checking \(id).", phase: "commentary")
                case 5: return .object(["id": .string(id), "type": .string("fileChange"), "status": .string("completed"),
                                        "changes": .array([.object([
                                            "path": .string("/tmp/yardlet-projection-performance/Sources/Module.swift"),
                                            "kind": .object(["type": .string("update")]),
                                            "diff": .string("@@ -1,3 +1,3 @@\n-old \(id)\n+new \(id)\n context\n")
                                        ])])])
                case 9: return message(id, "Fixed \(id).", phase: "final_answer")
                default: return command(id, output: String(repeating: "Test Case passed (0.01 seconds).\n", count: 40))
                }
            }
            return decoder.turn(from: .object([
                "id": .string(turnID), "status": .string("completed"), "durationMs": .integer(1_234), "items": .array(items)
            ]), fallbackID: turnID)!
        }
        return CodexTaskState(thread: thread)
    }

    private func user(_ id: String, _ text: String) -> JSONValue {
        .object(["id": .string(id), "type": .string("userMessage"),
                 "content": .array([.object(["type": .string("text"), "text": .string(text)])])])
    }

    private func message(_ id: String, _ text: String, phase: String) -> JSONValue {
        .object(["id": .string(id), "type": .string("agentMessage"), "text": .string(text), "phase": .string(phase)])
    }

    private func command(_ id: String, output: String) -> JSONValue {
        .object([
            "id": .string(id), "type": .string("commandExecution"), "command": .string("swift test"),
            "cwd": .string("/tmp/yardlet-projection-performance"), "status": .string("completed"),
            "commandActions": .array([]), "aggregatedOutput": .string(output), "exitCode": .integer(0)
        ])
    }
}

private extension Duration {
    var milliseconds: Double {
        let parts = components
        return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
    }
}
