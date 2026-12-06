import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletAgentTools

/// `AppModel.googleWorkspaceResponder(for:)`: a task that runs without asking answers Google's
/// approval cards with Allow once; a task that asks the person shows the card; a scheduled run or
/// subagent that asks has no responder. When the card lacks Allow once, an interactive bypass task
/// falls back to the card; a scheduled run or subagent cancels.
@MainActor
final class GoogleWorkspaceBypassResponderTests: XCTestCase {

    // MARK: - allowOnceChoice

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

    // MARK: - AppModel.googleWorkspaceResponder matrix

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

    // MARK: Interactive bypass

    func testInteractiveBypassTaskAutoApprovesAllowOnce() async throws {
        let task = session(permissionMode: ClaudePermissionMode.bypassPermissions)
        let model = try makeModel(sessions: [task])
        let responder = try XCTUnwrap(model.googleWorkspaceResponder(for: task.id))
        let answer = try await responder(cardWithAllowOnce())
        XCTAssertEqual(answer, "ALLOW_ONCE")
    }

    func testInteractiveBypassTaskIgnoresAlwaysOptionsOnCard() async throws {
        let task = session(permissionMode: ClaudePermissionMode.bypassPermissions)
        let model = try makeModel(sessions: [task])
        let responder = try XCTUnwrap(model.googleWorkspaceResponder(for: task.id))
        let answer = try await responder(cardWithAllowOnce())
        XCTAssertEqual(answer, "ALLOW_ONCE", "Must pick ALLOW_ONCE, not ALLOW_AUDIENCE_ALWAYS")
    }

    // MARK: Interactive standard (asks person)

    func testInteractiveStandardTaskGetsAResponder() throws {
        let task = session(permissionMode: ClaudePermissionMode.manual)
        let model = try makeModel(sessions: [task])
        XCTAssertNotNil(model.googleWorkspaceResponder(for: task.id),
                        "An interactive standard task shows the card to the person")
    }

    func testInteractiveReadOnlyTaskGetsAResponder() throws {
        let task = session(permissionMode: ClaudePermissionMode.plan)
        let model = try makeModel(sessions: [task])
        XCTAssertNotNil(model.googleWorkspaceResponder(for: task.id),
                        "A Plan-mode interactive task can still show the card")
    }

    // MARK: Subagent bypass

    func testBypassSubagentGetsAutoApproveResponder() async throws {
        let host = session(permissionMode: ClaudePermissionMode.bypassPermissions)
        let model = try makeModel(sessions: [host])
        let runID = UUID()
        let run = AgentRun(id: runID, callerID: host.id, hostTaskID: host.id, harness: .claudeCode,
                           prompt: "test", workspaceURL: host.workspaceURL, depth: 1,
                           permission: .elevated)
        model.sessionTools.add(run)
        let responder = try XCTUnwrap(model.googleWorkspaceResponder(for: runID))
        let answer = try await responder(cardWithAllowOnce())
        XCTAssertEqual(answer, "ALLOW_ONCE")
    }

    // MARK: Subagent standard

    func testStandardSubagentGetsNilResponder() throws {
        let host = session(permissionMode: ClaudePermissionMode.manual)
        let model = try makeModel(sessions: [host])
        let runID = UUID()
        let run = AgentRun(id: runID, callerID: host.id, hostTaskID: host.id, harness: .claudeCode,
                           prompt: "test", workspaceURL: host.workspaceURL, depth: 1)
        model.sessionTools.add(run)
        XCTAssertNil(model.googleWorkspaceResponder(for: runID),
                     "A standard-mode subagent has no interactive responder")
    }

    // MARK: Permission downgrade during HTTP round trip (TOCTOU)

    func testDowngradeDuringRoundTripDoesNotAutoApprove() async throws {
        let taskID = UUID()
        let task = session(id: taskID, permissionMode: ClaudePermissionMode.bypassPermissions)
        let model = try makeModel(sessions: [task])
        let responder = try XCTUnwrap(model.googleWorkspaceResponder(for: taskID))

        // Downgrade permission to standard while the card is "in flight".
        try await model.store.updateProviderOption(id: taskID, optionID: ClaudeLaunchOption.permissionMode,
                                                    value: ClaudePermissionMode.manual)

        // The responder rechecks permissions and falls through to the interactive card path.
        // Cancel the task to exit the card wait; a CancellationError proves it did not auto-approve.
        let responderTask = Task { try await responder(cardWithAllowOnce()) }
        try await Task.sleep(for: .milliseconds(50))
        responderTask.cancel()
        do {
            let answer = try await responderTask.value
            XCTAssertNotEqual(answer, "ALLOW_ONCE", "After a downgrade the auto-approve must not fire")
        } catch is CancellationError {
            // Expected: the card path was entered and we cancelled it.
        }
    }

    func testDeletedTaskDuringRoundTripReturnsNil() async throws {
        let taskID = UUID()
        let task = session(id: taskID, permissionMode: ClaudePermissionMode.bypassPermissions)
        let model = try makeModel(sessions: [task])
        let responder = try XCTUnwrap(model.googleWorkspaceResponder(for: taskID))

        // Remove the task.
        try await model.store.discardSession(id: taskID)

        let answer = try await responder(cardWithAllowOnce())
        XCTAssertNil(answer, "A deleted task's responder returns nil")
    }

    // MARK: Interactive bypass fallback when ALLOW_ONCE is missing

    func testInteractiveBypassWithoutAllowOnceEntersCardPath() async throws {
        let taskID = UUID()
        let task = session(id: taskID, permissionMode: ClaudePermissionMode.bypassPermissions)
        let model = try makeModel(sessions: [task])
        let responder = try XCTUnwrap(model.googleWorkspaceResponder(for: taskID))

        // Without ALLOW_ONCE, an interactive bypass task falls back to the card.
        // Cancel to exit the card wait; a CancellationError proves it entered the card path.
        let responderTask = Task { try await responder(cardWithoutAllowOnce()) }
        try await Task.sleep(for: .milliseconds(50))
        responderTask.cancel()
        do {
            let answer = try await responderTask.value
            XCTAssertNil(answer, "Without ALLOW_ONCE, bypass must not auto-approve")
        } catch is CancellationError {
            // Expected: entered the card path and we cancelled.
        }
    }

    func testBypassSubagentWithoutAllowOnceReturnsNil() async throws {
        let host = session(permissionMode: ClaudePermissionMode.bypassPermissions)
        let model = try makeModel(sessions: [host])
        let runID = UUID()
        let run = AgentRun(id: runID, callerID: host.id, hostTaskID: host.id, harness: .claudeCode,
                           prompt: "test", workspaceURL: host.workspaceURL, depth: 1,
                           permission: .elevated)
        model.sessionTools.add(run)
        let responder = try XCTUnwrap(model.googleWorkspaceResponder(for: runID))
        let answer = try await responder(cardWithoutAllowOnce())
        XCTAssertNil(answer, "A bypass subagent with no ALLOW_ONCE cancels")
    }

    // MARK: Unknown caller

    func testUnknownCallerGetsNilResponder() throws {
        let model = try makeModel()
        XCTAssertNil(model.googleWorkspaceResponder(for: UUID()))
    }
}
