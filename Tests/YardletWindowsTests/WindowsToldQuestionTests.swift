import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

@MainActor
private final class CountedAttention: ApplicationAttention {
    let isActive = false
    private(set) var requests = 0

    func setDockBadge(_ label: String?) {}
    func requestAttention() { requests += 1 }
    func bringForward() {}
}

@MainActor
final class WindowsToldQuestionTests: XCTestCase {
    func testAQuestionThatIsStillOpenIsNotToldAgainOnceAnotherWasAnswered() {
        func event(_ from: RemoteAttention, _ to: RemoteAttention, _ request: String? = nil) -> RemoteEvent {
            var event = RemoteEvent(.attention)
            event.taskId = "a"
            event.previousState = from
            event.state = to
            event.requestId = request
            return event
        }
        var told: [String: Set<String>] = [:]
        XCTAssertEqual(RemoteServer.requestsToldAgain(in: [event(.active, .waiting, "one")], told: &told), [])
        XCTAssertEqual(RemoteServer.requestsToldAgain(in: [event(.waiting, .waiting, "two")], told: &told), [])
        XCTAssertEqual(RemoteServer.requestsToldAgain(in: [event(.waiting, .waiting, "one")], told: &told), ["a"])
        XCTAssertEqual(RemoteServer.requestsToldAgain(in: [event(.waiting, .waiting, "three")], told: &told), [])
        XCTAssertEqual(RemoteServer.requestsToldAgain(in: [event(.waiting, .active)], told: &told), [])
        XCTAssertEqual(RemoteServer.requestsToldAgain(in: [event(.active, .waiting, "one")], told: &told), [])
        var open = event(.waiting, .waiting, "one")
        XCTAssertTrue(RemoteServer.pushes(open) == (true, true))
        open.announces = false
        XCTAssertTrue(RemoteServer.pushes(open) == (true, false))
        XCTAssertNil(RemoteAttentionNotice.notification(hostID: "h", hostName: "", event: open))
        XCTAssertEqual(RemoteAttentionNotice.withdrawn(hostID: "h", event: open), RemoteAttentionNotice.identifier(hostID: "h", taskID: "a"))
        open.announces = nil
        XCTAssertNil(RemoteAttentionNotice.withdrawn(hostID: "h", event: open))
    }

    func testAPhoneRingsForAnOlderQuestionOnlyWhenItNeverHeardOfIt() {
        func question(_ request: String, announces: Bool? = nil) -> RemoteEvent {
            var event = RemoteEvent(.attention)
            event.taskId = "a"
            event.previousState = .waiting
            event.state = .waiting
            event.requestId = request
            event.announces = announces
            return event
        }
        var rung = RemoteRungRequests()
        func pushed(_ event: RemoteEvent) -> [Bool]? {
            rung.worthPushing(event).map { [RemoteServer.pushes($0).push, RemoteServer.pushes($0).urgent] }
        }
        for request in ["one", "two", "three"] { rung.pushed(question(request)) }
        XCTAssertEqual(pushed(question("two", announces: false)), [true, false], "The answered question's notification goes")
        XCTAssertEqual(pushed(question("one", announces: false)), [true, false], "Two answers at a desktop ring no phone")
        rung.pushed(question("one", announces: false))
        XCTAssertEqual(pushed(question("two", announces: false)), [true, false])

        rung.pushed(question("four"))
        XCTAssertEqual(pushed(question("five")), [true, true], "Asked while a desktop is in use, so no phone has it yet")
        XCTAssertNil(pushed(question("four", announces: false)), "Phones still show the question that waits")
        XCTAssertEqual(pushed(question("five", announces: false)), [true, true], "The phone never heard of it")

        var over = question("four")
        over.state = .active
        XCTAssertEqual(pushed(over), [true, false])
        XCTAssertEqual(pushed(question("four", announces: false)), [true, true])

        rung.pushed(question("four"))
        XCTAssertNil(pushed(question("four", announces: false)))
        rung.forget("a")
        XCTAssertEqual(pushed(question("four", announces: false)), [true, true], "Brought back from the archive")
    }

    func testTheQuestionsStillOpenStayToldWhenTheRestIsForgotten() {
        let attention = CountedAttention()
        let dock = DockAttention(application: attention)
        let task = UUID()
        XCTAssertTrue(dock.announceApproval("one", in: task))
        XCTAssertTrue(dock.announceApproval("two", in: task))
        dock.forgetApprovals(in: task, except: ["one"])
        XCTAssertFalse(dock.announceApproval("one", in: task))
        XCTAssertTrue(dock.announceApproval("two", in: task))
        XCTAssertEqual(attention.requests, 3)
    }

    func testAnAnswerFindsOnlyTheSubagentThatAskedWhenTwoUseTheSameRequestID() throws {
        let suite = "WindowsToldQuestionTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = SessionToolCenter(defaults: defaults)
        let host = UUID()
        let runs = ["First job", "Second job"].map { prompt in
            let run = AgentRun(callerID: host, hostTaskID: host, harness: .openCode, prompt: prompt,
                               workspaceURL: FileManager.default.temporaryDirectory, depth: 1)
            run.state = .waitingForApproval
            run.builder.apply(.permissionRequested(PermissionRequest(id: "i:0", title: "Run tests", detail: nil,
                                                                     command: "swift test")))
            center.add(run)
            return run
        }
        let asked = runs.flatMap { $0.pendingRequests.map(\.id) }
        XCTAssertEqual(Set(asked).count, 2)
        let second = try XCTUnwrap(center.agentRequest(asked[1], in: host))
        XCTAssertTrue(second.run === runs[1])
        XCTAssertEqual(second.providerID, "i:0")
        XCTAssertNil(center.agentRequest("i:0", in: host))
        XCTAssertFalse(center.hasSettled("i:0", in: host))
        XCTAssertNil(center.agentRequest(asked[1], in: UUID()))
        XCTAssertNil(center.agentRequest(AgentRun.requestID("i:0", of: UUID()), in: host))
        runs[1].builder.resolvePermission(id: "i:0", decision: .allow)
        XCTAssertNil(center.agentRequest(asked[1], in: host))
        XCTAssertTrue(center.hasSettled(asked[1], in: host))
        XCTAssertTrue(try XCTUnwrap(center.agentRequest(asked[0], in: host)).run === runs[0])
    }
}
