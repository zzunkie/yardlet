import Foundation
@testable import NativeHarnessClient
import XCTest
import YardletRemote

final class RemoteAlertServerTests: XCTestCase {
    private final class HostDesk: @unchecked Sendable {
        private let lock = NSLock()
        private var presence: RemoteDeskPresence?
        var value: RemoteDeskPresence? {
            get { lock.withLock { presence } }
            set { lock.withLock { presence = newValue } }
        }
    }

    private struct Setup {
        let harness: SecureHarness
        let sent = PushRecorder()
        let host = HostDesk()

        init(phoneRegistered: Bool = true) async throws {
            harness = try await SecureHarness()
            let sent = self.sent, host = self.host
            await harness.server.setPushSender { await sent.record($0) }
            await harness.server.setHostPresence { host.value }
            guard phoneRegistered else { return }
            let phone = try await harness.pairedPhone()
            _ = try await phone.request(#"{"id":"r","type":"registerPush","provider":"fcm","token":"fcm-token"}"#)
            phone.disconnect()
            try await waitUntil { await harness.server.status.connectedDeviceIDs.isEmpty }
        }

        func desktop() async throws -> PipePhone {
            let ticket = await harness.server.openPairing()
            let desk = try await harness.phone(key: .generate(), hello: RemoteHandshakeHello(
                name: "Desk", platform: "macos", pair: RemoteEncoding.base64url(ticket.secret)))
            _ = try await desk.request(#"{"id":"s","type":"snapshot"}"#)
            return desk
        }

        func iosPhone() async throws -> PipePhone {
            let ticket = await harness.server.openPairing()
            let phone = try await harness.phone(key: .generate(), hello: RemoteHandshakeHello(
                name: "iPhone", platform: "ios", pair: RemoteEncoding.base64url(ticket.secret)))
            _ = try await phone.request(#"{"id":"s","type":"snapshot"}"#)
            return phone
        }

        func tell(_ desk: PipePhone, _ state: RemotePresenceState, idle: Int, shown: String? = nil) async throws {
            let task = shown.map { #","taskId":"\#($0)""# } ?? ""
            let answer = try await desk.request(#"{"id":"\#(UUID().uuidString)","type":"presence","active":false,"state":"\#(state.rawValue)","idleSeconds":\#(idle)\#(task)}"#)
            XCTAssertTrue(answer.ok)
        }

        func tellPhone(_ phone: PipePhone, active: Bool, shown: String? = nil) async throws {
            let task = shown.map { #","taskId":"\#($0)""# } ?? ""
            let answer = try await phone.request(#"{"id":"\#(UUID().uuidString)","type":"presence","active":\#(active ? "true" : "false")\#(task)}"#)
            XCTAssertTrue(answer.ok)
        }

        func hostDesk(idle: Double, away: Bool = false) {
            host.value = RemoteDeskPresence(idleSeconds: idle, isAway: away, at: harness.clock.now)
        }

        func assertNoPushes() async throws {
            try await Task.sleep(for: .milliseconds(150))
            let count = await sent.requests.count
            XCTAssertEqual(count, 0)
        }
    }

    private func ring(host: (idle: Double, away: Bool), left: (RemotePresenceState, Int), right: (RemotePresenceState, Int),
                      expectPush: Bool) async throws -> (left: Bool?, right: Bool?, host: Bool, pushes: Int) {
        let setup = try await Setup()
        let one = try await setup.desktop(), two = try await setup.desktop()
        setup.hostDesk(idle: host.idle, away: host.away)
        try await setup.tell(one, left.0, idle: left.1)
        try await setup.tell(two, right.0, idle: right.1)
        try await setup.harness.change(task: "A", to: .waiting, request: "r1")
        let first = try await one.event(.attention), second = try await two.event(.attention)
        let hostRings = await setup.harness.server.hostAlerts()
        let pushes: Int
        if expectPush {
            _ = try await setup.sent.first()
            pushes = await setup.sent.requests.count
        } else {
            try await setup.assertNoPushes()
            pushes = await setup.sent.requests.count
        }
        return (first.alert, second.alert, hostRings, pushes)
    }

    func testTwoComputersAndAPhoneCountTheDevicesThatRing() async throws {
        let active = try await ring(host: (900, true), left: (.active, 5), right: (.active, 60), expectPush: false)
        XCTAssertEqual(active.left, true)
        XCTAssertEqual(active.right, false)
        XCTAssertFalse(active.host)
        XCTAssertEqual(active.pushes, 0, "one approval rings one computer")

        let uncertain = try await ring(host: (900, true), left: (.uncertain, 300), right: (.uncertain, 200), expectPush: true)
        XCTAssertEqual(uncertain.left, false)
        XCTAssertEqual(uncertain.right, true)
        XCTAssertFalse(uncertain.host)
        XCTAssertEqual(uncertain.pushes, 1, "the computer used last and the phone")

        let away = try await ring(host: (900, true), left: (.away, 30), right: (.away, 10), expectPush: true)
        XCTAssertEqual(away.left, false)
        XCTAssertEqual(away.right, false)
        XCTAssertFalse(away.host)
        XCTAssertEqual(away.pushes, 1, "the phone alone")

        let here = try await ring(host: (3, false), left: (.active, 50), right: (.uncertain, 400), expectPush: false)
        XCTAssertEqual(here.left, false)
        XCTAssertEqual(here.right, false)
        XCTAssertTrue(here.host, "the host itself was touched last")
        XCTAssertEqual(here.pushes, 0)
    }

    func testAnUnansweredApprovalFollowsThePersonToThePhoneOnce() async throws {
        let setup = try await Setup()
        let desk = try await setup.desktop()
        setup.hostDesk(idle: 900, away: true)
        try await setup.tell(desk, .active, idle: 0)
        try await setup.harness.change(task: "A", to: .waiting, request: "r1")
        let value1 = try await desk.event(.attention).alert
        XCTAssertEqual(value1, true)
        try await setup.assertNoPushes()

        try await setup.tell(desk, .away, idle: 2)
        let escalated = try await setup.sent.first()
        XCTAssertTrue(escalated.urgent)
        await setup.harness.server.reviewPresence()
        try await Task.sleep(for: .milliseconds(100))
        let countAfterReview = await setup.sent.requests.count
        XCTAssertEqual(countAfterReview, 1, "once")

        let quiet = try await Setup()
        let idleDesk = try await quiet.desktop()
        quiet.hostDesk(idle: 900, away: true)
        try await quiet.tell(idleDesk, .active, idle: 0)
        try await quiet.harness.change(task: "A", to: .waiting, request: "r1")
        _ = try await idleDesk.event(.attention)
        quiet.harness.clock.advance(by: 121)
        await quiet.harness.server.reviewPresence()
        let value4 = try await quiet.sent.first().urgent
        XCTAssertEqual(value4, true, "two minutes without input reach the phone too")
    }

    func testAnApprovalAnsweredBeforeTheLockDoesNotReachThePhone() async throws {
        let setup = try await Setup()
        let desk = try await setup.desktop()
        setup.hostDesk(idle: 900, away: true)
        try await setup.tell(desk, .active, idle: 0)
        try await setup.harness.change(task: "A", to: .waiting, request: "r1")
        _ = try await desk.event(.attention)
        try await setup.harness.change(task: "A", to: .active, request: nil)
        _ = try await desk.events(.attention, count: 2)
        try await setup.tell(desk, .away, idle: 1)
        try await setup.assertNoPushes()
    }

    func testAPhoneInUseRingsAloneAndWithoutAPhoneTheLastComputerRings() async throws {
        let setup = try await Setup(phoneRegistered: false)
        let desk = try await setup.desktop()
        setup.hostDesk(idle: 700, away: false)
        try await setup.tell(desk, .uncertain, idle: 400)
        let phone = try await setup.harness.pairedPhone()
        _ = try await phone.request(#"{"id":"s","type":"snapshot"}"#)
        try await setup.harness.change(task: "A", to: .waiting, request: "r1")
        let value6 = try await phone.event(.attention).alert
        XCTAssertEqual(value6, true)
        let value7 = try await desk.event(.attention).alert
        XCTAssertEqual(value7, false)
        let hostRingsWithPhone = await setup.harness.server.hostAlerts()
        XCTAssertFalse(hostRingsWithPhone)

        phone.disconnect()
        try await waitUntil { await setup.harness.server.status.connectedDeviceIDs.count == 1 }
        try await setup.harness.change(task: "A", to: .waiting, request: "r2")
        let events = try await desk.events(.attention, count: 2)
        XCTAssertEqual(events.last?.alert, true, "no phone to reach, so the computer used last")
        let hostRingsAlone = await setup.harness.server.hostAlerts()
        XCTAssertFalse(hostRingsAlone)
    }

    func testOpeningATaskOnOneDeviceTakesItsNotificationsBackElsewhere() async throws {
        let setup = try await Setup()
        let one = try await setup.desktop(), two = try await setup.desktop()
        setup.hostDesk(idle: 900, away: true)
        try await setup.tell(one, .uncertain, idle: 300)
        try await setup.tell(two, .uncertain, idle: 500)
        try await setup.harness.change(task: "A", to: .waiting, request: "r1")
        let value8 = try await one.event(.attention).alert
        XCTAssertEqual(value8, true)
        let value9 = try await setup.sent.first().urgent
        XCTAssertEqual(value9, true)

        try await setup.tell(two, .uncertain, idle: 300, shown: "A")
        try await Task.sleep(for: .milliseconds(100))
        let countBeforeActive = await setup.sent.requests.count
        XCTAssertEqual(countBeforeActive, 1, "an uncertain desk does not withdraw alerts")

        try await setup.tell(two, .active, idle: 0, shown: "A")
        let withdrawn = try await one.events(.attention, count: 2)[1]
        XCTAssertEqual(withdrawn.state, .waiting)
        XCTAssertEqual(withdrawn.announces, false)
        XCTAssertEqual(withdrawn.requestId, "r1")
        let pushes = try await setup.sent.count(2)
        XCTAssertFalse(pushes[1].urgent, "the phone's notification is taken back quietly")
        let seenElsewhere = await setup.harness.bridge.seenElsewhere
        XCTAssertEqual(seenElsewhere, ["A"], "and the host's own")

        let held = try await Setup()
        let desk = try await held.desktop()
        held.hostDesk(idle: 900, away: true)
        await held.harness.bridge.show(["A"])
        try await held.tell(desk, .active, idle: 0)
        try await held.harness.change(task: "A", to: .waiting, request: "r1")
        _ = try await desk.event(.attention)
        await held.harness.server.reviewPresence()
        try await held.tell(desk, .away, idle: 1)
        let escalatedWhileHostAway = try await held.sent.first().urgent
        XCTAssertTrue(escalatedWhileHostAway, "a locked host with the task open must not swallow escalation")

        held.hostDesk(idle: 300, away: false)
        await held.harness.server.reviewPresence()
        try await Task.sleep(for: .milliseconds(100))
        let countWhileUncertain = await held.sent.requests.count
        XCTAssertEqual(countWhileUncertain, 1, "an uncertain host must not withdraw the phone's push")

        held.hostDesk(idle: 0, away: false)
        await held.harness.server.reviewPresence()
        let hostWithdrawn = try await held.sent.count(2)
        XCTAssertFalse(hostWithdrawn[1].urgent, "once the host is active, the open task withdraws the phone push")
    }

    func testPhonePresenceWithdrawsElsewhereSkipsBackgroundHoldAndReceivesEscalation() async throws {
        let setup = try await Setup(phoneRegistered: false)
        let desk = try await setup.desktop()
        let phone = try await setup.iosPhone()
        setup.hostDesk(idle: 900, away: true)
        try await setup.tell(desk, .uncertain, idle: 300)
        try await setup.tellPhone(phone, active: false)
        try await setup.harness.change(task: "A", to: .waiting, request: "r1")
        let deskEvent = try await desk.event(.attention)
        XCTAssertEqual(deskEvent.alert, true, "a background phone hold does not silence an uncertain desk")

        try await setup.tellPhone(phone, active: true, shown: "A")
        let withdrawnOnDesk = try await desk.events(.attention, count: 2)[1]
        XCTAssertEqual(withdrawnOnDesk.announces, false, "opening a task on an active iPhone withdraws on desktop")
        let seenElsewhere = await setup.harness.bridge.seenElsewhere
        XCTAssertEqual(seenElsewhere, ["A"], "and withdraws on the host")

        let lan = try await Setup(phoneRegistered: false)
        let activeDesk = try await lan.desktop()
        let livePhone = try await lan.iosPhone()
        lan.hostDesk(idle: 900, away: true)
        try await lan.tell(activeDesk, .active, idle: 0)
        try await lan.tellPhone(livePhone, active: true)
        try await lan.harness.change(task: "A", to: .waiting, request: "r1")
        let initialOnPhone = try await livePhone.event(.attention)
        XCTAssertEqual(initialOnPhone.alert, false)
        try await lan.tell(activeDesk, .away, idle: 2)
        let escalatedOnPhone = try await livePhone.events(.attention, count: 2)[1]
        XCTAssertEqual(escalatedOnPhone.alert, true, "locking the active desktop escalates live to a connected foreground iPhone")
    }

    func testClearingAHeldRequestStillWithdrawsAnEarlierLivePhonePush() async throws {
        let setup = try await Setup()
        let desk = try await setup.desktop()
        setup.hostDesk(idle: 900, away: true)
        try await setup.tell(desk, .away, idle: 10)
        try await setup.harness.change(task: "A", to: .waiting, request: "r1")
        let first = try await setup.sent.first()
        XCTAssertTrue(first.urgent)

        try await setup.tell(desk, .active, idle: 0)
        try await setup.harness.change(task: "A", to: .waiting, request: "r2")
        try await Task.sleep(for: .milliseconds(100))
        let countBeforeAnswer = await setup.sent.requests.count
        XCTAssertEqual(countBeforeAnswer, 1, "r2 is held while the desk is active")

        try await setup.harness.change(task: "A", to: .active, request: nil)
        let pushes = try await setup.sent.count(2)
        XCTAssertFalse(pushes[1].urgent, "answering clears the earlier live push on the phone instead of swallowing withdrawal")
    }

    func testAnOlderClientsPresenceStillHoldsThePhone() async throws {
        let setup = try await Setup()
        let older = try await setup.harness.pairedPhone()
        let snapshot = try await older.request(#"{"id":"1","type":"snapshot"}"#)
        XCTAssertEqual(snapshot.presenceStates, true)
        _ = try await older.request(#"{"id":"2","type":"presence","active":true}"#)
        try await setup.harness.change(task: "A", to: .waiting, request: "r1")
        let value11 = try await older.event(.attention).alert
        XCTAssertEqual(value11, true, "an older client ignores it and rings as before")
        try await setup.assertNoPushes()
        let hostRings = await setup.harness.server.hostAlerts()
        XCTAssertFalse(hostRings)
        _ = try await older.request(#"{"id":"3","type":"presence","active":false}"#)
        let value13 = try await setup.sent.first().urgent
        XCTAssertEqual(value13, true)
    }
}
