import Foundation
import XCTest
@testable import YardletRemote

final class WindowsHostRetryTests: XCTestCase {
    private let backoff: [TimeInterval] = [5, 15, 30, 60, 180, 300]

    func testANetworkThatComesBackStartsTheWaitingOver() {
        var pace = RemoteRetryPace()
        XCTAssertEqual((0..<7).map { _ in pace.delayAfterFailure(backoff) }, [5, 15, 30, 60, 180, 300, 300])
        XCTAssertEqual(pace.networkMoved(at: 1000, nextTry: 1290), 0)
        XCTAssertEqual(pace.delayAfterFailure(backoff), 5)
        XCTAssertEqual(pace.delayAfterFailure(backoff), 15)
    }

    func testANetworkThatComesAndGoesDoesNotCauseATryEachTime() {
        var pace = RemoteRetryPace()
        var next: TimeInterval? = 5000
        var tries = 0
        for second in 0..<600 {
            let now = TimeInterval(1000 + second)
            if let delay = pace.networkMoved(at: now, nextTry: next) { next = now + delay }
            if let due = next, due <= now {
                tries += 1
                next = now + pace.delayAfterFailure(backoff)
            }
        }
        XCTAssertGreaterThan(tries, 20)
        XCTAssertLessThanOrEqual(tries, 80)
    }

    func testATryThatComesSoonAnywayIsLeftAlone() {
        var pace = RemoteRetryPace()
        pace.startOver(at: 100)
        XCTAssertNil(pace.networkMoved(at: 102, nextTry: 105))
        XCTAssertEqual(pace.networkMoved(at: 110, nextTry: 200), 20)
        XCTAssertNil(pace.networkMoved(at: 111, nextTry: 130))
    }

    func testANetworkThatComesBackAfterWakingIsUsedAtOnce() {
        var pace = RemoteRetryPace()
        pace.woke(at: 100)
        XCTAssertNil(pace.networkMoved(at: 100, nextTry: 100), "the try that is due is the one")
        XCTAssertEqual(pace.delayAfterFailure(backoff), 5)
        XCTAssertEqual(pace.networkMoved(at: 102, nextTry: 105), 0)
        XCTAssertEqual(pace.delayAfterFailure(backoff), 5)
        XCTAssertEqual(pace.networkMoved(at: 104, nextTry: 107), 0)
        XCTAssertEqual(pace.networkMoved(at: 106, nextTry: 111), 0)
        XCTAssertNil(pace.networkMoved(at: 108, nextTry: 113), "a network that comes and goes gets no more than that")

        pace.woke(at: 1000)
        XCTAssertEqual(pace.networkMoved(at: 1031, nextTry: 1200), 0)
        XCTAssertEqual(pace.networkMoved(at: 1032, nextTry: 1200), 29)
    }

    func testALineTheHostHasLetGoIsReplacedAndAYoungerOneIsAsked() {
        XCTAssertEqual(RemoteLineDoubt(silentFor: 8 * 3600, unansweredFor: nil), .replace)
        XCTAssertEqual(RemoteLineDoubt(silentFor: 76, unansweredFor: 0), .replace)
        XCTAssertEqual(RemoteLineDoubt(silentFor: 40, unansweredFor: nil), .ask)
        XCTAssertEqual(RemoteLineDoubt(silentFor: 40, unansweredFor: 0.2), .wait)
        XCTAssertEqual(RemoteLineDoubt(silentFor: 41, unansweredFor: 1.2), .replace, "the network came back and the line still says nothing")
        XCTAssertEqual(RemoteLineDoubt.hostKeepsQuietLine,
                       RemoteServer.Configuration(server: RemoteServerInfo(name: "Test PC", appVersion: "test")).idleTimeout)
    }

    func testAMoveToTheDirectWayWaitsForWhatIsUnderWayButNotForEver() {
        var underWay = RemoteUnderWay()
        XCTAssertTrue(underWay.allowsMove(at: 0, waitingSince: 0))
        underWay.sent("1", .markRead(taskID: "A"))
        XCTAssertFalse(underWay.allowsMove(at: 60, waitingSince: 0))
        underWay.answered("other", at: 60)
        XCTAssertFalse(underWay.allowsMove(at: 60, waitingSince: 0))
        XCTAssertTrue(underWay.allowsMove(at: RemoteUnderWay.longestWait, waitingSince: 0))
        underWay.answered("1", at: 61)
        XCTAssertFalse(underWay.allowsMove(at: 61.5, waitingSince: 0), "the next part of a file follows at once")
        XCTAssertTrue(underWay.allowsMove(at: 62, waitingSince: 0))
        underWay.sent("2", .tabFrameAck(taskID: "A", tabID: "T", frame: 1))
        XCTAssertTrue(underWay.allowsMove(at: 62, waitingSince: 0))
    }
}
