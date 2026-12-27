import Foundation
import Observation
import XCTest
@testable import NativeHarnessClient

private actor CountingGitHub: GitHubCLIRunning {
    private(set) var asked: [String] = []
    private var onAsk: @Sendable (String) async -> Void = { _ in }

    func answer(_ onAsk: @escaping @Sendable (String) async -> Void) { self.onAsk = onAsk }

    func run(_ arguments: [String], in directory: URL, timeout: Duration) async throws -> GitHubCLIOutput {
        let address = arguments.count > 2 ? arguments[2] : "", number = address.split(separator: "/").last ?? "0"
        asked.append(String(number))
        await onAsk(String(number))
        let answer = "{\"number\":\(number),\"url\":\"\(address)\",\"title\":\"Tidy\",\"state\":\"OPEN\"}"
        return GitHubCLIOutput(status: 0, output: Data(answer.utf8), errorText: "")
    }
}

@MainActor
@Observable
private final class ShownTasks {
    var targets: [TaskPullRequestTarget] = []
    var others = 0
}

@MainActor
final class WindowsOtherPullRequestsTests: XCTestCase {
    func testEachFailedDeliveryOfAFixIsTriedOnceMore() {
        var retries = PullRequestAutoFixRetries()
        let task = UUID()
        func isDone(_ delivery: AutomaticDelivery, _ message: String = "Fix the checks") -> Bool {
            retries.isDone(with: message, for: task, after: delivery)
        }
        XCTAssertFalse(isDone(.failed(nil)))
        XCTAssertFalse(isDone(.refused(nil)), "A busy task is asked again and uses up no try")
        XCTAssertTrue(isDone(.failed(nil)))
        XCTAssertFalse(isDone(.failed(nil)), "The next commit with the same words has a retry of its own")
        XCTAssertTrue(isDone(.taken))
        XCTAssertFalse(isDone(.failed(nil)))
        XCTAssertFalse(isDone(.failed(nil), "Fix the other checks"))
    }

    private func pullRequest(_ number: Int, state: TaskPullRequest.State? = .open, title: String? = nil) throws -> TaskPullRequest {
        let url = try XCTUnwrap(URL(string: "https://github.com/example-org/yardlet/pull/\(number)"))
        return TaskPullRequest(number: number, url: url, repository: nil, state: state, title: title)
    }

    private func detail(_ pullRequest: TaskPullRequest, state: String = "OPEN") throws -> PullRequestDetailCenter.TaskState {
        let address = pullRequest.url.absoluteString
        let answer = "{\"number\":\(pullRequest.number),\"url\":\"\(address)\",\"title\":\"Tidy\",\"state\":\"\(state)\"}"
        var look = PullRequestDetailCenter.TaskState(url: pullRequest.url, folder: FileManager.default.temporaryDirectory)
        look.detail = try XCTUnwrap(GitHubPullRequestDetailParser.parse(Data(answer.utf8)))
        return look
    }

    func testAskingAgainAboutAnotherPullRequestDrawsNothingNew() throws {
        let other = try pullRequest(8)
        let before = SessionRailContent.Changes(otherPullRequests: [.init(pullRequest: other, state: try detail(other))])
        var asking = before
        asking.otherPullRequests[0].state?.isLoading = true
        asking.otherPullRequests[0].state?.lastAsked = Date()
        asking.otherPullRequests[0].state?.pendingMerge = .disableAuto
        XCTAssertNotEqual(before, asking)
        XCTAssertEqual(RailPullRequestParts.drawn(before), RailPullRequestParts.drawn(asking))
        var merged = before
        merged.otherPullRequests[0].state = try detail(other, state: "MERGED")
        XCTAssertNotEqual(RailPullRequestParts.drawn(before), RailPullRequestParts.drawn(merged))
        XCTAssertEqual(merged.otherPullRequests[0].settled?.state, .merged)
        XCTAssertNil(before.otherPullRequests[0].settled)
    }

    func testTheRailFollowsAgainOnlyWhenAPullRequestComesGoesOrChangesItsState() throws {
        let folder = FileManager.default.temporaryDirectory
        let first = try pullRequest(7), second = try pullRequest(8)
        func followed(_ others: [TaskPullRequest]) -> RailFeed.FollowedPullRequests {
            .init(folder: folder, current: first, others: others)
        }
        XCTAssertEqual(followed([second]), followed([try pullRequest(8, title: "Another title")]))
        XCTAssertNotEqual(followed([second]), followed([]))
        XCTAssertNotEqual(followed([second]), followed([try pullRequest(8, state: .merged)]))
        XCTAssertNotEqual(followed([second]).others, followed([try pullRequest(8, state: nil)]).others)
    }

    func testAskingAgainAfterAProblemDrawsNothingNew() throws {
        let first = try pullRequest(7)
        var before = SessionRailContent.Changes(pullRequest: first)
        before.pullRequestState = .init(url: first.url, folder: FileManager.default.temporaryDirectory)
        var asking = before
        asking.pullRequestState?.isLoading = true
        XCTAssertNotEqual(RailPullRequestParts.drawn(before), RailPullRequestParts.drawn(asking), "the first look shows its ring")
        before.pullRequestState?.problem = .signedOut
        asking.pullRequestState?.problem = .signedOut
        XCTAssertNotEqual(before, asking)
        XCTAssertEqual(RailPullRequestParts.drawn(before), RailPullRequestParts.drawn(asking))
    }

    func testAButtonDrawnForAnEarlierPullRequestDoesNothingToTheNextOne() throws {
        let details = PullRequestDetailCenter(), task = Foundation.UUID()
        let first = try pullRequest(7).url, second = try pullRequest(8).url, folder = FileManager.default.temporaryDirectory
        var pressed: [String] = []
        let actions = RailPullRequestActions(
            refresh: { pressed.append("refresh") }, loadLog: { _ in pressed.append("log") }, closeLog: { _ in pressed.append("close") },
            rerunFailed: { _ in pressed.append("rerun") }, requestMerge: { _ in pressed.append("merge") },
            setAutoFix: { _ in pressed.append("fix") }, draftFix: { _ in pressed.append("draft") }
        ).only { details.isAbout(first, taskID: task) }
        let check = PullRequestDetail.Check(id: "1", name: "test", workflow: nil, bucket: .failing, state: "FAILURE", link: nil,
                                            startedAt: nil, completedAt: nil)
        func press() {
            actions.refresh()
            actions.loadLog(check)
            actions.closeLog(check)
            actions.rerunFailed([check])
            actions.requestMerge(.disableAuto)
            actions.setAutoFix(true)
            actions.draftFix("text")
        }
        details.setState(.init(url: first, folder: folder), for: task)
        press()
        XCTAssertEqual(pressed, ["refresh", "log", "close", "rerun", "merge", "fix", "draft"])
        pressed = []
        details.setState(.init(url: second, folder: folder), for: task)
        press()
        XCTAssertEqual(pressed, ["refresh", "draft"])
    }

    func testTheRunsOfAPullRequestAreAskedOfItsOwnRepository() throws {
        let here = try pullRequest(7).url, elsewhere = try XCTUnwrap(URL(string: "https://github.example.com/team/tool/pull/3"))
        XCTAssertEqual(GitHubPullRequestDetailClient.failedLogArguments(runID: "12", of: here),
                       ["run", "view", "12", "--log-failed", "--repo", "github.com/example-org/yardlet"])
        XCTAssertEqual(GitHubPullRequestDetailClient.rerunArguments(runID: "12", of: elsewhere),
                       ["run", "rerun", "12", "--failed", "--repo", "github.example.com/team/tool"])
        let folder = try XCTUnwrap(URL(string: "https://github.com/example-org"))
        XCTAssertEqual(GitHubPullRequestDetailClient.rerunArguments(runID: "12", of: folder), ["run", "rerun", "12", "--failed"])
    }

    func testWhatIsOnScreenIsToldOnceEachTimeItChanges() async {
        let tasks = ShownTasks(), folder = FileManager.default.temporaryDirectory
        func target(_ id: Foundation.UUID, isWorking: Bool) -> TaskPullRequestTarget {
            .init(taskID: id, workspaceURL: folder, claudeConversation: nil, isWorking: isWorking)
        }
        func until(_ isTrue: () -> Bool) async {
            for _ in 0..<2_000 where !isTrue() { try? await Task.sleep(for: .milliseconds(5)) }
            XCTAssertTrue(isTrue())
        }
        var told: [[TaskPullRequestTarget]] = []
        var reads = 0
        let first = Foundation.UUID(), second = Foundation.UUID()
        tasks.targets = [target(first, isWorking: true)]
        let shown = ShownPullRequests(read: {
            reads += 1
            _ = tasks.others
            return tasks.targets
        }) { told.append($0) }
        shown.follow()
        XCTAssertEqual(told, [[target(first, isWorking: true)]])
        tasks.others += 1
        await until { reads == 2 }
        XCTAssertEqual(told.count, 1)
        tasks.targets = [target(first, isWorking: true), target(second, isWorking: true)]
        await until { told.count == 2 }
        tasks.targets[1] = target(second, isWorking: false)
        await until { told.count == 3 }
        XCTAssertEqual(told.last, [target(first, isWorking: true), target(second, isWorking: false)])
    }

    func testATaskThatLeavesTheScreenIsAskedAboutNoFurther() async throws {
        let links = try [7, 8, 9].map { (number: Int) in
            try XCTUnwrap(TaskPullRequestLink(number: number, url: "https://github.com/example-org/yardlet/pull/\(number)",
                                              repository: "example-org/yardlet"))
        }
        let gitHub = CountingGitHub(), monitor = TaskPullRequestMonitor(), id = Foundation.UUID()
        monitor.lookInterval = .seconds(3_600)
        let target = TaskPullRequestTarget(
            taskID: id, workspaceURL: FileManager.default.temporaryDirectory,
            claudeConversation: .init(taskID: id, providerSessionID: id.uuidString, configDirectory: FileManager.default.temporaryDirectory),
            isWorking: false)
        await gitHub.answer { number in
            if number == "8" { await MainActor.run { _ = monitor.show([]) } }
        }
        monitor.start(TaskPullRequestSources(scanLink: { _, _ in nil }, gitHubBranch: { _ in nil },
                                             gitHub: GitHubPullRequestClient(cli: gitHub), appLinks: { _ in links }))
        await monitor.show([target]).value
        let asked = await gitHub.asked
        XCTAssertEqual(asked.sorted(), ["7", "8"])
        monitor.stop()
    }

    func testPassingChecksAreShownForOnePullRequestOnly() throws {
        var redraws = 0
        let group = RailPullRequestGroup { redraws += 1 }
        let first = try pullRequest(7).url, second = try pullRequest(8).url
        group.parts(of: second).showPassing(true)
        XCTAssertEqual(redraws, 1)
        XCTAssertTrue(group.parts(of: second).showsPassing)
        XCTAssertFalse(group.parts(of: first).showsPassing)
        XCTAssertNil(group.leave())
        XCTAssertTrue(group.parts(of: second).showsPassing)
        group.restore(nil)
        XCTAssertTrue(group.parts(of: second).showsPassing)
        _ = group.leave()
        group.restore(nil)
        XCTAssertFalse(group.parts(of: second).showsPassing)
    }

    func testTheClaudeAppsOwnListIsReadFromItsPackagedFolder() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "other-pull-requests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: home) }
        let sessions = home.appending(
            path: "AppData/Local/Packages/Claude_check/LocalCache/Roaming/Claude/claude-code-sessions/org/사용자",
            directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let id = "8C2F64F6-0FD1-4A6E-8F1C-0A4DE7A7B002", file = sessions.appending(path: "local_one.json")
        func write(_ numbers: [Int]) throws {
            let listed: [[String: Any]] = numbers.map {
                ["prNumber": $0, "url": "https://github.com/example-org/yardlet/pull/\($0)", "repo": "example-org/yardlet"]
            }
            let session: [String: Any] = ["cliSessionId": id, "cwd": "C:\\work", "prs": listed]
            try JSONSerialization.data(withJSONObject: session).write(to: file)
        }
        try write([7, 8])
        let links = ClaudeAppPullRequestLinks(root: ClaudeDesktopSessionCatalog.defaultRoot(home: home))
        let now = Date()
        XCTAssertEqual(links.links(for: id, now: now).map(\.number), [8, 7])
        try write([7, 8, 9])
        XCTAssertEqual(links.links(for: id.lowercased(), now: now.addingTimeInterval(1)).map(\.number), [8, 7])
        XCTAssertEqual(links.links(for: id.lowercased(), now: now.addingTimeInterval(6)).map(\.number), [9, 8, 7])
        XCTAssertEqual(links.links(for: UUID().uuidString, now: now).count, 0)
    }
}
