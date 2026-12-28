import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

@MainActor
final class ConversationFollowUpPlacementTests: XCTestCase {
    private let decoder = CodexTaskDecoder()
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private static let workspace = URL(filePath: "/tmp/yardlet-follow-up", directoryHint: .isDirectory)

    func testACodexMessageSteeredAfterTheWorkBeganIsInTheWork() throws {
        let presentation = CodexConversationProjection.presentation(
            codexThread(finished: true), workspaceURL: Self.workspace, historySelection: nil
        )
        let turn = try XCTUnwrap(presentation.turns.first)
        XCTAssertEqual(turn.prompt.map(\.id), ["u1"])
        XCTAssertEqual(turn.work.map(\.id), ["m1", "c1", "u2", "m2"])
        XCTAssertEqual(turn.answers.map(\.id), ["a1"])
        XCTAssertEqual(turn.workKeptWhenFolded.map(\.id), ["u2"], "the person's message stays in view after the answer")

        let fromTask = TaskMessage(senderID: UUID().uuidString, senderName: "Coordinator", body: "Use Python instead")
        let sentByTaskPresentation = CodexConversationProjection.presentation(
            codexThread(finished: true, followUp: fromTask.text(in: .yardlet)),
            workspaceURL: Self.workspace, historySelection: nil
        )
        let sentByTask = try XCTUnwrap(sentByTaskPresentation.turns.first)
        let taskItem = try XCTUnwrap(sentByTask.work.first { $0.id == "u2" })
        XCTAssertNotNil(taskItem.taskMessage)
        XCTAssertFalse(taskItem.isPersonMessage)
        XCTAssertFalse(sentByTask.place(of: taskItem).isRequest)
        XCTAssertEqual(sentByTask.workKeptWhenFolded.map(\.id), ["u2"],
                       "another task's message stays in view after the answer")
        let taskStretches = sentByTask.workStretches
        XCTAssertEqual(taskStretches.count, 2)
        XCTAssertNil(taskStretches[0].message)
        XCTAssertEqual(taskStretches[0].work.map(\.id), ["m1", "c1"])
        XCTAssertTrue(taskStretches[0].kept.isEmpty)
        XCTAssertTrue(taskStretches[0].hidesWork)
        XCTAssertNotNil(taskStretches[0].foldTitle(harness: .codex))
        XCTAssertEqual(taskStretches[1].message?.id, "u2")
        XCTAssertEqual(taskStretches[1].work.map(\.id), ["m2"])
        XCTAssertTrue(taskStretches[1].kept.isEmpty)
        XCTAssertTrue(taskStretches[1].hidesWork)

        let remoteTaskTurn = RemoteConversationProjection.turn(sentByTask, harness: .codex, workspaceURL: Self.workspace)
        let remoteTaskItem = try XCTUnwrap(remoteTaskTurn.items.first { $0.id == "i:u2" })
        XCTAssertNotEqual(remoteTaskItem.inWork, true)
        XCTAssertEqual(remoteTaskItem.sender?.kind, "task")
        let remoteRows = RemoteTurnFold.rows(remoteTaskTurn.items, folds: true)
        XCTAssertTrue(remoteRows.contains(.item(remoteTaskItem)))
        XCTAssertTrue(remoteRows.contains(.fold(after: remoteTaskItem.id)))

        let findUnits = ConversationFindSource.conversation(sentByTaskPresentation).units
        let taskFindUnit = try XCTUnwrap(findUnits.first { $0.id == "u2" })
        XCTAssertNil(taskFindUnit.revealID)

        var onlyKeptWork = decoder.thread(from: .object(["id": .string("thread-only-task")]))!
        onlyKeptWork.turns = [decoder.turn(from: .object([
            "id": .string("turn-only"), "status": .string("completed"),
            "items": .array([
                user("u1", "Port the script to Swift"),
                .object(["id": .string("a0"), "type": .string("agentMessage"),
                         "text": .string("Starting."), "phase": .string("final_answer")]),
                user("u2", fromTask.text(in: .yardlet)),
                .object(["id": .string("a1"), "type": .string("agentMessage"),
                         "text": .string("Done."), "phase": .string("final_answer")])
            ])
        ]), fallbackID: "turn-only")!]
        let withoutHiddenWork = try XCTUnwrap(CodexConversationProjection.presentation(
            CodexTaskState(thread: onlyKeptWork), workspaceURL: Self.workspace, historySelection: nil
        ).turns.first)
        XCTAssertEqual(withoutHiddenWork.work.map(\.id), ["a0", "u2"])
        XCTAssertEqual(withoutHiddenWork.workKeptWhenFolded.map(\.id), ["a0", "u2"])
        XCTAssertFalse(withoutHiddenWork.opensFoldedWork)
        XCTAssertEqual(withoutHiddenWork.workStretches.map(\.hidesWork), [false, false, false])

        var opening = codexThread(finished: true)
        opening.thread?.turns[0].items.swapAt(1, 3)
        let request = try XCTUnwrap(CodexConversationProjection.presentation(
            opening, workspaceURL: Self.workspace, historySelection: nil
        ).turns.first)
        XCTAssertEqual(request.prompt.map(\.id), ["u1", "u2"])
        XCTAssertFalse(request.work.contains { $0.id == "u2" })
    }

    func testAClaudeFollowUpReadIntoTheRunningTurnStaysInThatTurn() throws {
        let entries = claudeEntries(finished: false)
        let presentation = TranscriptConversationProjection.presentation(
            from: entries, harness: .claudeCode, status: .running, latestTurnIsComplete: false
        )
        XCTAssertEqual(presentation.turns.count, 1)
        let turn = try XCTUnwrap(presentation.turns.first)
        XCTAssertEqual(turn.prompt.map(\.id), [entries[0].id.uuidString])
        XCTAssertEqual(turn.work.map(\.id), entries[1..<4].map(\.id.uuidString))
        XCTAssertEqual(turn.answers.map(\.id), [entries[4].id.uuidString])
        XCTAssertEqual(turn.workKeptWhenFolded.map(\.id), entries[1..<4].map(\.id.uuidString),
                       "while it runs, what came after the message it finished stays in view")

        let finished = claudeEntries(finished: true)
        let idle = try XCTUnwrap(TranscriptConversationProjection.presentation(
            from: finished, harness: .claudeCode, status: .ready, latestTurnIsComplete: true
        ).turns.first)
        XCTAssertEqual(idle.actions.editLatest?.entryID, finished[3].id)
        XCTAssertEqual(idle.actions.restoreFiles?.entryID, finished[3].id)
        XCTAssertEqual(idle.answers.map(\.id), [finished[5].id.uuidString])
        XCTAssertEqual(idle.workKeptWhenFolded.map(\.id), [finished[1], finished[3], finished[4]].map(\.id.uuidString),
                       "the person's message stays in view, and so does every message Claude wrote")

        var sequential = finished
        sequential[3].joinsRunningTurn = nil
        XCTAssertEqual(TranscriptConversationProjection.presentation(
            from: sequential, harness: .claudeCode, status: .ready, latestTurnIsComplete: true
        ).turns.count, 2)
    }

    func testATaskMessageStaysInViewWhileNoticesAndScheduledMessagesStillFold() throws {
        var seconds = 0.0
        func next(_ content: TranscriptEntryContent, origin: TranscriptRequestOrigin? = nil,
                  joins: Bool? = nil) -> TranscriptEntry {
            defer { seconds += 1 }
            return TranscriptEntry(createdAt: start.addingTimeInterval(seconds), content: content,
                                   joinsRunningTurn: joins, origin: origin)
        }
        func bash(_ id: String, _ command: String) -> TranscriptEntry {
            next(.activity(HarnessActivity(id: id, kind: "Bash", title: "Bash", input: command, output: "ok\n"),
                           state: .completed))
        }

        let fromTask = TaskMessage(senderID: UUID().uuidString, senderName: "Coordinator", body: "Check tests too")
        let backgroundNotice = "<task-notification><status>completed</status><summary>Build finished</summary></task-notification>"
        let request = next(.user(text: "Port the script to Swift"))
        let firstReply = next(.assistant(text: "Reading the script first.", isStreaming: false))
        let firstCall = bash("toolu_1", "cat script.sh")
        let taskEntry = next(.user(text: fromTask.text(in: .yardlet)), joins: true)
        let secondCall = bash("toolu_2", "swift test")
        let noticeEntry = next(.user(text: backgroundNotice), joins: true)
        let systemNoticeEntry = next(.user(text: YardletSystemNotice.usageLimitReset.text), joins: true)
        let scheduledEntry = next(.user(text: "Check build"), origin: .scheduled, joins: true)
        let thirdCall = bash("toolu_3", "ls")
        let answer = next(.assistant(text: "Ported and tested.", isStreaming: false))

        let claude = try XCTUnwrap(TranscriptConversationProjection.presentation(
            from: [request, firstReply, firstCall, taskEntry, secondCall,
                   noticeEntry, systemNoticeEntry, scheduledEntry, thirdCall, answer],
            harness: .claudeCode, status: .ready, latestTurnIsComplete: true
        ).turns.first)
        XCTAssertTrue(claude.foldsWork)
        let taskItem = try XCTUnwrap(claude.work.first { $0.id == taskEntry.id.uuidString })
        XCTAssertNotNil(taskItem.taskMessage)
        XCTAssertFalse(taskItem.isPersonMessage)
        let noticeItem = try XCTUnwrap(claude.work.first { $0.id == noticeEntry.id.uuidString })
        XCTAssertTrue(noticeItem.isNotice)
        let systemNoticeItem = try XCTUnwrap(claude.work.first { $0.id == systemNoticeEntry.id.uuidString })
        XCTAssertTrue(systemNoticeItem.isNotice)
        let scheduledItem = try XCTUnwrap(claude.work.first { $0.id == scheduledEntry.id.uuidString })
        if case .scheduledTaskMessage = scheduledItem.kind {} else { XCTFail("expected scheduledTaskMessage") }

        XCTAssertEqual(claude.workKeptWhenFolded.map(\.id), [firstReply.id.uuidString, taskEntry.id.uuidString])
        let stretches = claude.workStretches
        XCTAssertEqual(stretches.map { $0.message?.id }, [nil, firstReply.id.uuidString, taskEntry.id.uuidString])
        XCTAssertEqual(stretches[1].work.map(\.id), [firstCall.id.uuidString])
        XCTAssertTrue(stretches[1].hidesWork)
        XCTAssertEqual(stretches[2].work.map(\.id), [
            secondCall.id.uuidString, noticeEntry.id.uuidString, systemNoticeEntry.id.uuidString,
            scheduledEntry.id.uuidString, thirdCall.id.uuidString
        ])
        XCTAssertTrue(stretches[2].kept.isEmpty)
        XCTAssertTrue(stretches[2].hidesWork)
        XCTAssertNotNil(stretches[2].foldTitle(harness: .claudeCode))

        let heartbeat = "<heartbeat><current_time_iso>t</current_time_iso><instructions>Check</instructions></heartbeat>"
        let codexScheduled = try XCTUnwrap(CodexConversationProjection.presentation(
            codexThread(finished: true, followUp: heartbeat),
            workspaceURL: Self.workspace, historySelection: nil
        ).turns.first)
        if case .scheduledTaskMessage = codexScheduled.work.first(where: { $0.id == "u2" })?.kind {} else {
            XCTFail("expected Codex scheduledTaskMessage")
        }
        XCTAssertEqual(codexScheduled.workKeptWhenFolded.map(\.id), [],
                       "scheduled task messages still fold after an answer")

        let codexNotice = try XCTUnwrap(CodexConversationProjection.presentation(
            codexThread(finished: true, followUp: YardletSystemNotice.usageLimitReset.text),
            workspaceURL: Self.workspace, historySelection: nil
        ).turns.first)
        XCTAssertEqual(codexNotice.work.first { $0.id == "u2" }?.isNotice, true)
        XCTAssertEqual(codexNotice.workKeptWhenFolded.map(\.id), [],
                       "system notices still fold after an answer")

        func makeItem(_ id: String, _ kind: ConversationItemKind,
                      taskMessage: TaskMessage? = nil) -> ConversationItem {
            var item = ConversationItem(id: id, kind: kind, phase: .completed,
                                        source: .transcript(TranscriptEntry(content: .plan(id))))
            item.taskMessage = taskMessage
            return item
        }
        var manyWork: [ConversationItem] = []
        for index in 0..<15 {
            let msg = TaskMessage(senderID: "sender-\(index)", senderName: "Worker \(index)", body: "Update \(index)")
            manyWork.append(makeItem("task-\(index)", .userMessage(text: msg.body, images: []), taskMessage: msg))
            manyWork.append(makeItem("cmd-\(index)", .command(ConversationCommand(
                command: "ls", workingDirectory: nil, status: "completed", output: nil,
                exitCode: nil, durationMilliseconds: nil
            ))))
        }
        let largeTurn = ConversationTurn(
            id: "large-task-turn", status: .completed, timing: ConversationTurnTiming(),
            prompt: [makeItem("p0", .userMessage(text: "Start", images: []))],
            work: manyWork,
            answers: [makeItem("end", .answer(text: "Done", isStreaming: false))]
        )
        let split = try XCTUnwrap(ConversationTurnRows.splitFolded(largeTurn))
        let folded = try XCTUnwrap(split.folded)
        XCTAssertGreaterThan(split.parts.count, 3)
        XCTAssertEqual(split.parts.flatMap(\.work), largeTurn.work)
        let splitStretches = zip(split.parts, folded).flatMap { part, foldedPart in
            part.workStretches(in: foldedPart).filter { $0.message != nil || !$0.work.isEmpty }
        }
        let wholeStretches = largeTurn.workStretches.filter { $0.message != nil || !$0.work.isEmpty }
        XCTAssertEqual(splitStretches.map { $0.message?.id }, wholeStretches.map { $0.message?.id })
        XCTAssertEqual(splitStretches.map { $0.hidden.map(\.id) }, wholeStretches.map { $0.hidden.map(\.id) })
    }

    func testLastTurnStartsAtTheTurnsRequest() throws {
        let edit = { (id: String, path: String) in
            TranscriptEntry(content: .activity(HarnessActivity(
                id: id, kind: "Write", title: "Write", input: path,
                diff: HarnessActivityDiff(path: path, oldText: nil, newText: "print(1)\n")
            ), state: .completed))
        }
        let request = TranscriptEntry(content: .user(text: "Port the script"))
        let entries = [
            request, edit("w1", "/tmp/yardlet-follow-up/a.py"),
            TranscriptEntry(content: .user(text: "Also b"), joinsRunningTurn: true), edit("w2", "/tmp/yardlet-follow-up/b.py")
        ]
        let diff = try XCTUnwrap(ConversationFileChangeProjection.lastTurnDiff(
            entries: entries, harness: .claudeCode, isRunning: false, workspaceURL: Self.workspace
        ))
        XCTAssertEqual(diff.turnID, request.id.uuidString)
        XCTAssertTrue(diff.text.contains("a.py") && diff.text.contains("b.py"), diff.text)
    }

    func testTheReadingCacheKeepsItsShape() throws {
        let plain = TranscriptEntry(content: .user(text: "Hi"))
        let plainJSON = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        XCTAssertFalse(plainJSON.contains("joinsRunningTurn"), plainJSON)
        let joined = TranscriptEntry(content: .user(text: "Also"), joinsRunningTurn: true)
        XCTAssertEqual(try JSONDecoder().decode(TranscriptEntry.self, from: JSONEncoder().encode(joined)), joined)
        let older = try JSONDecoder().decode(TranscriptEntry.self, from: Data(plainJSON.utf8))
        XCTAssertNil(older.joinsRunningTurn)
        var builder = TranscriptBuilder()
        builder.appendUser("Run it")
        builder.appendUser("Also this", joinsRunningTurn: true)
        XCTAssertEqual(builder.entries.map(\.joinsRunningTurn), [nil, true])
    }

    func testTheMessageIsDrawnWhereItWasTakenAndPartsTheFold() throws {
        let directory = try WindowlessRender.directory("conversation-m12f-qa")
        let size = NSSize(width: 760, height: 900)
        let request = "Port the script to Swift", answer = "Ported to Python."
        for followUps in [Array(Self.followUps.prefix(1)), Self.followUps] {
            let count = followUps.count
            for stage in Stage.allCases {
                for appearance in WindowlessRender.Appearance.allCases {
                    let codexTimeline = ConversationTimeline(
                        source: .codex(codexThread(stage, followUps: followUps), workspaceURL: Self.workspace,
                                       historySelection: nil),
                        actions: ConversationActions(forkCodexTurn: { _ in })
                    )
                    let claudeTimeline = ConversationTimeline(source: .transcript(
                        entries: claudeEntries(stage, followUps: followUps), harness: .claudeCode,
                        status: stage == .finished ? .ready : .running, latestTurnIsComplete: stage == .finished
                    ), actions: claudeActions())
                    let codex = try ConversationDrawing.draw(codexTimeline, size: size, appearance: appearance)
                    let claude = try ConversationDrawing.draw(claudeTimeline, size: size, appearance: appearance)
                    for (harness, drawing) in [(HarnessKind.codex, codex), (.claudeCode, claude)] {
                        let name = "follow-up-\(count)-\(stage)-\(harness == .codex ? "codex" : "claude-code")"
                        try WindowlessRender.writePNG(
                            drawing.capture.bitmap, to: directory.appending(path: "\(name)-\(appearance.rawValue).png")
                        )
                        let texts = drawing.elements.map(\.description)
                        let joined = texts.joined(separator: "\n")
                        func position(_ text: String) throws -> Int {
                            try XCTUnwrap(texts.firstIndex { $0.contains(text) }, "\(name): \(text)\n\(joined)")
                        }
                        XCTAssertFalse(drawing.elements.contains { ConversationDrawing.isRailTurn($0.label) },
                                       "one turn, not two:\n\(joined)")
                        for followUp in followUps {
                            XCTAssertEqual(texts.filter { $0.contains(followUp.message) }.count, 1, joined)
                        }
                        let turn = try XCTUnwrap(presentation(stage, followUps: followUps, harness: harness).turns.first)
                        if harness == .claudeCode {
                            let said = [request, "Reading the script first."]
                                + followUps.flatMap { [$0.message, $0.reply] } + (stage == .working ? [] : [answer])
                            let order = try said.map(position)
                            XCTAssertEqual(order, order.sorted(), "\(name):\n\(joined)")
                            XCTAssertTrue(turn.foldsWork, name)
                            if stage == .finished {
                                XCTAssertFalse(joined.contains("cat script.sh"), "\(name) folds the calls:\n\(joined)")
                            }
                            continue
                        }
                        guard turn.foldsWork else {
                            XCTAssertNotEqual(stage, .finished, name)
                            let order = try ([request, "Reading the script first."] + followUps.map(\.message)).map(position)
                            XCTAssertEqual(order, order.sorted(), "\(name):\n\(joined)")
                            for followUp in followUps {
                                XCTAssertLessThan(try position(followUp.message), try position(followUp.reply), "\(name):\n\(joined)")
                            }
                            continue
                        }
                        let stretches = ConversationDrawOrder.stretches(turn, harness: harness).dropFirst()
                        XCTAssertEqual(stretches.compactMap { $0.message?.id }, turn.work.filter(\.isPersonMessage).map(\.id), name)
                        let header = try XCTUnwrap(drawing.elements.firstIndex {
                            [$0.label, $0.value].contains { ConversationDrawing.isWorkTime($0) || $0 == L10n.string("Work details") }
                        }, joined)
                        var order = [try position(request), header]
                        var searchedFrom = header + 1
                        for followUp in followUps {
                            let message = try position(followUp.message)
                            let fold = try XCTUnwrap(drawing.elements[max(searchedFrom, message)...].firstIndex {
                                $0.value == L10n.string("Collapsed")
                            }, "\(name): the fold of the work after \(followUp.message)\n\(joined)")
                            order += [message, fold]
                            searchedFrom = fold + 1
                        }
                        order.append(try position(answer))
                        XCTAssertEqual(order, order.sorted(), "\(name), folded:\n\(joined)")
                        for hidden in ["Reading the script first."] + followUps.map(\.reply) {
                            XCTAssertFalse(joined.contains(hidden), "\(name) folds \(hidden):\n\(joined)")
                        }
                        let remote = RemoteConversationProjection.turn(turn, harness: harness, workspaceURL: nil).items
                        let folds = remote.first { $0.kind == .turn }?.foldsWork == true
                        let phone = RemoteTurnFold.rows(remote, folds: folds).map { row -> String in
                            guard case let .item(item) = row else { return "fold" }
                            return item.kind == .turn ? "header" : "\(item.kind.rawValue): \(item.text ?? "")"
                        }
                        XCTAssertEqual(phone, ["user: \(request)", "header"] + followUps.flatMap { ["user: \($0.message)", "fold"] }
                                       + ["assistant: \(answer)"], name)
                        let first = try XCTUnwrap(remote.first { $0.kind == .user && $0.text == followUps[0].message })
                        let opened = RemoteTurnFold.rows(remote, folds: folds, opened: [first.id])
                        XCTAssertTrue(opened.contains { if case let .item(item) = $0 { item.text == followUps[0].reply } else { false } },
                                      "\(name): the phone opens the work after the first message")
                        XCTAssertFalse(opened.contains { if case let .item(item) = $0 { item.text == "Reading the script first." } else { false } },
                                       "\(name): the phone keeps the work before it folded")
                        if stage == .answering {
                            XCTAssertLessThan(try position(answer), try position(L10n.string("Working")),
                                              "\(name): the live line under the answer\n\(joined)")
                        }
                    }
                    if stage == .finished {
                        try openFolds(codexTimeline, followUps: followUps, size: size, appearance: appearance,
                                      directory: directory)
                    }
                }
            }
        }
    }

    private func openFolds(_ timeline: ConversationTimeline, followUps: [FollowUp], size: NSSize,
                           appearance: WindowlessRender.Appearance, directory: URL) throws {
        let name = "follow-up-\(followUps.count)-finished-codex"
        let host = WindowlessRender.Host(
            timeline.environment(\.colorScheme, appearance.colorScheme)
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(ParityTheme.canvas),
            size: size, appearance: appearance
        )
        defer { host.close() }
        host.settle(passes: 10)
        let turn = try XCTUnwrap(presentation(.finished, followUps: followUps, harness: .codex).turns.first)
        let fold = ConversationDrawOrder.stretches(turn, harness: .codex)[1]
        XCTAssertTrue(host.hosting.pressButton(labeled: fold.foldTitle(harness: .codex) ?? L10n.string("Work details")), name)
        host.settle(passes: 10)
        try WindowlessRender.writePNG(try host.capture().bitmap,
                                      to: directory.appending(path: "\(name)-message-opened-\(appearance.rawValue).png"))
        var texts = host.accessibilityElements().map(\.description)
        var joined = texts.joined(separator: "\n")
        XCTAssertFalse(joined.contains("Reading the script first."), "the work before the message stays folded:\n\(joined)")
        for later in followUps.dropFirst() {
            XCTAssertFalse(joined.contains(later.reply), "the work after a later message stays folded:\n\(joined)")
        }
        func positions(_ order: [String]) throws -> [Int] {
            try order.map { text in try XCTUnwrap(texts.firstIndex { $0.contains(text) }, "\(name): \(text)\n\(joined)") }
        }
        let opened = try positions([followUps[0].message, followUps[0].reply] + followUps.dropFirst().map(\.message)
                                   + ["Ported to Python."])
        XCTAssertEqual(opened, opened.sorted(), "\(name), the message's work opened:\n\(joined)")

        XCTAssertTrue(host.hosting.pressTurnHeader(), name)
        host.settle(passes: 10)
        try WindowlessRender.writePNG(try host.capture().bitmap,
                                      to: directory.appending(path: "\(name)-all-opened-\(appearance.rawValue).png"))
        texts = host.accessibilityElements().map(\.description)
        joined = texts.joined(separator: "\n")
        let all = try positions(["Port the script to Swift", "Reading the script first."]
                                + followUps.flatMap { [$0.message, $0.reply] } + ["Ported to Python."])
        XCTAssertEqual(all, all.sorted(), "\(name), all opened:\n\(joined)")
    }

    private enum Stage: String, CaseIterable {
        case working
        case answering
        case finished
    }

    private struct FollowUp {
        let message: String
        let reply: String
        let command: String
    }

    private static let followUps = [
        FollowUp(message: "Use Python instead", reply: "Switching to Python.", command: "python3 port.py"),
        FollowUp(message: "Keep the tests too", reply: "Porting the tests as well.", command: "python3 -m pytest")
    ]

    private func presentation(_ stage: Stage, followUps: [FollowUp], harness: HarnessKind) -> ConversationPresentation {
        harness == .codex
            ? CodexConversationProjection.presentation(codexThread(stage, followUps: followUps), workspaceURL: Self.workspace,
                                                       historySelection: nil)
            : TranscriptConversationProjection.presentation(
                from: claudeEntries(stage, followUps: followUps), harness: .claudeCode,
                status: stage == .finished ? .ready : .running, latestTurnIsComplete: stage == .finished
            )
    }

    private func codexThread(finished: Bool, followUp: String = "Use Python instead") -> CodexTaskState {
        codexThread(finished ? .finished : .working,
                    followUps: [FollowUp(message: followUp, reply: "Switching to Python.", command: "")])
    }

    private func codexThread(_ stage: Stage, followUps: [FollowUp]) -> CodexTaskState {
        var items: [JSONValue] = [
            user("u1", "Port the script to Swift"),
            commentary("m1", "Reading the script first."),
            command("c1", "cat script.sh")
        ]
        for (index, followUp) in followUps.enumerated() {
            items.append(user("u\(index + 2)", followUp.message))
            items.append(commentary("m\(index + 2)", followUp.reply))
            if index < followUps.count - 1 { items.append(command("c\(index + 2)", followUp.command)) }
        }
        if stage != .working {
            items.append(.object(["id": .string("a1"), "type": .string("agentMessage"), "text": .string("Ported to Python."),
                                  "phase": .string("final_answer")]))
        }
        var turn: [String: JSONValue] = [
            "id": .string("turn-1"), "status": .string(stage == .finished ? "completed" : "inProgress"), "items": .array(items)
        ]
        if stage == .finished { turn["durationMs"] = .integer(Int64(2 + 3 * followUps.count) * 1_000) }
        var thread = decoder.thread(from: .object(["id": .string("thread-follow-up")]))!
        thread.turns = [decoder.turn(from: .object(turn), fallbackID: "turn-1")!]
        return CodexTaskState(thread: thread)
    }

    private func user(_ id: String, _ text: String) -> JSONValue {
        .object(["id": .string(id), "type": .string("userMessage"),
                 "content": .array([.object(["type": .string("text"), "text": .string(text)])])])
    }

    private func commentary(_ id: String, _ text: String) -> JSONValue {
        .object(["id": .string(id), "type": .string("agentMessage"), "text": .string(text), "phase": .string("commentary")])
    }

    private func command(_ id: String, _ command: String) -> JSONValue {
        .object(["id": .string(id), "type": .string("commandExecution"), "command": .string(command),
                 "cwd": .string(Self.workspace.path), "status": .string("completed"), "commandActions": .array([]),
                 "aggregatedOutput": .string("ok\n"), "exitCode": .integer(0)])
    }

    private func claudeEntries(finished: Bool) -> [TranscriptEntry] {
        claudeEntries(finished ? .finished : .working, followUps: Array(Self.followUps.prefix(1)))
    }

    private func claudeEntries(_ stage: Stage, followUps: [FollowUp]) -> [TranscriptEntry] {
        var seconds = 0.0
        func next(_ content: TranscriptEntryContent, joins: Bool? = nil) -> TranscriptEntry {
            defer { seconds += 1 }
            return TranscriptEntry(createdAt: start.addingTimeInterval(seconds), content: content, joinsRunningTurn: joins)
        }
        func bash(_ id: String, _ command: String) -> TranscriptEntry {
            next(.activity(HarnessActivity(id: id, kind: "Bash", title: "Bash", input: command, output: "ok\n"),
                           state: .completed))
        }
        var entries = [
            next(.user(text: "Port the script to Swift")),
            next(.assistant(text: "Reading the script first.", isStreaming: false)),
            bash("toolu_bash", "cat script.sh")
        ]
        for (index, followUp) in followUps.enumerated() {
            entries.append(next(.user(text: followUp.message), joins: true))
            let isLast = index == followUps.count - 1
            entries.append(next(.assistant(text: followUp.reply, isStreaming: stage == .working && isLast)))
            if !isLast { entries.append(bash("toolu_bash_\(index)", followUp.command)) }
        }
        if stage != .working {
            entries.append(next(.assistant(text: "Ported to Python.", isStreaming: stage == .answering)))
        }
        return entries
    }

    private func claudeActions() -> ConversationActions {
        var actions = ConversationActions(rewind: ConversationRewindActions(
            beginCodexEdit: { _ in }, beginClaudeEdit: { _ in }, cancelEdit: {}, loadFilePoints: { [] },
            previewFiles: { _ in throw CancellationError() }, restoreFiles: { _ in throw CancellationError() }
        ))
        actions.branch = { _ in }
        return actions
    }
}
