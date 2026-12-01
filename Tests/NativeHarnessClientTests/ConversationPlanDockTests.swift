import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

final class ConversationPlanDockTests: XCTestCase {
    func testTheLatestTurnPinsOnlyANonemptyRunningOrUnfinishedPlan() {
        let completed = ConversationPlan.parse("☑ First\n☑ Last")
        let unfinished = ConversationPlan.parse("☑ First\n☐ Remaining")
        var conversation = sample()
        conversation.turns[0].plan = completed
        XCTAssertEqual(conversation.composerPlan(hasWaitingRequest: false), completed)
        conversation.turns[0].status = .completed
        XCTAssertNil(conversation.composerPlan(hasWaitingRequest: false))
        conversation.turns[0].plan = unfinished
        XCTAssertEqual(conversation.composerPlan(hasWaitingRequest: false), unfinished)
        conversation.turns.append(ConversationTurn(id: "new", status: .running, timing: .init()))
        XCTAssertNil(conversation.composerPlan(hasWaitingRequest: false))
        conversation.turns[1].plan = ConversationPlan.parse("No tasks")
        XCTAssertNil(conversation.composerPlan(hasWaitingRequest: false))
    }

    func testProgressHeadlinePrefersRunningThenUnfinishedThenLast() {
        let running = ConversationPlan.parse("[x] Done\n[pending] Queued\n[in_progress] Current")
        XCTAssertEqual(running.completedCount, 1)
        XCTAssertEqual(running.steps.count, 3)
        XCTAssertEqual(running.headlineStep?.text, "Current")
        let queued = ConversationPlan.parse("[x] Done\n[blocked] Waiting\n[pending] Queued")
        XCTAssertEqual(queued.headlineStep?.text, "Waiting")
        let completed = ConversationPlan.parse("[x] Done\n[x] Last")
        XCTAssertEqual(completed.completedCount, 2)
        XCTAssertEqual(completed.headlineStep?.text, "Last")
    }

    func testTypedAndTranscriptPlansReachTheSameDockThroughRemoteTurns() throws {
        for harness in [HarnessKind.claudeCode, .antigravityCLI, .codex] {
            let planText = harness == .claudeCode ? "☑ Done\n◉ Current" : "[completed] Done\n[in_progress] Current"
            let entries = [entry(.user(text: "Keep going")), entry(.plan(planText))]
            let local: ConversationPresentation
            if harness == .codex {
                let turn = LongConversationFixture.runningCodexTurn(0, request: "Keep going", calls: 0, paragraphs: 0)
                var state = LongConversationFixture.codex(threadID: "test", turns: [turn])
                state.thread?.turns[0].plan = CodexPlanState(explanation: nil, steps: [
                    CodexPlanStep(id: "done", text: "Done", status: .completed),
                    CodexPlanStep(id: "current", text: "Current", status: .inProgress)
                ])
                local = CodexConversationProjection.presentation(
                    state, workspaceURL: LongConversationFixture.workspace, historySelection: nil
                )
            } else {
                local = TranscriptConversationProjection.presentation(from: entries, harness: harness,
                                                                        status: .running, latestTurnIsComplete: false)
            }
            let outgoing = RemoteConversationProjection.conversation(local, workspaceURL: nil)
            let remote = ConversationPresentation(harness: harness, turns: outgoing.turns.map {
                RemoteTurnProjection.turn($0.items, turnID: $0.id, details: [:], hostName: "Test host")
            })
            for conversation in [local, remote] {
                let plan = try XCTUnwrap(conversation.composerPlan(hasWaitingRequest: false), harness.rawValue)
                XCTAssertEqual(plan.completedCount, 1)
                XCTAssertEqual(plan.headlineStep?.text, "Current")
                XCTAssertEqual(conversation.turns.last?.status, .running)
            }
        }
    }

    @MainActor
    func testDisclosureAndWaitingRequestsInTheConversation() async throws {
        let renders = ProcessInfo.processInfo.environment["YARDLET_PLAN_DOCK_RENDER"] == "1"
        let directory = renders ? try WindowlessRender.directory("composer-plan-qa") : nil
        let widths = renders ? [768, 390] : [390]
        let appearances = renders ? WindowlessRender.Appearance.allCases : [.light]
        for width in widths {
            for appearance in appearances {
                try await reviewDock(width: width, appearance: appearance, directory: directory)
            }
        }
    }

    @MainActor
    func testStreamingWithLongHistoryLeavesTheChecklistUndrawnUntilItChanges() async throws {
        guard ProcessInfo.processInfo.environment["YARDLET_PLAN_DOCK_RENDER"] == "1" else {
            throw XCTSkip("Enable the composer checklist rendering and performance review")
        }
        let historyCount = 1_000
        var state = LongConversationFixture.codex(threadID: "streaming-plan", turns:
            (0..<historyCount).map { LongConversationFixture.codexTurn($0) } + [
                LongConversationFixture.runningCodexTurn(historyCount, request: "Keep going", calls: 0, paragraphs: 1)
            ])
        let item = try XCTUnwrap(state.thread?.turns[historyCount].items.indices.last)
        state.thread?.turns[historyCount].items[item].lifecycle = .inProgress
        state.thread?.turns[historyCount].plan = CodexPlanState(explanation: nil, steps: [
            CodexPlanStep(id: "current", text: "Write the result", status: .inProgress)
        ])
        let feed = ConversationStreamingCostTests.CodexFeed(state)
        let host = WindowlessRender.Host(StreamingFixture(feed: feed), size: NSSize(width: 768, height: 440))
        defer { host.close() }
        await host.settle(until: {
            host.accessibilityElements().contains { $0.label == L10n.string("Task checklist") }
        })
        ViewBodyCensus.isEnabled = true
        ViewBodyCensus.reset()
        defer { ViewBodyCensus.isEnabled = false }

        let publications = 24
        for fragment in 0..<publications {
            guard case var .agentMessage(message) = feed.state.thread?.turns[historyCount].items[item].content else {
                return XCTFail("Expected a streaming Codex answer")
            }
            let draws = ViewBodyCensus[.conversationTimeline]
            message.text = "Result fragment \(fragment)"
            feed.state.thread?.turns[historyCount].items[item].content = .agentMessage(message)
            await host.settle(until: { ViewBodyCensus[.conversationTimeline] > draws })
        }
        print("[composer-checklist] \(historyCount) earlier turns, \(publications) publications, "
              + "\(ViewBodyCensus[.conversationTimeline]) timeline draws, "
              + "\(ViewBodyCensus[.conversationPlanDock]) dock draws")
        XCTAssertEqual(ViewBodyCensus[.conversationPlanDock], 0)
        feed.state.thread?.turns[historyCount].plan?.steps[0] =
            CodexPlanStep(id: "current", text: "Write the result", status: .completed)
        await host.settle(until: {
            host.accessibilityElements().contains { $0.label == L10n.string("Task checklist")
                && $0.value.contains(L10n.format("%lld of %lld done", Int64(1), Int64(1))) }
        })
        XCTAssertGreaterThan(ViewBodyCensus[.conversationPlanDock], 0)
    }

    private struct StreamingFixture: View {
        let feed: ConversationStreamingCostTests.CodexFeed

        var body: some View {
            ConversationTimeline(source: .codex(feed.state, workspaceURL: LongConversationFixture.workspace,
                                                historySelection: nil))
        }
    }

    @MainActor
    private func reviewDock(width: Int, appearance: WindowlessRender.Appearance, directory: URL?) async throws {
        let label = L10n.string("Task checklist")
        let completedStep = "기존 대화에서 도구가 보낸 진행 단계를 확인하기"
        let plan = ConversationPlan.parse("""
            ☑ \(completedStep)
            ☑ 세 가지 하네스의 진행 단계 표시를 비교하기
            ◉ 분할 화면의 폭이 좁아져도 진행 중인 단계의 긴 문장이 단어 사이에서 자연스럽게 두 줄 이상으로 나뉘는지 확인하기
            ☐ 승인 요청이 들어오면 요청 카드의 버튼과 작성창이 한 화면에 보이는지 살펴보기
            ☐ 작업을 완료한 뒤 접힌 체크리스트가 자동으로 사라지는지 확인하기
            """)
        let conversation = sample(plan: plan)
        let host = WindowlessRender.Host(
            DockFixture(conversation: conversation, appearance: appearance),
            size: NSSize(width: width, height: 440), appearance: appearance
        )
        defer { host.close() }

        func hasLabel(_ text: String) -> Bool {
            host.accessibilityElements().contains { $0.label.contains(text) || $0.value.contains(text) }
        }
        func hasDisclosure(_ state: String) -> Bool {
            host.accessibilityElements().contains { $0.label == label && $0.value.hasSuffix(L10n.string(state)) }
        }
        func save(_ state: String) throws {
            guard let directory else { return }
            try WindowlessRender.writePNG(host.capture().bitmap,
                                          to: directory.appending(path: "plan-\(width)-\(state)-\(appearance.suffix).png"))
        }

        await host.settle(until: { hasDisclosure("Collapsed") })
        XCTAssertFalse(hasLabel(completedStep), "The running turn's inline plan is represented by the dock")
        try save("collapsed")
        XCTAssertTrue(host.hosting.pressButton(labeled: label))
        await host.settle(until: { hasDisclosure("Expanded") && hasLabel(completedStep) })
        try save("expanded")
        XCTAssertTrue(host.hosting.pressButton(labeled: label))
        await host.settle(until: { hasDisclosure("Collapsed") && !hasLabel(completedStep) })
        XCTAssertTrue(host.hosting.pressButton(labeled: label))
        await host.settle(until: { hasDisclosure("Expanded") })

        var waiting = conversation
        for form in [nil, ConversationRequestForm.choices([
            PermissionQuestion(question: "어느 검사를 먼저 실행할까요?", options: [.init(label: "단위 테스트")])
        ])] {
            let requestTitle = form == nil ? "명령 실행 승인" : "검사 선택"
            waiting.turns[0].requests = [ConversationRequest(id: requestTitle, title: requestTitle, form: form,
                                                             state: .pending, source: .transcript(entry(.user(text: ""))))]
            host.hosting.rootView = DockFixture(conversation: waiting, appearance: appearance)
            await host.settle(until: { hasLabel(requestTitle) && !hasLabel(label) })
            XCTAssertFalse(hasLabel(label))
        }
        host.hosting.rootView = DockFixture(conversation: conversation, appearance: appearance)
        await host.settle(until: { hasDisclosure("Collapsed") })
    }

    private func sample(plan: ConversationPlan? = ConversationPlan.parse("☐ First")) -> ConversationPresentation {
        let prompt = entry(.user(text: "진행 중인 작업과 남은 단계를 확인해 주세요."))
        let turn = ConversationTurn(
            id: "current", status: .running, timing: .init(),
            prompt: [ConversationItem(id: prompt.id.uuidString,
                                      kind: .userMessage(text: "진행 중인 작업과 남은 단계를 확인해 주세요.", images: []),
                                      phase: .completed, source: .transcript(prompt))],
            plan: plan, progress: .thinking, hasWorkDetails: true
        )
        return ConversationPresentation(harness: .claudeCode, turns: [turn])
    }

    private func entry(_ content: TranscriptEntryContent) -> TranscriptEntry {
        TranscriptEntry(id: UUID(), createdAt: .now, content: content)
    }

    private struct DockFixture: View {
        let conversation: ConversationPresentation
        let appearance: WindowlessRender.Appearance

        @State private var draft = TaskComposerDraft()

        var body: some View {
            VStack(spacing: 0) {
                ConversationTimeline(source: .presented(conversation))
                PromptComposer(harness: conversation.harness, composerDraft: draft, isRunning: true)
            }
            .background(ParityTheme.canvas)
            .environment(\.colorScheme, appearance.colorScheme)
            .environment(\.locale, Locale(identifier: "ko"))
        }
    }
}
