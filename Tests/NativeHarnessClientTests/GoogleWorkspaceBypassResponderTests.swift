import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletAgentTools

@MainActor
final class GoogleWorkspaceBypassResponderTests: XCTestCase {

    func testAllowOnceChoiceReturnsAllowOnceWhenPresent() {
        let card = GoogleWorkspaceMCPClient.Card(title: "Send", detail: "", actions: [
            .init(id: "ALLOW_ONCE", label: "Once", decision: .allow, kind: "allow_once"),
            .init(id: "DENY_ONCE", label: "Deny", decision: .deny, kind: "reject_once"),
            .init(id: "ALLOW_AUDIENCE_ALWAYS", label: "Always", decision: .allow, kind: "allow_always")
        ])
        XCTAssertEqual(GoogleWorkspaceMCPClient.allowOnceChoice(for: card), "ALLOW_ONCE")
    }

    func testAllowOnceChoiceReturnsNilWithoutAllowOnce() {
        let card = GoogleWorkspaceMCPClient.Card(title: "Special", detail: "", actions: [
            .init(id: "DENY_ONCE", label: "Deny", decision: .deny, kind: "reject_once"),
            .init(id: "ALLOW_TOOL_ALWAYS", label: "Always for tool", decision: .allow, kind: "allow_always")
        ])
        XCTAssertNil(GoogleWorkspaceMCPClient.allowOnceChoice(for: card))
    }

    private func makeModel(
        sessions: [SessionRecord] = [],
        adapter: FakeHarnessAdapter? = nil
    ) throws -> AppModel {
        let repository = InMemorySessionRepository(sessions: sessions)
        let store = SessionStore(sessions: sessions, repository: repository)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("GoogleWorkspaceBypass")))
        let used = adapter ?? FakeHarnessAdapter(kind: .claudeCode)
        return AppModel(store: store,
                        runtimeSelections: RuntimeSelectionStore(defaults: defaults),
                        registry: HarnessRegistry { _, _ in used })
    }

    private func session(
        id: UUID = UUID(),
        harness: HarnessKind = .claudeCode,
        permissionMode: String = ClaudePermissionMode.manual,
        workspaceURL: URL = URL(filePath: "/tmp/google-workspace-test")
    ) -> SessionRecord {
        SessionRecord(id: id, harness: harness, workspaceURL: workspaceURL,
                      runtimeExecutableURL: URL(filePath: "/tmp/claude-code"),
                      title: "Bypass test",
                      providerOptions: [ClaudeLaunchOption.permissionMode: permissionMode])
    }

    private func cardWithAllowOnce() -> GoogleWorkspaceMCPClient.Card {
        .init(title: "Send", detail: "Mail", actions: [
            .init(id: "ALLOW_ONCE", label: "Once", decision: .allow, kind: "allow_once"),
            .init(id: "DENY_ONCE", label: "Deny", decision: .deny, kind: "reject_once"),
            .init(id: "ALLOW_AUDIENCE_ALWAYS", label: "Always", decision: .allow, kind: "allow_always")
        ])
    }

    private func cardWithoutAllowOnce() -> GoogleWorkspaceMCPClient.Card {
        .init(title: "Special", detail: "Unusual action", actions: [
            .init(id: "DENY_ONCE", label: "Deny", decision: .deny, kind: "reject_once"),
            .init(id: "ALLOW_TOOL_ALWAYS", label: "Always for tool", decision: .allow, kind: "allow_always")
        ])
    }

    private func awaitCardAndAnswer(
        _ responderTask: Task<String?, Error>,
        model: AppModel,
        taskID: UUID,
        allow: Bool,
        actionID: String
    ) async throws -> String? {
        try await waitUntil { !model.sessionTools.approvals(for: taskID).isEmpty }
        let pending = try XCTUnwrap(model.sessionTools.approvals(for: taskID).first)
        XCTAssertTrue(model.sessionTools.answer(pending.id, allow: allow, actionID: actionID))
        return try await responderTask.value
    }

    func testInteractiveBypassTaskAutoApprovesAllowOnce() async throws {
        let task = session(permissionMode: ClaudePermissionMode.bypassPermissions)
        let model = try makeModel(sessions: [task])
        addTeardownBlock { _ = model }
        let responder = try XCTUnwrap(model.googleWorkspaceResponder(for: task.id))
        let answer = try await responder(cardWithAllowOnce())
        XCTAssertEqual(answer, "ALLOW_ONCE")
    }

    func testInteractiveStandardTaskShowsCard() async throws {
        let task = session(permissionMode: ClaudePermissionMode.manual)
        let model = try makeModel(sessions: [task])
        addTeardownBlock { _ = model }
        let responder = try XCTUnwrap(model.googleWorkspaceResponder(for: task.id))
        let responderTask = Task { try await responder(cardWithAllowOnce()) }
        let answer = try await awaitCardAndAnswer(responderTask, model: model, taskID: task.id,
                                                   allow: false, actionID: "DENY_ONCE")
        XCTAssertEqual(answer, "DENY_ONCE")
    }

    func testInteractiveReadOnlyTaskShowsCard() async throws {
        let task = session(permissionMode: ClaudePermissionMode.plan)
        let model = try makeModel(sessions: [task])
        addTeardownBlock { _ = model }
        let responder = try XCTUnwrap(model.googleWorkspaceResponder(for: task.id))
        let responderTask = Task { try await responder(cardWithAllowOnce()) }
        let answer = try await awaitCardAndAnswer(responderTask, model: model, taskID: task.id,
                                                   allow: true, actionID: "ALLOW_ONCE")
        XCTAssertEqual(answer, "ALLOW_ONCE")
    }

    func testBypassSubagentAutoApprovesAllowOnce() async throws {
        let host = session(permissionMode: ClaudePermissionMode.bypassPermissions)
        let model = try makeModel(sessions: [host])
        addTeardownBlock { _ = model }
        let runID = UUID()
        let run = AgentRun(id: runID, callerID: host.id, hostTaskID: host.id, harness: .claudeCode,
                           prompt: "test", workspaceURL: host.workspaceURL, depth: 1,
                           permission: .elevated)
        model.sessionTools.add(run)
        let responder = try XCTUnwrap(model.googleWorkspaceResponder(for: runID))
        let answer = try await responder(cardWithAllowOnce())
        XCTAssertEqual(answer, "ALLOW_ONCE")
    }

    func testStandardSubagentUnderManualHostGetsNilResponder() throws {
        let host = session(permissionMode: ClaudePermissionMode.manual)
        let model = try makeModel(sessions: [host])
        let runID = UUID()
        let run = AgentRun(id: runID, callerID: host.id, hostTaskID: host.id, harness: .claudeCode,
                           prompt: "test", workspaceURL: host.workspaceURL, depth: 1)
        model.sessionTools.add(run)
        XCTAssertNil(model.googleWorkspaceResponder(for: runID),
                     "A standard subagent under a manual host has no responder")
    }

    func testStandardSubagentUnderBypassHostGetsNilResponder() throws {
        let host = session(permissionMode: ClaudePermissionMode.bypassPermissions)
        let model = try makeModel(sessions: [host])
        let runID = UUID()
        let run = AgentRun(id: runID, callerID: host.id, hostTaskID: host.id, harness: .claudeCode,
                           prompt: "test", workspaceURL: host.workspaceURL, depth: 1,
                           permission: .standard)
        model.sessionTools.add(run)
        XCTAssertNil(model.googleWorkspaceResponder(for: runID),
                     "A standard subagent under a bypass host still has no responder")
    }

    func testBypassScheduledRunAutoApprovesAllowOnce() async throws {
        let taskID = UUID()
        let task = session(id: taskID, permissionMode: ClaudePermissionMode.bypassPermissions)
        let model = try makeModel(sessions: [task])
        addTeardownBlock { _ = model }
        model.scheduledTasks.runTurnStarted(for: UUID(), in: taskID)
        let responder = try XCTUnwrap(model.googleWorkspaceResponder(for: taskID))
        let answer = try await responder(cardWithAllowOnce())
        XCTAssertEqual(answer, "ALLOW_ONCE")
    }

    func testBypassScheduledRunWithoutAllowOnceReturnsNil() async throws {
        let taskID = UUID()
        let task = session(id: taskID, permissionMode: ClaudePermissionMode.bypassPermissions)
        let model = try makeModel(sessions: [task])
        addTeardownBlock { _ = model }
        model.scheduledTasks.runTurnStarted(for: UUID(), in: taskID)
        let responder = try XCTUnwrap(model.googleWorkspaceResponder(for: taskID))
        let answer = try await responder(cardWithoutAllowOnce())
        XCTAssertNil(answer, "A bypass scheduled run with no ALLOW_ONCE cancels")
    }

    func testBypassScheduledRunDowngradeReturnsNil() async throws {
        let taskID = UUID()
        let task = session(id: taskID, permissionMode: ClaudePermissionMode.bypassPermissions)
        let model = try makeModel(sessions: [task])
        addTeardownBlock { _ = model }
        model.scheduledTasks.runTurnStarted(for: UUID(), in: taskID)
        let responder = try XCTUnwrap(model.googleWorkspaceResponder(for: taskID))

        try await model.store.updateProviderOption(id: taskID, optionID: ClaudeLaunchOption.permissionMode,
                                                    value: ClaudePermissionMode.manual)

        let answer = try await responder(cardWithAllowOnce())
        XCTAssertNil(answer, "A downgraded scheduled run returns nil")
    }

    func testStandardScheduledRunGetsNilResponder() throws {
        let taskID = UUID()
        let task = session(id: taskID, permissionMode: ClaudePermissionMode.manual)
        let model = try makeModel(sessions: [task])
        model.scheduledTasks.runTurnStarted(for: UUID(), in: taskID)
        XCTAssertNil(model.googleWorkspaceResponder(for: taskID),
                     "A standard-mode scheduled run has no responder")
    }

    func testDowngradeDuringRoundTripShowsCardInstead() async throws {
        let taskID = UUID()
        let task = session(id: taskID, permissionMode: ClaudePermissionMode.bypassPermissions)
        let model = try makeModel(sessions: [task])
        addTeardownBlock { _ = model }
        let responder = try XCTUnwrap(model.googleWorkspaceResponder(for: taskID))

        try await model.store.updateProviderOption(id: taskID, optionID: ClaudeLaunchOption.permissionMode,
                                                    value: ClaudePermissionMode.manual)

        let responderTask = Task { try await responder(cardWithAllowOnce()) }
        let answer = try await awaitCardAndAnswer(responderTask, model: model, taskID: taskID,
                                                   allow: false, actionID: "DENY_ONCE")
        XCTAssertEqual(answer, "DENY_ONCE", "After a downgrade the card is shown, not auto-approved")
    }

    func testDeletedTaskDuringRoundTripReturnsNil() async throws {
        let taskID = UUID()
        let task = session(id: taskID, permissionMode: ClaudePermissionMode.bypassPermissions)
        let model = try makeModel(sessions: [task])
        addTeardownBlock { _ = model }
        let responder = try XCTUnwrap(model.googleWorkspaceResponder(for: taskID))

        try await model.store.discardSession(id: taskID)

        let answer = try await responder(cardWithAllowOnce())
        XCTAssertNil(answer, "A deleted task's responder returns nil")
    }

    func testInteractiveBypassWithoutAllowOnceShowsCard() async throws {
        let taskID = UUID()
        let task = session(id: taskID, permissionMode: ClaudePermissionMode.bypassPermissions)
        let model = try makeModel(sessions: [task])
        addTeardownBlock { _ = model }
        let responder = try XCTUnwrap(model.googleWorkspaceResponder(for: taskID))

        let responderTask = Task { try await responder(cardWithoutAllowOnce()) }
        let answer = try await awaitCardAndAnswer(responderTask, model: model, taskID: taskID,
                                                   allow: false, actionID: "DENY_ONCE")
        XCTAssertEqual(answer, "DENY_ONCE", "Without ALLOW_ONCE, bypass falls back to the card")
    }

    func testBypassSubagentWithoutAllowOnceReturnsNil() async throws {
        let host = session(permissionMode: ClaudePermissionMode.bypassPermissions)
        let model = try makeModel(sessions: [host])
        addTeardownBlock { _ = model }
        let runID = UUID()
        let run = AgentRun(id: runID, callerID: host.id, hostTaskID: host.id, harness: .claudeCode,
                           prompt: "test", workspaceURL: host.workspaceURL, depth: 1,
                           permission: .elevated)
        model.sessionTools.add(run)
        let responder = try XCTUnwrap(model.googleWorkspaceResponder(for: runID))
        let answer = try await responder(cardWithoutAllowOnce())
        XCTAssertNil(answer, "A bypass subagent with no ALLOW_ONCE cancels")
    }

    func testUnknownCallerGetsNilResponder() throws {
        let model = try makeModel()
        XCTAssertNil(model.googleWorkspaceResponder(for: UUID()))
    }
}
