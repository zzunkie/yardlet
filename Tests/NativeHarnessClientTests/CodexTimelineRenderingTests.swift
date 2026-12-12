import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class CodexTimelineRenderingTests: XCTestCase {
    private let decoder = CodexTaskDecoder()

    func testAStoppedTurnReadsAsStoppedInItsHeaderAndCommandCard() throws {
        let output = (1...30).map { "Test Case 'ReducerTests.test\($0)' passed (0.0\($0 % 10) seconds)." }
            .joined(separator: "\n") + "\n"
        let state = thread([
            turn("turn-1", status: "completed", durationMs: 41_000, items: [
                user("u1", "Run the tests"),
                command("c0", "swift test --filter Reducer", status: "completed", output: "All 30 tests passed.\n", exitCode: 0),
                answer("a1", "All 30 tests pass.")
            ]),
            turn("turn-2", status: "interrupted", durationMs: 22_000, items: [
                user("u2", "Run the full suite again"),
                command("c1", "swift test --build-system native", status: "interrupted", output: output)
            ])
        ])
        try render(timeline(state), height: 300, name: "stopped-turn")

        try render(commandCards(state).padding(24), height: 420, name: "stopped-command-card")

        let write = #"/bin/zsh -lc "printf 'hi\\n' > ../outside-test.txt""#
        var denied = thread([turn("turn-3", status: "inProgress", items: [
            user("u3", "Write hi to ../outside-test.txt using a shell command."),
            command("c3", write, status: "inProgress", output: nil)
        ])])
        let reducer = CodexTaskReducer()
        let ids: [String: JSONValue] = ["threadId": .string("thread-qa"), "turnId": .string("turn-3")]
        XCTAssertTrue(reducer.applyServerRequest(
            id: .string("approval-3"), method: "item/commandExecution/requestApproval",
            params: .object(ids.merging([
                "itemId": .string("c3"), "command": .string(write), "cwd": .string("/Users/me/yardlet"),
                "reason": .string("Allow writing hi to ../outside-test.txt outside the writable workspace?")
            ]) { $1 }), sequence: 1, to: &denied))
        XCTAssertTrue(reducer.resolveServerRequest(
            id: "s:approval-3", response: .object(["decision": .string("cancel")]), in: &denied))
        reducer.applyNotification(method: "serverRequest/resolved", params: .object([
            "threadId": .string("thread-qa"), "requestId": .string("approval-3")
        ]), sequence: 2, to: &denied)
        XCTAssertTrue(reducer.applyNotification(method: "item/completed", params: .object(ids.merging([
            "item": command("c3", write, status: "declined", output: nil)
        ]) { $1 }), sequence: 3, to: &denied))
        XCTAssertTrue(reducer.applyNotification(method: "turn/completed", params: .object([
            "threadId": .string("thread-qa"),
            "turn": .object(["id": .string("turn-3"), "status": .string("interrupted"),
                             "durationMs": .integer(56_000), "items": .array([])])
        ]), sequence: 4, to: &denied))
        let card = try XCTUnwrap(CodexConversationProjection.presentation(
            denied, workspaceURL: URL(filePath: "/Users/me/yardlet"), historySelection: nil
        ).turns.last?.work.compactMap { item -> ConversationRequest? in
            if case let .request(request) = item.kind { request } else { nil }
        }.first)
        XCTAssertEqual(card.state, .denied)
        XCTAssertEqual(card.stateTitle, L10n.string("Denied"))
        try render(timeline(denied), height: 460, name: "denied-and-stopped")
    }

    func testARunningCommandShowsItsLatestLinesAsTheyStream() throws {
        var state = thread([
            turn("turn-1", status: "inProgress", items: [user("u1", "Build the app")])
        ])
        let reducer = CodexTaskReducer()
        var sequence: UInt64 = 0
        func apply(_ method: String, _ params: [String: JSONValue]) {
            sequence += 1
            var params = params
            params["threadId"] = .string("thread-qa")
            params["turnId"] = .string("turn-1")
            XCTAssertTrue(reducer.applyNotification(method: method, params: .object(params), sequence: sequence, to: &state))
        }
        apply("item/started", ["item": command("c1", "swift build --build-system native", status: "inProgress", output: nil)])
        for index in 1...640 {
            apply("item/commandExecution/outputDelta", [
                "itemId": .string("c1"), "delta": .string("[\(index)/640] Compiling NativeHarnessClient File\(index).swift\n")
            ])
        }
        guard case let .commandExecution(live) = state.thread?.turns.first?.items.last?.content else {
            return XCTFail("the running command should keep its card")
        }
        XCTAssertTrue(CodexCommandOutputWindow(live.aggregatedOutput ?? "").text
            .hasSuffix("[640/640] Compiling NativeHarnessClient File640.swift"))
        try render(timeline(state), height: 420, name: "running-command")
    }

    func testAPlanModeTurnShowsItsPlanCardAndAsksToImplementIt() throws {
        let plan = """
        # Show stopped turns

        1. Replace **Worked for** with *You stopped after* on interrupted turns.
        2. Read `Stopped` on interrupted command cards.
        3. Cover both with focused tests.
        """
        var planTurn = turn("turn-1", status: "completed", durationMs: 95_000, items: [
            user("u1", "Plan a fix for how stopped turns read"),
            .object(["id": .string("p1"), "type": .string("plan"), "text": .string(plan)]),
            answer("a1", "This keeps the change to the timeline and its projection.")
        ])
        planTurn.items.append(notice("n1", kind: "modelRerouted", message: "gpt-5.5-mini", reason: "highRiskCyberActivity"))
        planTurn.items.append(notice("n2", kind: "warning", message: "Under-development features enabled: memories"))
        try render(timeline(thread([planTurn]), onImplementPlan: { _ in }), height: 640, name: "plan-turn")
    }

    func testAStreamingPlanReadsAsWritingAndTheImplementRequestShowsAsTheChoice() throws {
        var state = thread([
            turn("turn-1", status: "completed", durationMs: 30_000, items: [
                user("u1", "Plan the fix"),
                .object(["id": .string("p1"), "type": .string("plan"), "text": .string("# Plan\n1. Fix it")])
            ]),
            turn("turn-2", status: "completed", durationMs: 12_000, items: [
                user("u2", CodexPlanImplementation.request(for: "# Plan\n1. Fix it")),
                answer("a2", "Fixed.")
            ]),
            turn("turn-3", status: "inProgress", items: [user("u3", "Plan the next step")])
        ])
        state.thread?.turns[2].items.append(decoder.item(
            from: .object(["id": .string("p3"), "type": .string("plan"), "text": .string("# Next\n1. Measure the")]),
            fallbackID: "p3", lifecycle: .inProgress
        ))
        try render(timeline(state, onImplementPlan: { _ in }), height: 560, name: "writing-plan")
    }

    func testAnAsyncQuestionReadsAsItsTitleAndAnswersWithItsOptions() throws {
        let title = "The 1.03GB archive is ready, but Google asks to confirm the password right before the download. Tell me once you have signed in."
        let message: JSONValue = .object([
            "id": .string("a1"), "type": .string("agentMessage"), "phase": .string("final_answer"),
            "text": .string(title + "\n- Download sign-in done\n- Download later"),
            "questions": .array([.object(["title": .string(title),
                                          "options": .array([.string("Download sign-in done"), .string("Download later")])])])
        ])
        let state = thread([turn("turn-1", status: "completed", durationMs: 20_000, items: [
            user("u1", "Then let's download it here"), message
        ])])
        let presentation = CodexConversationProjection.presentation(
            state, workspaceURL: URL(filePath: "/Users/me/yardlet"), historySelection: nil)
        let latest = try XCTUnwrap(presentation.turns.last)
        XCTAssertEqual(latest.actions.questionsToAnswer.map(\.options), [["Download sign-in done", "Download later"]])
        XCTAssertEqual(latest.actions.questionsToAnswer.map(\.itemID), [#"["request_user_input_async","a1",0]"#],
                       "The question is known by the Codex app's ID for it")
        XCTAssertNil(latest.actions.answeredQuestions)
        XCTAssertEqual(latest.answers, [])
        XCTAssertFalse(latest.foldsWork)
        let shown = latest.work.compactMap { item -> String? in
            if case let .answer(text, _) = item.kind { text } else { nil }
        }
        XCTAssertEqual(shown, [title], "The message reads as the question, without the options as a list")

        var answers: [String] = []
        let view = TaskConversationView(
            harness: .codex, workspaceURL: URL(filePath: "/Users/me/yardlet"), entries: [], codexTaskState: state,
            actions: ConversationActions(retryTurn: { _ in }, answerQuestion: { answers.append($0) }))
        try render(view, height: 420, name: "async-question")

        var input = ConversationRequestFormInput()
        input.preselect(latest.actions.questionsToAnswer.map(ConversationQuestionStep.init))
        input.toggle("Download later", for: ConversationQuestionStep(latest.actions.questionsToAnswer[0]))
        let reply = try XCTUnwrap(CodexQuestionOptions.reply(latest.actions.questionsToAnswer, input: input))
        XCTAssertEqual(reply, "<send_user_message_question_reply>\n"
            + #"[{"questionItemId":"[\"request_user_input_async\",\"a1\",0]","question":""# + title
            + #"","answer":"Download later"}]"# + "\n</send_user_message_question_reply>")

        let answered = thread([
            turn("turn-1", status: "completed", items: [user("u1", "Then let's download it here"), message]),
            turn("turn-2", status: "inProgress", items: [user("u2", reply)])
        ])
        let next = CodexConversationProjection.presentation(
            answered, workspaceURL: URL(filePath: "/Users/me/yardlet"), historySelection: nil)
        XCTAssertTrue(next.turns.allSatisfy { $0.actions.questionsToAnswer.isEmpty })
        let record = try XCTUnwrap(next.turns.first?.actions.answeredQuestions)
        XCTAssertEqual(record.answers, [#"["request_user_input_async","a1",0]"#: ConversationQuestionAnswer(options: ["Download later"])])
        XCTAssertEqual(next.turns.last?.prompt.map(\.isReadByQuestionCard), [true], "the question card reads the reply")
        let orphanReply = reply.replacingOccurrences(of: #"\"a1\""#, with: #"\"other\""#)
        let orphan = CodexConversationProjection.presentation(thread([
            turn("turn-1", status: "completed", items: [user("u1", "Then let's download it here"), message]),
            turn("turn-2", status: "inProgress", items: [user("u2", orphanReply)])
        ]), workspaceURL: URL(filePath: "/Users/me/yardlet"), historySelection: nil)
        XCTAssertNil(orphan.turns.first?.actions.answeredQuestions)
        XCTAssertEqual(orphan.turns.last?.prompt.compactMap(\.sentText), ["Download later"])
        XCTAssertNil(next.turns.last?.actions.editDraft, "A reply's JSON goes back in no composer")
        try render(TaskConversationView(
            harness: .codex, workspaceURL: URL(filePath: "/Users/me/yardlet"), entries: [], codexTaskState: answered,
            actions: ConversationActions(retryTurn: { _ in }, answerQuestion: { answers.append($0) })),
            height: 520, name: "async-question-answered")

        let legacyState = thread([
            turn("turn-1", status: "completed", items: [user("u1", "Then let's download it here"), message]),
            turn("turn-2", status: "completed", items: [user("u2", "Download sign-in done")])
        ])
        let legacy = CodexConversationProjection.presentation(
            legacyState, workspaceURL: URL(filePath: "/Users/me/yardlet"), historySelection: nil)
        XCTAssertEqual(legacy.turns.first?.actions.answeredQuestions?.answers.values.map(\.options), [["Download sign-in done"]])
        let movedOnState = thread([
            turn("turn-1", status: "completed", items: [user("u1", "Then let's download it here"), message]),
            turn("turn-2", status: "completed", items: [user("u2", "Wait, let's do something else first")])
        ])
        let movedOn = CodexConversationProjection.presentation(
            movedOnState, workspaceURL: URL(filePath: "/Users/me/yardlet"), historySelection: nil)
        XCTAssertNil(movedOn.turns.first?.actions.answeredQuestions)
        XCTAssertTrue(movedOn.turns.allSatisfy { $0.actions.questionsToAnswer.isEmpty })
        CodexReducerSteps.assertCacheFollows([("asked", state), ("answered", answered), ("legacy reply", legacyState),
                                              ("moved on", movedOnState), ("asked again", state)])
    }

    private func timeline(_ state: CodexTaskState, onImplementPlan: ((String) -> Void)? = nil) -> some View {
        TaskConversationView(
            harness: .codex, workspaceURL: URL(filePath: "/Users/me/yardlet"), entries: [], codexTaskState: state,
            actions: ConversationActions(retryTurn: { _ in }, implementCodexPlan: onImplementPlan)
        )
    }

    private func commandCards(_ state: CodexTaskState) -> some View {
        let workspace = URL(filePath: "/Users/me/yardlet")
        let presentation = CodexConversationProjection.presentation(state, workspaceURL: workspace, historySelection: nil)
        let context = ConversationItemContext(harness: .codex, workspaceURL: workspace, actions: ConversationActions())
        return VStack(alignment: .leading, spacing: 14) {
            ForEach(presentation.turns, id: \.id) { turn in
                ForEach(turn.work.filter { if case .command = $0.kind { true } else { false } }) { item in
                    ConversationItemView(item: item, isTurnFinished: turn.status.isTerminal, context: context)
                }
            }
        }
    }

    func testAReplyTheQuestionCardReadsStaysInItsTurnButDrawsOnlyOnTheCard() throws {
        let asks: JSONValue = .object([
            "id": .string("a1"), "type": .string("agentMessage"), "phase": .string("final_answer"), "delivery": .string("async"),
            "text": .string("Download now?"),
            "questions": .array([.object(["title": .string("Download now?"), "options": .array([.string("Now"), .string("Later")])])])
        ])
        let questionID = CodexAsyncQuestionReply.itemID(messageID: "a1", index: 0)
        let reply = try XCTUnwrap(CodexAsyncQuestionReply.message([.init(questionItemID: questionID, question: "Download now?",
                                                                         answer: "Later")]))
        let call: JSONValue = .object(["id": .string("t2"), "type": .string("mcpToolCall"), "server": .string("files"),
                                       "tool": .string("download"), "status": .string("completed"),
                                       "arguments": .object([:]), "result": .null, "error": .null])
        func presentation(_ turns: [CodexTurnState]) -> ConversationPresentation {
            CodexConversationProjection.presentation(thread(turns), workspaceURL: URL(filePath: "/Users/me/yardlet"),
                                                     historySelection: nil)
        }
        let asking = turn("turn-1", status: "completed", items: [user("u1", "Get the archive"), asks])

        let opened = presentation([asking, turn("turn-2", status: "completed", items: [
            user("u2", reply), call, answer("m2", "Downloading it later.")
        ])])
        let replying = try XCTUnwrap(opened.turns.last)
        XCTAssertEqual(replying.prompt.map(\.id), ["u2"])
        XCTAssertEqual(replying.prompt.map(\.isReadByQuestionCard), [true])
        XCTAssertTrue(replying.foldsWork, "the turn still folds its work under its answer")
        XCTAssertEqual(replying.answers.map(\.id), ["m2"])
        XCTAssertTrue(TurnCompletionAnnouncement.answersPerson(opened.turns), "the person's reply opened it")

        let steered = presentation([turn("turn-1", status: "inProgress", items: [
            user("u1", "Get the archive"), asks, user("u2", reply)
        ])])
        let running = try XCTUnwrap(steered.turns.first)
        XCTAssertEqual(running.actions.answeredQuestions?.answers[questionID], ConversationQuestionAnswer(options: ["Later"]))
        XCTAssertEqual(running.work.first { $0.id == "u2" }?.isReadByQuestionCard, true)
        XCTAssertFalse(running.workKeptWhenFolded.contains { $0.id == "u2" }, "it does not part the fold")

        let withImage: JSONValue = .object(["id": .string("u2"), "type": .string("userMessage"), "content": .array([
            .object(["type": .string("text"), "text": .string(reply)]),
            .object(["type": .string("localImage"), "path": .string("/tmp/archive.png")])
        ])])
        let partial = try XCTUnwrap(CodexAsyncQuestionReply.message([
            .init(questionItemID: questionID, question: "Download now?", answer: "Later"),
            .init(questionItemID: CodexAsyncQuestionReply.itemID(messageID: "other", index: 0), question: "Keep it?", answer: "Yes")
        ]))
        for (name, message) in [("image", withImage), ("partial", user("u2", partial))] {
            let kept = presentation([asking, turn("turn-2", status: "completed", items: [message, answer("m2", "Done.")])])
            XCTAssertEqual(kept.turns.last?.prompt.map(\.isReadByQuestionCard), [false], name)
        }
    }

    func testASkippedOrBypassedAsyncQuestionStopsWaitingAndSendsNoEmptyReply() throws {
        let run = UUID().uuidString
        func asks(_ id: String, _ titles: [String]) -> JSONValue {
            .object([
                "id": .string(id), "type": .string("agentMessage"), "phase": .string("final_answer"),
                "delivery": .string("async"), "text": .string(titles.joined(separator: "\n")),
                "questions": .array(titles.map { .object(["title": .string($0), "options": .array([.string("Yes"), .string("No")])]) })
            ])
        }
        let first = asks("first-\(run)", ["Download now?", "Keep the old copy?"])
        func presentation(_ turns: [CodexTurnState]) -> ConversationPresentation {
            CodexConversationProjection.presentation(thread(turns), workspaceURL: URL(filePath: "/Users/me/yardlet"),
                                                     historySelection: nil)
        }
        func drawn(_ state: CodexTaskState) -> [String] {
            let appearance = WindowlessRender.Appearance.allCases[0]
            let host = WindowlessRender.Host(
                TaskConversationView(harness: .codex, workspaceURL: URL(filePath: "/Users/me/yardlet"), entries: [],
                                     codexTaskState: state, actions: ConversationActions(answerQuestionWhileWorking: { _ in }))
                    .environment(\.colorScheme, appearance.colorScheme)
                    .frame(width: 760, height: 900, alignment: .top).background(ParityTheme.canvas),
                size: NSSize(width: 760, height: 900), appearance: appearance)
            defer { host.close() }
            host.settle(passes: 10)
            return host.accessibilityElements().map(\.description)
        }
        let waiting = turn("turn-1", status: "inProgress", items: [user("u1", "Get the archive"), first])
        let questions = try XCTUnwrap(presentation([waiting]).turns.last?.actions.questionsToAnswer)
        XCTAssertEqual(questions.map(\.title), ["Download now?", "Keep the old copy?"], "a fresh question waits")
        let steps = questions.map(ConversationQuestionStep.init)

        var skipped = ConversationRequestFormInput()
        skipped.preselect(steps)
        steps.forEach { skipped.skip($0) }
        XCTAssertTrue(steps.allSatisfy(skipped.isSettled))
        XCTAssertNil(CodexQuestionOptions.reply(questions, input: skipped), "skipping every question sends nothing")
        XCTAssertNil(CodexAsyncQuestionReply.message([]))
        XCTAssertTrue(drawn(thread([waiting])).contains { $0.contains(L10n.string("Skip")) }, "the card waits")
        CodexQuestionSkips.shared.skip(questions)
        XCTAssertEqual(CodexQuestionSkips.shared.unskipped(questions), [], "the skipped card closes")
        XCTAssertFalse(drawn(thread([waiting])).contains { $0.contains(L10n.string("Skip")) }, "and is not drawn again")

        let later = turn("turn-1", status: "inProgress", items: [user("u1", "Get the archive"), first,
                                                                  asks("second-\(run)", ["Rename the folder?"])])
        let both = try XCTUnwrap(presentation([later]).turns.last?.actions.questionsToAnswer)
        XCTAssertEqual(CodexQuestionSkips.shared.unskipped(both).map(\.title), ["Rename the folder?"])
        let texts = drawn(thread([later]))
        XCTAssertGreaterThan(texts.filter { $0.contains("Rename the folder?") }.count, 1,
                             "a question asked after the skip gets its own card:\n\(texts.joined(separator: "\n"))")
        XCTAssertEqual(texts.filter { $0.contains("Keep the old copy?") }.count, 1, "the skipped ones stay closed")
        XCTAssertFalse(texts.contains { $0.contains(L10n.string("Not answered")) }, "the new card is not locked as answered")

        var partial = ConversationRequestFormInput()
        partial.preselect(steps)
        partial.toggle("No", for: steps[0])
        partial.skip(steps[1])
        let partialReply = try XCTUnwrap(CodexQuestionOptions.reply(questions, input: partial))
        XCTAssertEqual(CodexAsyncQuestionReply.answers(in: partialReply)?.map(\.questionItemID), [questions[0].itemID])
        let partlyAnswered = turn("turn-1", status: "inProgress", items: [user("u1", "Get the archive"), first,
                                                                           user("u2", partialReply)])
        XCTAssertEqual(presentation([partlyAnswered]).turns.last?.actions.questionsToAnswer, [],
                       "a reply that skips one question still closes the card")

        let chatted = turn("turn-1", status: "inProgress", items: [user("u1", "Get the archive"), first,
                                                                    user("u2", "Hold on, check the disk first")])
        XCTAssertEqual(CodexConversationProjection.pendingQuestions(in: chatted), [], "a chat message moves past the card")
        XCTAssertEqual(presentation([chatted]).turns.last?.actions.questionsToAnswer, [])

        let emptyReply = CodexAsyncQuestionReply.opening + "\n[]\n" + CodexAsyncQuestionReply.closing
        XCTAssertTrue(CodexAsyncQuestionReply.isSkip(emptyReply))
        XCTAssertNil(CodexAsyncQuestionReply.answers(in: emptyReply))
        let recordedWhileWorking = presentation([turn("turn-1", status: "inProgress", items: [
            user("u1", "Get the archive"), first, user("u2", emptyReply)
        ])])
        let running = try XCTUnwrap(recordedWhileWorking.turns.last)
        XCTAssertEqual(running.actions.questionsToAnswer, [])
        XCTAssertFalse((running.prompt + running.work).contains { $0.id == "u2" }, "a recorded empty reply draws no bubble")
        let recordedState = thread([
            turn("turn-1", status: "completed", items: [user("u1", "Get the archive"), first]),
            turn("turn-2", status: "completed", items: [user("u2", emptyReply), answer("m2", "Skipping those.")])
        ])
        let recordedAsTurn = CodexConversationProjection.presentation(
            recordedState, workspaceURL: URL(filePath: "/Users/me/yardlet"), historySelection: nil)
        XCTAssertTrue(recordedAsTurn.turns.allSatisfy { $0.actions.questionsToAnswer.isEmpty })
        XCTAssertNil(recordedAsTurn.turns.first?.actions.answeredQuestions)
        XCTAssertEqual(recordedAsTurn.turns.last?.prompt, [])
        XCTAssertNil(recordedAsTurn.turns.last?.actions.editDraft)

        let snapshot = CodexTranscriptSnapshotProjection.entries(from: recordedState)
        XCTAssertFalse(snapshot.contains { if case let .user(text, _) = $0.content { text.contains(CodexAsyncQuestionReply.opening) }
                                           else { false } }, "a snapshot keeps no empty reply")
        var builder = TranscriptBuilder()
        builder.appendUser("Get the archive")
        builder.appendUser(emptyReply)
        let kept = TranscriptConversationProjection.presentation(from: builder.entries, harness: .codex, status: .ready,
                                                                 latestTurnIsComplete: true)
        let sent = kept.turns.flatMap { ($0.prompt + $0.work).compactMap(\.sentText) }
        XCTAssertEqual(sent, ["Get the archive"], "an archived or detached Codex transcript draws no empty reply")
    }

    private func thread(_ turns: [CodexTurnState]) -> CodexTaskState {
        var thread = decoder.thread(from: .object(["id": .string("thread-qa")]))!
        thread.turns = turns
        return CodexTaskState(thread: thread)
    }

    private func turn(_ id: String, status: String, durationMs: Int64? = nil, items: [JSONValue]) -> CodexTurnState {
        var value: [String: JSONValue] = ["id": .string(id), "status": .string(status), "items": .array(items)]
        if let durationMs { value["durationMs"] = .integer(durationMs) }
        return decoder.turn(from: .object(value), fallbackID: id)!
    }

    private func user(_ id: String, _ text: String) -> JSONValue {
        .object(["id": .string(id), "type": .string("userMessage"),
                 "content": .array([.object(["type": .string("text"), "text": .string(text)])])])
    }

    private func answer(_ id: String, _ text: String) -> JSONValue {
        .object(["id": .string(id), "type": .string("agentMessage"), "text": .string(text), "phase": .string("final_answer")])
    }

    private func command(_ id: String, _ command: String, status: String, output: String?, exitCode: Int64? = nil) -> JSONValue {
        .object([
            "id": .string(id), "type": .string("commandExecution"), "command": .string(command),
            "cwd": .string("/Users/me/yardlet"), "status": .string(status), "commandActions": .array([]),
            "aggregatedOutput": output.map(JSONValue.string) ?? .null,
            "exitCode": exitCode.map(JSONValue.integer) ?? .null
        ])
    }

    private func notice(_ id: String, kind: String, message: String, reason: String? = nil) -> CodexItemState {
        var raw: [String: JSONValue] = [
            "id": .string(id), "type": .string(CodexNoticeItem.itemType),
            "kind": .string(kind), "message": .string(message)
        ]
        raw["reason"] = reason.map(JSONValue.string)
        return decoder.item(from: .object(raw), fallbackID: id, lifecycle: .completed)
    }

    private func render<Content: View>(_ content: Content, height: CGFloat, name: String) throws {
        let captures = try WindowlessRender.hostedInBothAppearances(
            name, in: WindowlessRender.directory("codex-timeline-qa"), size: NSSize(width: 760, height: height)
        ) { appearance in
            content
                .environment(\.colorScheme, appearance.colorScheme)
                .frame(width: 760, height: height, alignment: .top)
                .background(ParityTheme.canvas)
        }
        for capture in captures {
            XCTAssertEqual(capture.bitmap.pixelsWide, Int(760 * capture.backingScaleFactor))
        }
    }
}
