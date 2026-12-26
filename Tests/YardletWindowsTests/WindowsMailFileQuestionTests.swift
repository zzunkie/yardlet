import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletAgentTools

@MainActor
private final class Answers: AgentToolApprovalHandling {
    let policy: AgentToolCallerPolicy
    var allows = true
    var asked: [(title: String, detail: String)] = []

    init(_ policy: AgentToolCallerPolicy) { self.policy = policy }

    func agentToolPolicy(callerID: UUID) -> AgentToolCallerPolicy? { policy }
    func askPerson(title: String, detail: String, callerID: UUID) async -> Bool {
        asked.append((title, detail))
        return allows
    }
    func askPerson(title: String, detail: String, actions: [PermissionRequestAction], callerID: UUID) async -> String? { nil }
    func askPersonOutsideCall(title: String, detail: String, callerID: UUID) async -> Bool { false }
    func taskListens(on port: Int, callerID: UUID) async -> Bool { false }
    func callDeadline(callerID: UUID) -> ContinuousClock.Instant? { nil }
}

@MainActor
private final class MailTools: ConnectorToolProviding {
    var calls = 0
    var offersTools: Bool { true }

    func connectorTools(for context: ConnectorToolContext) async -> [ToolJSON] { [] }
    func callConnectorTool(named name: String, arguments: ToolJSON, for context: ConnectorToolContext) async -> AgentToolResult? {
        calls += 1
        return .text("{}")
    }
    func googleWorkspaceToolNames(for context: ConnectorToolContext) -> [String] { ["gmail_create_draft"] }
    func connectorToolFacts(named name: String, for context: ConnectorToolContext) -> ConnectorToolFacts? {
        ConnectorToolFacts(service: "Gmail", title: "Create draft", readOnly: false, usesGoogleWorkspaceMCP: true)
    }
}

@MainActor
final class WindowsMailFileQuestionTests: XCTestCase {
    func testAMailWithAFileFromOutsideTheTaskAsksFirstAndNamesIt() async throws {
        let place = FileManager.default.temporaryDirectory.appending(path: "yardlet-files-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: place) }
        let work = place.appending(path: "work"), elsewhere = place.appending(path: "elsewhere")
        for folder in [work, elsewhere] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let mine = work.appending(path: "report.txt"), other = elsewhere.appending(path: "notes.txt")
        for file in [mine, other] { try Data("abc".utf8).write(to: file) }

        let helper = place.appending(path: "\(AgentToolEnvironment.executableName).exe")
        try Data().write(to: helper)
        let session = UUID()
        let answers = Answers(AgentToolCallerPolicy(hostTaskID: session, readOnly: false, asksPerson: true,
                                                    harnessAsksBeforeDirectCalls: true))
        let tools = MailTools()
        let broker = AgentToolBroker(
            environment: .init(executableURL: helper, endpoint: "none", privateDirectory: place,
                               isEnabled: { false }),
            tools: BrowserAgentTools(usesMacEditingCommands: false, tabs: BrowserAgentTabs { nil }))
        broker.connectors = tools
        broker.approvals = answers
        let launch = try XCTUnwrap(broker.agentToolServer(for: session, workspaceRoots: [work],
                                                          connectorScope: ConnectorTaskScope(harness: .claudeCode)))
        let token = try XCTUnwrap(launch.environment[AgentToolEnvironment.token])
        func draft(_ paths: [URL]) async -> AgentToolResult {
            await broker.handle(AgentToolCall(token: token, session: session.uuidString, tool: "gmail_create_draft",
                                              arguments: .object(["attachments": .array(paths.map {
                                                  .object(["path": .string($0.nativePath)])
                                              })])))
        }

        _ = await draft([mine])
        XCTAssertEqual(tools.calls, 1)
        XCTAssertTrue(answers.asked.isEmpty)

        _ = await draft([mine, other])
        XCTAssertEqual(tools.calls, 2)
        XCTAssertEqual(answers.asked.map(\.title), [L10n.format("Allow this task to use %@ in %@?", "Create draft", "Gmail")])
        let detail = try XCTUnwrap(answers.asked.first?.detail)
        XCTAssertTrue(detail.contains("notes.txt"))
        XCTAssertTrue(detail.contains("elsewhere"))
        XCTAssertFalse(detail.contains("report.txt"))

        answers.allows = false
        let refused = await draft([other])
        XCTAssertTrue(refused.isError)
        XCTAssertEqual(tools.calls, 2)
    }
}
