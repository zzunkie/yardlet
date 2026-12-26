import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsTaskHeaderTests: XCTestCase {
    private let site = TaskServerPort(port: 5173, processID: 412, processName: "node.exe")
    private let api = TaskServerPort(port: 8080, processID: 977, processName: "")

    func testANarrowHeaderShowsTheFirstServerThenNone() {
        XCTAssertEqual(HeaderServers.Extent.fitting(900), .all)
        XCTAssertEqual(HeaderServers.Extent.fitting(420), .all)
        XCTAssertEqual(HeaderServers.Extent.fitting(419), .first)
        XCTAssertEqual(HeaderServers.Extent.fitting(320), .first)
        XCTAssertEqual(HeaderServers.Extent.fitting(319), .none)
        XCTAssertEqual(HeaderServers.Extent.fitting(0), .none)
    }

    func testEachHeaderButtonSaysWhatPressingItDoes() {
        typealias Kind = HeaderPanelButtons.Kind
        XCTAssertEqual(Kind.allCases, [.find, .rail, .terminal, .sidePanel])
        XCTAssertEqual(Kind.allCases.map { $0.title(isOn: false) },
                       ["Find in chat", "Show session rail", "Show terminal", "Show side panel"].map { L10n.string($0) })
        XCTAssertEqual(Kind.allCases.map { $0.title(isOn: true) },
                       ["Close find", "Hide session rail", "Hide terminal", "Hide side panel"].map { L10n.string($0) })
        XCTAssertEqual(Kind.terminal.name(isOn: true), L10n.string("Terminal"))
        XCTAssertEqual(Kind.find.shortcut(isOn: false), .conversationFind)
        XCTAssertNil(Kind.find.shortcut(isOn: true))
        XCTAssertEqual(Kind.sidePanel.shortcut(isOn: true), .toggleSidePanel)
    }

    func testTheFindButtonOpensAndClosesTheSameFind() {
        let door = ConversationFindDoor()
        var presses: [String] = []
        door.open = { presses.append("open") }
        door.close = { presses.append("close") }
        var changes = 0
        door.onChange = { changes += 1 }
        door.toggle()
        door.show(isOpen: true)
        door.show(isOpen: true)
        door.toggle()
        door.show(isOpen: false)
        XCTAssertEqual(presses, ["open", "close"])
        XCTAssertEqual(changes, 2)
    }

    func testAServerIsNamedByItsAddressAndProcess() {
        XCTAssertEqual(TaskServerWords.line(site), "localhost:5173 · node.exe")
        XCTAssertEqual(TaskServerWords.line(api), "localhost:8080")
        XCTAssertNil(TaskServerWords.others(than: [site]))
        XCTAssertEqual(TaskServerWords.others(than: [site, api]), L10n.format("and %lld more", 1))
        XCTAssertEqual(TaskServerWords.help([site, api]).components(separatedBy: "\n"), [
            "localhost:5173 · node.exe (PID 412)", "localhost:8080 (PID 977)", L10n.string("Opens in this task's browser")
        ])
    }

    private func pullRequest(_ number: Int, title: String? = nil) throws -> TaskPullRequest {
        let url = try XCTUnwrap(URL(string: "https://github.com/example-org/yardlet/pull/\(number)"))
        return TaskPullRequest(number: number, url: url, repository: nil, state: .open, title: title)
    }

    func testANarrowHeaderKeepsTheOtherPullRequestsShort() {
        func fitting(_ width: Double, servers: Int = 0, others: Int, factor: Double = 1) -> HeaderServers.Extent {
            HeaderServers.Extent.fitting(width, servers: servers, otherPullRequests: others, textFactor: factor)
        }
        for width in [0.0, 319, 320, 419, 420, 900] {
            XCTAssertEqual(fitting(width, servers: 2, others: 0), HeaderServers.Extent.fitting(width))
        }
        XCTAssertEqual(fitting(900, servers: 2, others: 7), .all)
        XCTAssertEqual(fitting(532, others: 7), .all)
        XCTAssertEqual(fitting(531, others: 7), .first)
        XCTAssertEqual(fitting(387, others: 7), .none)
        XCTAssertEqual(fitting(531, servers: 1, others: 7), .first)
        XCTAssertEqual(fitting(487, servers: 1, others: 7), .none)
        XCTAssertEqual(fitting(532, others: 7, factor: 1.5), .first)
        XCTAssertEqual(HeaderOtherPullRequests.badgeCount(of: 7, in: .all), 2)
        XCTAssertEqual(HeaderOtherPullRequests.badgeCount(of: 1, in: .all), 1)
        XCTAssertEqual(HeaderOtherPullRequests.badgeCount(of: 7, in: .first), 0)
        XCTAssertEqual(HeaderOtherPullRequests.moreTitle(7, in: .none), "+7")
        XCTAssertEqual(HeaderOtherPullRequests.moreTitle(5, in: .all), L10n.format("and %lld more", 5))
    }

    func testALongTitleLeavesTheStateInTheMenuLine() throws {
        let short = TaskPullRequestBadge(try pullRequest(8, title: "Tidy"))
        XCTAssertEqual(HeaderOtherPullRequests.line(short), short.menuTitle)
        let long = TaskPullRequestBadge(try pullRequest(8, title: String(repeating: "길다", count: 100)))
        let line = HeaderOtherPullRequests.line(long)
        XCTAssertLessThan(line.count, 80)
        XCTAssertTrue(line.hasPrefix("#8 · "))
        XCTAssertTrue(line.hasSuffix("… · " + TaskPullRequestBadge.label(.open)))
    }

    func testThereIsNothingBesideAMissingPullRequest() throws {
        XCTAssertEqual(HeaderPullRequest.Found(nil, others: [try pullRequest(8)]), HeaderPullRequest.Found())
        XCTAssertEqual(HeaderPullRequest.Found(try pullRequest(7), others: [try pullRequest(8)]).others.map(\.number), [8])
    }
}
