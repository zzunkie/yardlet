import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class RemoteHostWaitsTests: XCTestCase {
    private func setting(_ id: String, _ value: String, role: String? = nil) -> RemoteSetting {
        RemoteSetting(id: id, name: id, value: value,
                      choices: ["a", "b", "c"].map { RemoteSetting.Choice(value: $0, name: $0) }, role: role)
    }

    func testAPressWaitsForItsAnswerAndThenForTheChange() throws {
        var asks = RemotePressedAsks()
        let first = try XCTUnwrap(asks.begin("row", mark: "1"))
        XCTAssertTrue(asks.waits("row", mark: "2"), "not answered yet, whatever changed meanwhile")
        XCTAssertNil(asks.begin("row", mark: "1"))
        XCTAssertFalse(asks.isLate("row", mark: "1"))
        asks.late("row", first)
        XCTAssertTrue(asks.isLate("row", mark: "1"))
        asks.take("row", first)
        XCTAssertTrue(asks.waits("row", mark: "1"))
        XCTAssertFalse(asks.waits("row", mark: "2"), "the change has come")
        let second = try XCTUnwrap(asks.begin("row", mark: "2"))
        asks.end("row", first)
        XCTAssertTrue(asks.waits("row", mark: "2"), "an older end leaves the newer press")
        asks.end("row", second)
        XCTAssertFalse(asks.waits("row", mark: "2"))
    }

    func testTheLastOfSeveralPicksIsShownUntilItsAnswer() {
        var picks = RemoteSettingPicks()
        let old = [setting("model", "a"), setting("effort", "a")], next = [setting("model", "b"), setting("effort", "a")]
        let first = picks.pick("model", "b"), second = picks.pick("model", "c")
        XCTAssertEqual(picks.shown(over: old).map(\.value), ["c", "a"])
        XCTAssertEqual(picks.end(first, isTaken: true, before: old, after: next), .passed)
        XCTAssertEqual(picks.shown(over: next).map(\.value), ["c", "a"], "neither the first answer nor an event moves the chip")
        XCTAssertEqual(picks.end(second, isTaken: true, before: next, after: [setting("model", "c")]), .holds)
        XCTAssertTrue(picks.isEmpty)
    }

    func testARefusedPickIsTakenBackAndAnUnchangedOneIsTold() {
        var picks = RemoteSettingPicks()
        let held = [setting("model", "a")]
        let refused = picks.pick("model", "b")
        XCTAssertEqual(picks.end(refused, isTaken: false, before: held, after: held), .refused)
        XCTAssertEqual(picks.shown(over: held), held)
        let lost = picks.pick("model", "b")
        XCTAssertEqual(picks.end(lost, isTaken: true, before: held, after: held), .unchanged)
        let other = picks.pick("model", "b")
        XCTAssertEqual(picks.end(other, isTaken: true, before: held, after: [setting("model", "c")]), .holds,
                       "a host may keep the choice under another name")
    }

    func testAPickThatIsNotAmongTheChoicesIsNotShown() {
        XCTAssertEqual(RemoteSettingPicks.lay(["model": "z"], over: [setting("model", "a")]).map(\.value), ["a"])
    }

    func testWhatWasAskedOfAPullRequestIsShownOnItsCard() {
        var changes = SessionRailContent.Changes()
        changes.pullRequestState = .init(url: URL(string: "https://example.com/pull/1")!, folder: URL(filePath: "/"),
                                         repository: "a/b")
        changes.asksAboutAutoFix = true
        var other = changes
        RemoteRailProjection.showAsked(["stopAgent:x", "loadLog:1"], in: &other)
        XCTAssertEqual(other, changes)
        RemoteRailProjection.showAsked(["setAutoFix:true"], in: &changes)
        XCTAssertEqual(changes.pullRequestState?.runningAction, RemoteRailProjection.askedAction)
        XCTAssertEqual(changes.autoFix?.choice, .on)
        XCTAssertFalse(changes.asksAboutAutoFix)
    }
}
