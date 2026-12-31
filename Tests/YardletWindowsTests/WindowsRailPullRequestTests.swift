import Foundation
import XCTest
@testable import NativeHarnessClient

private actor SlowGitHub: GitHubCLIRunning {
    private var held: [CheckedContinuation<Void, Never>] = []
    private var holds = true

    func letGo() {
        holds = false
        held.forEach { $0.resume() }
        held = []
    }

    func run(_ arguments: [String], in directory: URL, timeout: Duration) async throws -> GitHubCLIOutput {
        guard arguments.starts(with: ["pr", "view"]) else { return GitHubCLIOutput(status: 0, output: Data("{}".utf8), errorText: "") }
        if holds { await withCheckedContinuation { held.append($0) } }
        let address = arguments[2], number = address.split(separator: "/").last ?? "0"
        let answer = "{\"number\":\(number),\"url\":\"\(address)\",\"title\":\"Tidy\",\"state\":\"OPEN\"}"
        return GitHubCLIOutput(status: 0, output: Data(answer.utf8), errorText: "")
    }
}

private actor MovingGitHub: GitHubCLIRunning {
    private var head: String
    private var headAfterMerging: String?
    private(set) var merges: [[String]] = []

    init(head: String) { self.head = head }

    func push(_ next: String) { head = next }
    func pushBeforeMerging(_ next: String) { headAfterMerging = next }

    func run(_ arguments: [String], in directory: URL, timeout: Duration) async throws -> GitHubCLIOutput {
        if arguments.starts(with: ["pr", "merge"]) {
            merges.append(arguments)
            guard let next = headAfterMerging else { return GitHubCLIOutput(status: 0, output: Data(), errorText: "") }
            head = next
            return GitHubCLIOutput(status: 1, output: Data(), errorText: "Head branch was modified")
        }
        guard arguments.starts(with: ["pr", "view"]) else { return GitHubCLIOutput(status: 0, output: Data("{}".utf8), errorText: "") }
        let answer = "{\"number\":7,\"url\":\"\(arguments[2])\",\"title\":\"Tidy\",\"state\":\"OPEN\",\"headRefOid\":\"\(head)\"}"
        return GitHubCLIOutput(status: 0, output: Data(answer.utf8), errorText: "")
    }
}

@MainActor
final class WindowsRailPullRequestTests: XCTestCase {
    private func opened(_ github: MovingGitHub) async throws -> (PullRequestDetailCenter, UUID, URL) {
        let center = PullRequestDetailCenter(), task = UUID()
        let url = try XCTUnwrap(URL(string: "https://github.com/example-org/yardlet/pull/7"))
        center.start(GitHubPullRequestDetailClient(cli: github), looking: false)
        center.setState(.init(url: url, folder: FileManager.default.temporaryDirectory), for: task)
        await center.refresh(task)
        return (center, task, url)
    }

    func testOnlyTheCommitThatWasAskedAboutIsMerged() async throws {
        for kind in [PullRequestMergeRequest.Kind.merge(.squash), .enableAuto(.squash)] {
            let github = MovingGitHub(head: "aaaa")
            let (center, task, _) = try await opened(github)
            let asked = try XCTUnwrap(center.state(for: task)?.detail)
            center.requestMerge(taskID: task, kind)
            await github.push("bbbb")
            await center.refresh(task)
            XCTAssertEqual(center.state(for: task)?.detail?.headSHA, "bbbb")
            center.requestMerge(taskID: task, kind, of: asked)
            await center.confirmMerge(taskID: task)
            let refused = await github.merges
            XCTAssertEqual(refused, [])
            XCTAssertNil(center.state(for: task)?.pendingMerge)
            XCTAssertNil(center.state(for: task)?.runningAction)
            XCTAssertEqual(center.state(for: task)?.actionError, PullRequestDetailCenter.changedSinceAsked)

            center.requestMerge(taskID: task, kind)
            XCTAssertNil(center.state(for: task)?.actionError)
            await center.confirmMerge(taskID: task)
            let merges = await github.merges
            XCTAssertEqual(merges.map { Array($0.suffix(2)) }, [["--match-head-commit", "bbbb"]])
        }
    }

    func testACommitGitHubSawFirstIsNamedAsTheReason() async throws {
        let github = MovingGitHub(head: "aaaa")
        let (center, task, _) = try await opened(github)
        await github.pushBeforeMerging("bbbb")
        center.requestMerge(taskID: task, .merge(.squash))
        await center.confirmMerge(taskID: task)
        XCTAssertEqual(center.state(for: task)?.actionError, PullRequestDetailCenter.changedSinceAsked)
    }

    func testAutoMergeIsTurnedOffWhateverTheCommitIs() async throws {
        let github = MovingGitHub(head: "aaaa")
        let (center, task, url) = try await opened(github)
        center.requestMerge(taskID: task, .disableAuto)
        await github.push("bbbb")
        await center.refresh(task)
        await center.confirmMerge(taskID: task)
        let merges = await github.merges
        XCTAssertEqual(merges, [["pr", "merge", url.absoluteString, "--disable-auto"]])
    }

    func testAPullRequestThatChangesWhileItIsReadIsReadToo() async throws {
        let center = PullRequestDetailCenter(), github = SlowGitHub(), task = UUID(), folder = FileManager.default.temporaryDirectory
        let old = try XCTUnwrap(URL(string: "https://github.com/example-org/yardlet/pull/7"))
        let new = try XCTUnwrap(URL(string: "https://github.com/example-org/yardlet/pull/8"))
        center.start(GitHubPullRequestDetailClient(cli: github), looking: false)
        center.setState(.init(url: old, folder: folder), for: task)
        let reading = Task { await center.refresh(task) }
        for _ in 0..<200 where center.state(for: task)?.isLoading != true { try await Task.sleep(for: .milliseconds(5)) }
        center.setState(.init(url: new, folder: folder), for: task)
        await center.refresh(task)
        XCTAssertNil(center.state(for: task)?.detail)
        await github.letGo()
        await reading.value
        XCTAssertEqual(center.state(for: task)?.detail?.url, new)
        XCTAssertEqual(center.state(for: task)?.isLoading, false)
    }

    private func changes(title: String? = "Tidy") throws -> SessionRailContent.Changes {
        let url = try XCTUnwrap(URL(string: "https://github.com/example-org/yardlet/pull/7"))
        var state = PullRequestDetailCenter.TaskState(url: url, folder: FileManager.default.temporaryDirectory)
        if let title {
            let answer = "{\"number\":7,\"url\":\"\(url.absoluteString)\",\"title\":\"\(title)\",\"state\":\"OPEN\"}"
            state.detail = try XCTUnwrap(GitHubPullRequestDetailParser.parse(Data(answer.utf8)))
        }
        return SessionRailContent.Changes(pullRequestState: state)
    }

    func testAskingAgainDrawsNothingNew() throws {
        let before = try changes()
        var asking = before
        asking.pullRequestState?.isLoading = true
        asking.pullRequestState?.lastAsked = Date()
        asking.pullRequestState?.pendingMerge = .disableAuto
        asking.pullRequestState?.pendingHead = "aaaa"
        XCTAssertNotEqual(before, asking)
        XCTAssertEqual(RailPullRequestParts.drawn(before), RailPullRequestParts.drawn(asking))
        XCTAssertNil(RailPullRequestParts.drawn(nil))
    }

    func testAfterNotNowASecondPressTurnsNothingOn() {
        XCTAssertEqual(RailPullRequestParts.Place.notNow.heirs, [.notNow, .refresh, .link])
        XCTAssertEqual(RailPullRequestParts.Place.autoFix.heirs, [.autoFix, .link])
        XCTAssertEqual(RailPullRequestParts.Place.check("lint").heirs, [.check("lint"), .link])
    }

    func testANewAnswerIsDrawn() throws {
        let before = RailPullRequestParts.drawn(try changes())
        XCTAssertNotEqual(before, RailPullRequestParts.drawn(try changes(title: "Tidy more")))
        var running = try changes()
        running.pullRequestState?.runningAction = "rerun"
        XCTAssertNotEqual(before, RailPullRequestParts.drawn(running))
        var log = try changes()
        log.pullRequestState?.logs["1"] = .loading
        XCTAssertNotEqual(before, RailPullRequestParts.drawn(log))
        var first = try changes(title: nil)
        let empty = RailPullRequestParts.drawn(first)
        first.pullRequestState?.isLoading = true
        XCTAssertNotEqual(empty, RailPullRequestParts.drawn(first))
    }
}
