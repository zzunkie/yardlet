import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsOtherPullRequestsTests: XCTestCase {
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
