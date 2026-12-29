import XCTest
@testable import NativeHarnessClient

final class WindowsRailCardsTests: XCTestCase {
    private let task = UUID()

    func testASettingsDetailGivesWayBeforeItsTitle() {
        XCTAssertEqual(RailValueLimits(title: 90, detail: 60, in: 167), RailValueLimits(title: 90, detail: 60, in: 300))
        let short = RailValueLimits(title: 100, detail: 90, in: 167)
        XCTAssertEqual(short.title, 100)
        XCTAssertEqual(short.detail, 67)
        let long = RailValueLimits(title: 150, detail: 60, in: 167)
        XCTAssertEqual(long.title, 150)
        XCTAssertNil(long.detail)
        XCTAssertEqual(RailValueLimits(title: 180, detail: nil, in: 167).title, 138)
        XCTAssertEqual(RailValueLimits(title: 80, detail: nil, in: -5).title, 0)
    }

    @MainActor
    func testACodeFileHasItsOwnMark() {
        let glyph = { (name: String) in RailCards.glyph(URL(filePath: "C:/work/shop/\(name)")) }
        XCTAssertEqual(glyph("main.swift"), glyph("Tool.PY"))
        XCTAssertNotEqual(glyph("main.swift"), glyph("notes.txt"))
        XCTAssertNotEqual(glyph("main.swift"), glyph("index.html"))
    }

    private func reading(attached: Bool = true, status: SessionStatus = .running, stopping: Set<String> = [],
                         model: String? = nil, editing: Set<UUID> = [],
                         _ change: (inout SessionRailContent) -> Void = { _ in }) -> RailFeed.Reading {
        let folder = URL(filePath: "C:/work/shop", directoryHint: .isDirectory)
        var content = SessionRailContent(environment: .init(
            folderName: "shop", folderURL: folder, additionalRoots: [],
            instructionSources: TaskInstructionSources(origin: .detected, paths: []), harness: .claudeCode))
        change(&content)
        return RailFeed.Reading(
            session: SessionRecord(id: task, harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: folder,
                                   title: "Badges", status: status, createdAt: .distantPast, updatedAt: .distantPast),
            options: ComposerSessionOptions(harnessName: "Claude Code", input: HarnessComposerInputPolicy(harness: .claudeCode),
                                            submission: .providerInput),
            content: content, preferences: SessionRailPreferences(), isAttached: attached, suggestionProgress: [:],
            stopping: stopping, modelNames: HarnessModelNames(harness: .claudeCode, threadModel: model), editing: editing)
    }

    @MainActor
    func testABackgroundSubagentIsFoundAgainFromItsSavedCall() throws {
        let id = UUID()
        for output in ["Started agent \(id.uuidString) on Codex. wait_tasks with this id returns its answer.\n",
                       "Queued agent \(id.uuidString) on Codex; it starts when there is room.",
                       "agent_id: \(id.uuidString)\nharness: codex · state: completed\n\nDone."] {
            var builder = TranscriptBuilder()
            builder.appendUser("Review the change")
            builder.apply(.activityStarted(HarnessActivity(
                id: "call", kind: "mcp__yardlet__run_agent", title: "run_agent",
                input: #"{"harness":"codex","prompt":"Check the migration","background":true}"#)))
            builder.apply(.activityCompleted(HarnessActivity(
                id: "call", kind: "mcp__yardlet__run_agent", title: "run_agent",
                input: #"{"harness":"codex","prompt":"Check the migration","background":true}"#, output: output)))
            let agent = try XCTUnwrap(SessionRailAgents.make(harness: .claudeCode, entries: builder.entries,
                                                             codexState: nil)?.agents.first)
            XCTAssertEqual(agent.kind, .yardletAgent(agentID: id, prompt: "Check the migration"), output)
            XCTAssertTrue(agent.opensPanel)
        }
        XCTAssertNil(ConversationAgentRunProjection.agentID(inResult: "Started agent soon"))
        XCTAssertNil(ConversationAgentRunProjection.agentID(inResult: "It said: Started agent \(id.uuidString)"))
    }

    @MainActor
    func testAnAntigravitySubagentStopsCountingAsRunning() throws {
        typealias Subagent = AntigravityConversationStore.Subagent
        let read: [(String, Bool, Subagent.Status)] = [
            ("SUBAGENT_STATE_ALIVE", false, .running), ("SUBAGENT_STATE_ALIVE", true, .completed),
            ("SUBAGENT_STATE_KILLED", false, .stopped), ("SUBAGENT_STATE_KILLED", true, .completed),
            ("SUBAGENT_STATE_FAILED", false, .failed), ("SUBAGENT_STATE_FAILED", true, .failed),
            ("SUBAGENT_STATE_ERROR", false, .failed), ("SUBAGENT_STATE_CANCELLED", true, .stopped),
            ("SUBAGENT_STATE_IDLE", false, .completed), ("SUBAGENT_STATE_IDLE", true, .completed), ("", false, .running)
        ]
        for (state, isAtRest, status) in read {
            XCTAssertEqual(Subagent.Status(state: state, isAtRest: isAtRest), status, state)
        }
        let subagents = [Subagent(conversationID: "one", role: "Reviewer", typeName: nil, status: .running,
                                  startedAt: nil, spawnStepIndex: nil)]
        for (isWorking, status) in [(true, SessionRailAgents.Agent.Status.running), (false, .idle)] {
            let agents = try XCTUnwrap(SessionRailAgents.make(harness: .antigravityCLI, entries: [], codexState: nil,
                                                              antigravitySubagents: subagents, isWorking: isWorking))
            XCTAssertEqual(agents.agents.map(\.status), [status])
            XCTAssertEqual(agents.activeCount, isWorking ? 1 : 0)
        }
    }

    @MainActor
    func testACardIsDrawnAgainForWhatItShowsAndNothingElse() {
        func redrawn(_ next: RailFeed.Reading) -> Set<SessionRailCardKind> {
            Set(SessionRailCardKind.allCases.filter { !RailCards.isSame($0, reading(), next) })
        }
        XCTAssertEqual(redrawn(reading()), [])
        XCTAssertEqual(redrawn(reading { $0.environment.branch = "main" }), [.environment])
        XCTAssertEqual(redrawn(reading { $0.environment.instructionSources.paths = ["AGENTS.md"] }), [.environment])
        XCTAssertEqual(redrawn(reading { $0.settings = .init(accountName: "Work") }), [.settings])
        XCTAssertEqual(redrawn(reading { $0.changes = .init(summary: GitChangeSummary(changedFiles: 2)) }), [.changes])
        XCTAssertEqual(redrawn(reading { $0.outputs = [.init(url: URL(filePath: "C:/work/a.md"), writtenAt: nil)] }), [.outputs])
        XCTAssertEqual(redrawn(reading(attached: false)), [.context, .agents, .backgroundTasks])
        XCTAssertEqual(redrawn(reading(stopping: ["agent"])), [.agents, .backgroundTasks])
        XCTAssertEqual(redrawn(reading(model: "large")), [.agents, .backgroundTasks])
        XCTAssertEqual(redrawn(reading(status: .completed)), [.context])
        XCTAssertEqual(redrawn(reading(editing: [task])), [.context, .agents])
        XCTAssertEqual(redrawn(reading(editing: [UUID()])), [.agents])
    }

    func testConnectorsToReconnectStandBehindTheOthers() {
        func row(_ name: String, _ state: ComposerConnectorList.Row.State,
                 _ source: ComposerConnectorList.Row.Source = .yardlet) -> ComposerConnectorList.Row {
            .init(id: name, name: name, state: state, toolCount: nil, source: source)
        }
        let list = ComposerConnectorList(rows: [
            row("a", .needsAuthentication), row("b", .connected), row("own", .connected, .session), row("c", .notConnected),
            row("d", .offInTask)
        ])
        XCTAssertEqual(list.yardletRows.map(\.name), ["b", "d", "a", "c"])
    }

    @MainActor
    func testConnectorsAreReadAgainOnlyWhileOneIsConnecting() async throws {
        func list(_ state: HarnessMCPServerStatus.State) throws -> ComposerConnectorList {
            try XCTUnwrap(ComposerConnectorList.make(
                ComposerConnectorsSlot(sessionServers: [HarnessMCPServerStatus(name: "sentry", state: state, toolCount: nil)],
                                       carriesYardletConnectors: false), connectors: []))
        }
        var reads = 0
        var pauses: [Duration] = []
        try await list(.pending).follow(refresh: { reads += 1 }, pause: { pauses.append($0) })
        XCTAssertEqual(reads, 3)
        XCTAssertEqual(pauses, [.seconds(1), .seconds(2)])
        reads = 0
        try await list(.pending).follow(refresh: { reads += 1 }, pause: { _ in throw CancellationError() })
        XCTAssertEqual(reads, 1)
        reads = 0
        try await list(.connected).follow(refresh: { reads += 1 }, pause: { pauses.append($0) })
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(pauses.count, 2)
    }

    func testASuggestedTasksLineLeavesItsDescriptionOut() {
        let place = TaskSuggestionStartPlace(label: "Starts in web", startsInWorktree: true, settings: "Opus · High")
        let whole = place.summary(tldr: "Mends the header")
        XCTAssertEqual(whole, place.line + " · Mends the header")
        XCTAssertFalse(place.line.contains("Mends"))
        XCTAssertTrue(place.line.hasSuffix("Opus · High"))
        XCTAssertTrue(TaskSuggestionStartPlace(startsInWorktree: false).line.isEmpty)
    }
}
