import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

final class WindowsClockTests: XCTestCase {
    func testTheSteadyTimeGoesOnAsTheSystemsClockDoes() async throws {
        let before = SteadyTime.now, moment = RemoteMoment()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertGreaterThan(SteadyTime.now.timeIntervalSince(before), 0.25)
        XCTAssertLessThan(SteadyTime.now.timeIntervalSince(before), 30)
        XCTAssertGreaterThan(moment.secondsAwake, 0.25)
        XCTAssertGreaterThan(moment.seconds, 0.25)
        XCTAssertTrue(moment.isBefore(RemoteMoment()))
        XCTAssertFalse(RemoteMoment().isBefore(moment))
    }

    func testAChannelThatNeverIntroducesItselfIsLetGoAfterTheLimit() {
        let channel = RemoteWinsockChannel(socket: 0, host: "192.0.2.1", path: .local, poke: {})
        XCTAssertFalse(channel.isOverdue(at: SteadyTime.now))
        XCTAssertTrue(channel.isOverdue(at: SteadyTime.now.addingTimeInterval(RemoteHandshakeAdmission.handshakeTimeout + 1)))
    }

    func testAClockSetBackDoesNotHoldTheSessionListsOrTheMemorySaver() {
        let start = Date(timeIntervalSince1970: 100_000)
        var schedule = SessionListFollow.Schedule()
        XCTAssertTrue(schedule.begin(at: start))
        schedule.end()
        XCTAssertFalse(schedule.begin(at: start.addingTimeInterval(60)))
        XCTAssertTrue(schedule.begin(at: start.addingTimeInterval(-3_600)))

        XCTAssertNil(HarnessMemorySaver.pressureSweep(.warning, now: start.addingTimeInterval(30), last: (start, .warning)))
        XCTAssertEqual(HarnessMemorySaver.pressureSweep(.warning, now: start.addingTimeInterval(-3_600), last: (start, .warning)),
                       .warning)
    }
}
