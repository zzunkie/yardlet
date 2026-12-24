import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsRailPullRequestTests: XCTestCase {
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
