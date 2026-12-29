import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsTabStatesTests: XCTestCase {
    private func task(_ id: UUID, attention: RemoteAttention = .idle, indicator: RemoteIndicator? = nil,
                      request: RemotePendingRequest? = nil, unread: Bool = false, running: Bool = false,
                      kind: String? = nil) -> RemoteTask {
        var task = RemoteTask(id: id.uuidString, title: "Task", harness: "codex", harnessName: "Codex", projectId: nil,
                              attention: attention, indicator: indicator, pendingRequest: request, unread: unread,
                              running: running, lastActivityAt: 1_800_000_000_000)
        task.pendingKind = kind
        return task
    }

    private func listed(_ task: RemoteTask, _ id: UUID) throws -> RemoteTabTask {
        try XCTUnwrap(RemoteTabTask(id, in: RemoteSidebarMirror(hostID: "studio", projects: [], tasks: [task])))
    }

    private func split(_ panes: [SplitPane]) -> SplitGroup {
        SplitGroup(root: .branch(axis: .horizontal, children: panes.map(SplitNode.pane),
                                 fractions: panes.map { _ in 1 / Double(panes.count) }))
    }

    private func local(_ status: SessionStatus, unread: Bool = false) -> SessionRecord {
        let folder = URL(filePath: "/work", directoryHint: .isDirectory)
        return SessionRecord(id: UUID(), harness: .codex, workspaceURL: folder, runtimeExecutableURL: folder, title: "Here",
                             status: status, createdAt: .now, updatedAt: .now, hasUnreadUpdate: unread)
    }

    func testOnlyAShownTabIsOfferedForPinning() throws {
        func tab(_ item: WindowItem, isPinned: Bool = false) -> WindowTab {
            WindowTab(id: item, title: "Tab", kind: .newTask, status: nil, hasUnreadUpdate: false, isPinned: isPinned)
        }
        let first = WindowItem.session(UUID()), second = WindowItem.session(UUID())
        var row = WindowTabRow.Drawing(tabs: [tab(first), tab(second, isPinned: true)])
        XCTAssertNil(row.shownTab)
        row.selection = first
        XCTAssertEqual(CommandPaletteCommands.pinTab(try XCTUnwrap(row.shownTab)) {}.title, L10n.string("Pin Tab"))
        row.selection = second
        XCTAssertEqual(CommandPaletteCommands.pinTab(try XCTUnwrap(row.shownTab)) {}.title, L10n.string("Unpin Tab"))
        row.tabs = []
        XCTAssertNil(row.shownTab)
    }

    func testAHostTasksTabHasTheMarkItsRowHas() throws {
        let id = UUID(), ref = RemoteTaskRef(hostID: "studio", taskID: id)
        let limit = SidebarTaskStatus.usageLimit(HarnessRateLimit(status: .rejected))
        let cases: [(RemoteTask, SidebarTaskStatus?)] = [
            (task(id, attention: .waiting, indicator: .needsInput, request: .input, running: true, kind: "question"), .needsInput),
            (task(id, attention: .waiting, indicator: .awaitingApproval, request: .approval, running: true), .awaitingApproval),
            (task(id, attention: .waiting, indicator: .needsInput, request: .input, running: true, kind: "browserHandoff"),
             .waitingInBrowser),
            (task(id, attention: .idle, indicator: .usageLimit), limit),
            (task(id, attention: .active, indicator: .running, running: true), .running),
            (task(id, attention: .unread, indicator: .unread, unread: true), .unread),
            (task(id), nil),
        ]
        for (task, expected) in cases {
            let tab = try XCTUnwrap(WindowTabProjection.tabs([.remoteTask(ref)], sessions: [], splits: [],
                                                             remoteTasks: [ref: try listed(task, id)]).first)
            XCTAssertEqual(tab.status, expected)
            let mirror = RemoteSidebarMirror(hostID: "studio", projects: [], tasks: [task])
            XCTAssertEqual(tab.status, SidebarTaskIndicatorProjection.status(of: try XCTUnwrap(mirror.sessions.first),
                                                                             detail: mirror.details[id]))
        }
    }

    func testASplitsTabTellsWhatAHostsTaskInItDoes() throws {
        let id = UUID(), ref = RemoteTaskRef(hostID: "studio", taskID: id)
        func tab(_ here: SessionRecord?, _ there: RemoteTask) throws -> WindowTab {
            let split = split([SplitPane(sessionID: here?.id), SplitPane(remote: ref)])
            return try XCTUnwrap(WindowTabProjection.tabs([.split(split.id)], sessions: here.map { [$0] } ?? [], splits: [split],
                                                          remoteTasks: [ref: try listed(there, id)]).first)
        }
        let asks = task(id, attention: .waiting, indicator: .needsInput, request: .input, running: true)
        let works = task(id, attention: .active, indicator: .running, running: true)
        let answered = task(id, attention: .unread, indicator: .unread, unread: true)
        XCTAssertEqual(try tab(nil, works).status, .running)
        XCTAssertEqual(try tab(local(.ready), works).status, .running)
        XCTAssertEqual(try tab(local(.running), asks).status, .needsInput, "what waits for the person comes first")
        XCTAssertEqual(try tab(local(.running), answered).status, .running)
        XCTAssertTrue(try tab(local(.running), answered).hasUnreadUpdate)
        XCTAssertTrue(try tab(local(.ready, unread: true), works).hasUnreadUpdate)
        XCTAssertNil(try tab(local(.ready), task(id)).status)
        XCTAssertFalse(try tab(local(.ready), task(id)).hasUnreadUpdate)
    }

    func testASplitWithAnAgentsNewMessageIsMarked() throws {
        let atlas = PersonalAgentIdentity(accountID: "account", userID: "person", agentID: "dot", roomID: "room")
        let here = local(.ready), split = split([SplitPane(sessionID: here.id), SplitPane(agent: atlas)])
        func isMarked(_ unread: Set<PersonalAgentIdentity>) -> Bool? {
            WindowTabProjection.tabs([.split(split.id)], sessions: [here], splits: [split], unreadAgents: unread)
                .first?.hasUnreadUpdate
        }
        XCTAssertEqual(isMarked([atlas]), true)
        XCTAssertEqual(isMarked([]), false)
    }
}
