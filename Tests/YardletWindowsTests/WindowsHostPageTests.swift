import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsHostPageTests: XCTestCase {
    private func turns(_ ids: ClosedRange<Int>, text: String = "") -> [RemoteItem] {
        ids.map { number in
            var item = RemoteItem(id: "i\(number)", turnId: "t\(number)", kind: .assistant)
            item.role = "answer"
            item.text = text
            return item
        }
    }

    private func ids(_ range: ClosedRange<Int>) -> [String] { range.map { "t\($0)" } }

    func testOlderTurnsStayWhenTheNewestPageOverlapsThem() {
        let model = RemoteConversationModel(taskID: "a", harness: .codex, hostName: "Host")
        model.load(turns(21...30), cursor: "t:t21", hasOlder: true)
        XCTAssertFalse(model.prepend(turns(11...20), cursor: "t:t11", hasOlder: true))
        model.load(turns(23...32, text: "new"), cursor: "t:t23", hasOlder: true)
        XCTAssertEqual(model.presentation.turns.map(\.id), ids(11...32))
        XCTAssertEqual(model.cursor, "t:t23", "the host goes on from its own page")
        XCTAssertTrue(model.apply([.upsert(turns(33...33)[0], after: "i32"), .remove("i24")]))
        XCTAssertEqual(model.presentation.turns.map(\.id), ids(11...23) + ids(25...33))

        XCTAssertTrue(model.prepend(turns(13...22), cursor: "t:t13", hasOlder: true), "nothing older came yet")
        XCTAssertEqual(model.presentation.turns.map(\.id), ids(11...23) + ids(25...33))
        XCTAssertFalse(model.prepend(turns(3...12), cursor: "t:t3", hasOlder: true))
        XCTAssertEqual(model.presentation.turns.map(\.id), ids(3...23) + ids(25...33))
    }

    func testAPageThatDoesNotReachTheHeldTurnsStandsAlone() {
        let model = RemoteConversationModel(taskID: "a", harness: .codex, hostName: "Host")
        model.load(turns(1...10), cursor: "t:t1", hasOlder: true)
        model.load(turns(21...30), cursor: "t:t21", hasOlder: true)
        XCTAssertEqual(model.presentation.turns.map(\.id), ids(21...30))
        model.load(turns(25...28), cursor: nil, hasOlder: false)
        XCTAssertEqual(model.presentation.turns.map(\.id), ids(25...28), "the host has nothing older")
    }

    func testAnEmptyAnswerKeepsTheHeldTurnsAndAsksNoMore() {
        var kept = RemoteKeptRuns()
        kept.resume(RemoteConversationItems(turns(1...6)).runs, before: turns(4...8), hasOlder: true)
        XCTAssertEqual(kept.runs.map(\.turnID), ids(1...3))
        XCTAssertFalse(kept.giveWay(to: [], hasOlder: true))
        XCTAssertEqual(kept.runs.map(\.turnID), ids(1...3))
        XCTAssertFalse(kept.giveWay(to: [], hasOlder: false))
        XCTAssertTrue(kept.runs.isEmpty)
    }

    func testAPressedSuggestionOfAHeldTurnIsReadAgain() {
        let model = RemoteConversationModel(taskID: "a", harness: .codex, hostName: "Host")
        var old = turns(1...30)
        old[4].suggestionId = "s"
        model.load(Array(old[0...19]), cursor: "t:t1", hasOlder: true)
        model.load(Array(old[14...29]), cursor: "t:t15", hasOlder: true)
        XCTAssertFalse(model.wantsKeptAgain(), "an open suggestion alone costs nothing")
        model.pressed(suggestion: "s")
        XCTAssertTrue(model.wantsKeptAgain())
        XCTAssertTrue(model.prepend(Array(old[7...13]), cursor: "t:t8", hasOlder: true))
        XCTAssertTrue(model.wantsKeptAgain(), "its turn wasn't among these")
        old[4].suggestionState = "started"
        XCTAssertTrue(model.prepend(Array(old[2...6]), cursor: "t:t3", hasOlder: true))
        XCTAssertFalse(model.wantsKeptAgain())
        XCTAssertEqual(model.suggestions["s"]?.suggestionState, "started")
        XCTAssertEqual(model.presentation.turns.map(\.id), ids(1...30))
    }

    func testAHeldTurnThatWasStillWorkingIsReadAgain() {
        let model = RemoteConversationModel(taskID: "a", harness: .codex, hostName: "Host")
        var old = turns(1...30)
        old[4].status = "running"
        model.load(Array(old[0...19]), cursor: "t:t1", hasOlder: true)
        XCTAssertFalse(model.wantsKeptAgain(), "the host tells its changes")
        model.load(Array(old[14...29]), cursor: "t:t15", hasOlder: true)
        XCTAssertTrue(model.wantsKeptAgain())
        old[4].status = "completed"
        model.prepend(Array(old[2...13]), cursor: "t:t3", hasOlder: true)
        XCTAssertFalse(model.wantsKeptAgain())
    }
}
