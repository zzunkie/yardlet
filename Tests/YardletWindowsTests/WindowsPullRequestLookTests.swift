import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsPullRequestLookTests: XCTestCase {
    private final class Reads: @unchecked Sendable {
        private let lock = NSLock()
        private var folders: [String: Int] = [:]

        func note(_ folder: URL) { lock.withLock { folders[folder.lastPathComponent, default: 0] += 1 } }
        var counts: [String: Int] { lock.withLock { folders } }
    }

    private struct SilentCLI: GitHubCLIRunning {
        func run(_ arguments: [String], in directory: URL, timeout: Duration) async throws -> GitHubCLIOutput {
            throw GitHubCLIFailure.timedOut
        }
    }

    private func target(_ folder: String, id: UUID = UUID()) -> TaskPullRequestTarget {
        TaskPullRequestTarget(taskID: id, workspaceURL: URL(filePath: "C:/work/\(folder)", directoryHint: .isDirectory),
                              claudeConversation: nil, isWorking: false)
    }

    private func monitor(_ reads: Reads) -> TaskPullRequestMonitor {
        let monitor = TaskPullRequestMonitor()
        monitor.lookInterval = .seconds(3_600)
        monitor.start(TaskPullRequestSources(scanLink: { _, _ in nil }, gitHubBranch: { folder in
            reads.note(folder)
            return "feature"
        }, gitHub: GitHubPullRequestClient(cli: SilentCLI())))
        return monitor
    }

    func testTasksOfOneFolderReadItsBranchOnceASweep() async {
        let reads = Reads(), monitor = monitor(reads), screen = UUID()
        let shown = (0..<12).map { _ in target("one") } + (0..<3).map { _ in target("two") }
        await monitor.showHome(shown, screen: screen).value
        XCTAssertEqual(reads.counts, ["one": 1, "two": 1])
        await monitor.lookAtShownTasks()
        XCTAssertEqual(reads.counts, ["one": 2, "two": 2])
        monitor.stop()
    }

    func testATaskOnlyAnotherDeviceWatchesIsLookedAtBehindAnotherApplication() async {
        let reads = Reads(), monitor = monitor(reads), row = target("row"), watched = target("watched")
        await monitor.showRow(row).value
        monitor.setApplicationActive(false)
        await monitor.showRemote(watched).value
        await monitor.showRemote(watched).value
        XCTAssertEqual(reads.counts, ["row": 1, "watched": 1])
        await monitor.lookAtShownTasks()
        XCTAssertEqual(reads.counts, ["row": 1, "watched": 2])
        monitor.hideRemote(watched.taskID)
        await monitor.lookAtShownTasks()
        XCTAssertEqual(reads.counts, ["row": 1, "watched": 2])
        monitor.stop()
    }

    func testATaskShownHereAndWatchedFromAfarIsLookedAtOnceASweep() async {
        let reads = Reads(), monitor = monitor(reads), both = target("both")
        await monitor.showRow(both).value
        await monitor.showRemote(both).value
        XCTAssertEqual(reads.counts, ["both": 2])
        await monitor.lookAtShownTasks()
        XCTAssertEqual(reads.counts, ["both": 3])
        monitor.hideRow(both.taskID)
        await monitor.lookAtShownTasks()
        XCTAssertEqual(reads.counts, ["both": 4])
        monitor.stop()
    }

    func testADeletedTaskIsForgotten() async {
        let reads = Reads(), monitor = monitor(reads), gone = target("gone"), kept = target("kept")
        await monitor.showHome([gone, kept], screen: UUID()).value
        let link = TaskPullRequestLink(number: 7, url: URL(filePath: "C:/pull/7"), repository: "o/r")
        monitor.setPullRequest(TaskPullRequest(link: link), for: gone.taskID)
        monitor.setPullRequest(TaskPullRequest(link: link), for: kept.taskID)
        monitor.forget(gone.taskID)
        XCTAssertNil(monitor.pullRequest(for: gone.taskID))
        XCTAssertNotNil(monitor.pullRequest(for: kept.taskID))
        await monitor.lookAtShownTasks()
        XCTAssertEqual(reads.counts, ["gone": 1, "kept": 2])
        monitor.stop()
    }
}
