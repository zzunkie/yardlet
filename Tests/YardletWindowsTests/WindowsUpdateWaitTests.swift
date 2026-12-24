import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsUpdateWaitTests: XCTestCase {
    private final class Source: AppUpdateSource, @unchecked Sendable {
        let currentVersion = "1.0.0"
        private(set) var applied: [AppUpdateRestart] = []
        func checkAndDownload() -> AppUpdateOutcome { .downloaded("1.1.0") }
        func applyPendingAfterExit(_ restart: AppUpdateRestart) -> String? {
            applied.append(restart)
            return "1.1.0"
        }
    }

    func testADownloadedUpdateIsOfferedAndInstallsOnceWhenYardletEnds() async {
        let source = Source()
        let updater = WindowsUpdater(manager: source, log: { _ in })
        XCTAssertNil(updater.line)

        let outcome = await updater.check()
        XCTAssertEqual(outcome, .downloaded("1.1.0"))
        XCTAssertEqual(updater.line, .ready(build: "1.1.0"))

        updater.restart = .whileWatched
        updater.applyOnExit()
        updater.applyOnExit()
        XCTAssertEqual(source.applied, [.whileWatched])
    }

    func testOnlyAGitHubRepositoryIsReadThroughGitHub() {
        for feed in ["https://github.com/owner/app", "https://github.com/owner/app/"] {
            XCTAssertTrue(VelopackManager.isGitHubRepository(feed), feed)
        }
        for feed in ["http://github.com/owner/app", "https://github.com/owner", "https://github.com/owner/app/releases",
                     "https://github.com.example.test/owner/app", "https://example.test/owner/app", #"C:\updates\app"#, ""] {
            XCTAssertFalse(VelopackManager.isGitHubRepository(feed), feed)
        }
    }

    func testRestartsOnceNoTaskHasRunForAWhile() async {
        let updater = WindowsUpdater(manager: Source(), log: { _ in })
        _ = await updater.check()
        var tasks = 1
        var asked = 0
        var date = Date(timeIntervalSince1970: 0)
        func beAskedAgain() async {
            let before = asked
            for _ in 0..<6_000 where asked < before + 2 { try? await Task.sleep(for: .milliseconds(5)) }
            XCTAssertGreaterThanOrEqual(asked, before + 2)
        }
        func count() -> Int {
            asked += 1
            return tasks
        }
        let restarted = expectation(description: "restarted")
        updater.waitForTasks(activeTasks: count, now: { date }, interval: .milliseconds(5)) { restarted.fulfill() }
        XCTAssertEqual(updater.line, .waiting)

        await beAskedAgain()
        date += 60
        await beAskedAgain()
        tasks = 0
        await beAskedAgain()
        XCTAssertTrue(updater.isWaiting)
        date += YardletUpdateWaitPolicy.quietPeriod
        await fulfillment(of: [restarted], timeout: 30)
    }

    func testStoppingTheWaitOffersTheUpdateAgain() async {
        let updater = WindowsUpdater(manager: Source(), log: { _ in })
        _ = await updater.check()
        updater.waitForTasks(activeTasks: { 0 }, now: { Date(timeIntervalSince1970: 0) }, interval: .milliseconds(5)) {
            XCTFail("restarted after the wait was stopped")
        }
        updater.stopWaiting()
        XCTAssertEqual(updater.line, .ready(build: "1.1.0"))
        try? await Task.sleep(for: .milliseconds(40))
    }
}
