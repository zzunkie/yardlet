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

@MainActor
final class WindowsRailPullRequestTests: XCTestCase {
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
        XCTAssertNotEqual(before, asking)
        XCTAssertEqual(RailPullRequestParts.drawn(before), RailPullRequestParts.drawn(asking))
        XCTAssertNil(RailPullRequestParts.drawn(nil))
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
