import Foundation
@testable import NativeHarnessClient
import XCTest
import YardletRemote

final class RemoteAlertRoutingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let left = UUID(), right = UUID()

    private func desk(idle: Double, away: Bool = false) -> RemoteDeskPresence {
        RemoteDeskPresence(idleSeconds: idle, isAway: away, at: now)
    }

    func testEachRowOfTheTableRingsItsDevices() {
        let active = RemoteAlertPlan.choose(desks: [.connection(left): desk(idle: 5), .connection(right): desk(idle: 60),
                                                    .host: desk(idle: 10, away: true)], phoneInUse: false, hasPhone: true, at: now)
        XCTAssertEqual(active, RemoteAlertPlan(desks: [.connection(left)]), "only the computer with the latest input")
        let uncertain = RemoteAlertPlan.choose(desks: [.connection(left): desk(idle: 300), .connection(right): desk(idle: 200),
                                                       .host: desk(idle: 100, away: true)], phoneInUse: false, hasPhone: true, at: now)
        XCTAssertEqual(uncertain, RemoteAlertPlan(desks: [.connection(right)], phones: true))
        let away = RemoteAlertPlan.choose(desks: [.connection(left): desk(idle: 1, away: true), .connection(right): desk(idle: 2, away: true),
                                                  .host: desk(idle: 3, away: true)], phoneInUse: false, hasPhone: true, at: now)
        XCTAssertEqual(away, RemoteAlertPlan(phones: true))
    }

    func testTheComputerTouchedLastRings() {
        var desks: [RemoteAlertDesk: RemoteDeskPresence] = [.connection(left): desk(idle: 3), .connection(right): desk(idle: 40)]
        XCTAssertEqual(RemoteAlertPlan.choose(desks: desks, phoneInUse: false, hasPhone: true, at: now).desks, [.connection(left)])
        desks[.connection(right)] = desk(idle: 1)
        XCTAssertEqual(RemoteAlertPlan.choose(desks: desks, phoneInUse: false, hasPhone: true, at: now).desks, [.connection(right)])
        let later = now.addingTimeInterval(119)
        XCTAssertEqual(RemoteAlertPlan.choose(desks: desks, phoneInUse: false, hasPhone: true, at: later).desks, [.connection(right)])
        let idle = RemoteAlertPlan.choose(desks: desks, phoneInUse: false, hasPhone: true, at: now.addingTimeInterval(121))
        XCTAssertEqual(idle, RemoteAlertPlan(desks: [.connection(right)], phones: true), "two minutes without input is uncertain")
    }

    func testAPhoneInUseAndAMissingPhoneAndAHostWithoutAScreen() {
        let idle: [RemoteAlertDesk: RemoteDeskPresence] = [.connection(left): desk(idle: 300), .host: desk(idle: 600)]
        XCTAssertEqual(RemoteAlertPlan.choose(desks: idle, phoneInUse: true, hasPhone: true, at: now), RemoteAlertPlan(phones: true))
        XCTAssertEqual(RemoteAlertPlan.choose(desks: [.connection(left): desk(idle: 1)], phoneInUse: true, hasPhone: true, at: now),
                       RemoteAlertPlan(desks: [.connection(left)]), "a computer in use still wins")
        XCTAssertEqual(RemoteAlertPlan.choose(desks: idle, phoneInUse: false, hasPhone: false, at: now),
                       RemoteAlertPlan(desks: [.connection(left)]))
        let locked: [RemoteAlertDesk: RemoteDeskPresence] = [.connection(left): desk(idle: 900, away: true), .host: desk(idle: 30, away: true)]
        XCTAssertEqual(RemoteAlertPlan.choose(desks: locked, phoneInUse: false, hasPhone: false, at: now), RemoteAlertPlan(desks: [.host]))
        XCTAssertEqual(RemoteAlertPlan.choose(desks: [:], phoneInUse: false, hasPhone: true, at: now), RemoteAlertPlan(phones: true),
                       "a host without a screen has no presence and never counts")
    }

    func testAnAgentsComputerUseIsNotThePersonsInput() throws {
        let ledger = AgentInputLedger()
        let start = now
        XCTAssertEqual(ledger.personIdle(systemIdle: 0, at: start), 0)
        ledger.began("task/click", at: start.addingTimeInterval(10))
        XCTAssertEqual(ledger.personIdle(systemIdle: 0, at: start.addingTimeInterval(11)), 11, accuracy: 0.001)
        ledger.ended("task/click", at: start.addingTimeInterval(20))
        XCTAssertEqual(ledger.personIdle(systemIdle: 180, at: start.addingTimeInterval(200)), 200, accuracy: 0.001)
        XCTAssertEqual(ledger.personIdle(systemIdle: 1, at: start.addingTimeInterval(300)), 1, "the person's own input counts again")

        let untouched = AgentInputLedger()
        untouched.began("task/type", at: start)
        let presence = DeskPresence(agentInput: untouched)
        presence.install(idle: { 0 }, away: { false })
        let reading = try XCTUnwrap(presence.read(at: start.addingTimeInterval(5)))
        XCTAssertEqual(reading.state(at: start.addingTimeInterval(5)), .uncertain)
        let plan = RemoteAlertPlan.choose(desks: [.host: reading], phoneInUse: false, hasPhone: true, at: start.addingTimeInterval(5))
        XCTAssertTrue(plan.phones, "the phone still rings while an agent drives the screen")
        XCTAssertTrue(ComputerUseInput.acts(kind: "mcp", title: "computer-use.left_click"))
        XCTAssertTrue(ComputerUseInput.acts(kind: "tool", title: "computer"))
        XCTAssertTrue(ComputerUseInput.acts(kind: "computer", title: "computer"))
        XCTAssertTrue(ComputerUseInput.acts(kind: "mcpToolCall", title: "computer-use · left_click"))
        XCTAssertTrue(ComputerUseInput.acts(kind: "dynamicToolCall", title: "computer_use · type"))
        XCTAssertTrue(ComputerUseInput.acts(kind: "other", title: "Run mcp_computer-use_left_click"))
        XCTAssertFalse(ComputerUseInput.acts(kind: "command", title: "swift build"))
        XCTAssertFalse(ComputerUseInput.acts(kind: "read", title: "Read ComputerUseAgentTools.swift"))
        XCTAssertFalse(ComputerUseInput.acts(kind: "execute", title: "swift test --filter ComputerUse"))
        XCTAssertFalse(ComputerUseInput.acts(kind: "other", title: "Read ComputerUseAgentTools.swift"))
        XCTAssertFalse(ComputerUseInput.acts(kind: "other", title: "Run ComputerUseAgentTools.swift"))

        let leaked = AgentInputLedger()
        leaked.began("task/stuck", at: start)
        XCTAssertEqual(leaked.personIdle(systemIdle: 1, at: start.addingTimeInterval(AgentInputLedger.longestAction + 5)), 1,
                       "stale open spans are pruned after longestAction")
    }

    func testANewClientTellsAnOlderHostOnlyWhetherItIsInUse() {
        let desk = RemoteDeskPresence(idleSeconds: 4, isAway: false, at: now)
        let older = RemotePresenceTelling(takesStates: false, isPresent: true, desk: desk, shownTaskID: "A")
        XCTAssertEqual(older.request(after: nil, nil, at: now), .presence(active: true))
        XCTAssertNil(older.request(after: true, nil, at: now))
        let newer = RemotePresenceTelling(takesStates: true, isPresent: false, desk: desk, shownTaskID: "A")
        XCTAssertEqual(newer.request(after: nil, nil, at: now),
                       .presence(active: false, state: .active, idleSeconds: 4, shownTaskID: "A"))
        let told = newer.desk(at: now)
        XCTAssertNil(newer.request(after: false, told, at: now.addingTimeInterval(10)), "input is read again, but told only when it moves")
        let moved = RemotePresenceTelling(takesStates: true, isPresent: false,
                                          desk: RemoteDeskPresence(idleSeconds: 0, isAway: false, at: now.addingTimeInterval(20)),
                                          shownTaskID: "A")
        XCTAssertNotNil(moved.request(after: false, told, at: now.addingTimeInterval(20)))
        let locked = RemotePresenceTelling(takesStates: true, isPresent: false,
                                           desk: RemoteDeskPresence(idleSeconds: 4, isAway: true, at: now), shownTaskID: "A")
        XCTAssertEqual(locked.request(after: false, told, at: now),
                       .presence(active: false, state: .away, idleSeconds: 4, shownTaskID: nil),
                       "a lock is told at once and drops shownTaskID")
        let idle = RemotePresenceTelling(takesStates: true, isPresent: false,
                                         desk: RemoteDeskPresence(idleSeconds: 200, isAway: false, at: now), shownTaskID: "A")
        XCTAssertEqual(idle.desk(at: now)?.shownTaskID, nil, "an uncertain desk does not report a task as seen")
    }

    @MainActor
    func testInlineRemoteTaskIsReportedInPresenceAndHostWithdrawsHandoffAndDock() throws {
        let host = RemoteSavedHost(name: "Studio", hostKey: Data(repeating: 1, count: 32), direct: [])
        let model = RemoteHostModel(host: host, clientKey: .generate(),
                                    hello: RemoteHandshakeHello(name: "Laptop", platform: "macos"), store: nil)
        let viewer = UUID()
        model.setPresence(true, front: true, for: viewer, followsSelection: false)
        model.showTask("inline-task", in: viewer)
        XCTAssertEqual(model.shownTaskIDForPresence, "inline-task")
        model.hideTasks(in: viewer)
        XCTAssertNil(model.shownTaskIDForPresence)

        final class SpyCenter: SystemNotificationCenter {
            var removed: [String] = []
            func authorization() async -> SystemNotificationAuthorization { .authorized }
            func requestAuthorization() async -> Bool { true }
            func post(title: String, body: String, identifier: String) async {}
            func post(_ notification: SystemNotification) async {}
            func removeNotifications(identifiers: [String]) { removed.append(contentsOf: identifiers) }
            func allowsBadges() async -> Bool { false }
            func deliveredIdentifiers() async -> [String] { [] }
        }
        final class SpyAttention: ApplicationAttention {
            var isActive = false
            var attentions = 0
            func setDockBadge(_ label: String?) {}
            func requestAttention() { attentions += 1 }
            func bringForward() {}
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("RemoteAlertWithdraw")))
        let center = SpyCenter()
        let attention = SpyAttention()
        let app = AppModel(store: SessionStore(repository: InMemorySessionRepository()),
                           runtimeSelections: RuntimeSelectionStore(defaults: defaults),
                           systemNotificationCenter: center, applicationAttention: attention)
        let sessionID = UUID()
        app.dockAttention?.announceApproval("req-1", in: sessionID)
        XCTAssertEqual(attention.attentions, 1)
        app.browserHandoffWaits[sessionID] = [BrowserHandoffWait(notice: "yardlet-handoff-1", tabKey: nil, reason: "Sign in", code: nil)]
        let wait = BrowserTaskWait(wait: BrowserPersonWait(kind: .signIn, id: "w1"), tabKey: UUID(), site: "example.com")
        app.browserWaits[sessionID] = wait
        app.withdrawApprovalNotifications(for: sessionID)
        XCTAssertEqual(Set(center.removed), Set(["yardlet-handoff-1", AppModel.notice(wait)]))
        XCTAssertEqual(app.dockAttention?.announceApproval("req-1", in: sessionID), true,
                       "dock bounce was forgotten even when approvalNotificationIDs was empty")
    }
}
