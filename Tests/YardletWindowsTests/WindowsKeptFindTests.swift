import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsKeptFindTests: XCTestCase {
    private func source(_ words: [String], earlier: ConversationEarlierTurns = .none) -> ConversationFindSource {
        var presentation = ConversationPresentation(harness: .codex, turns: words.enumerated().map { index, text in
            ConversationTurn(id: "turn \(index)", status: .completed, timing: ConversationTurnTiming(), answers: [
                ConversationItem(id: "answer \(index)", kind: .answer(text: text, isStreaming: false), phase: .completed,
                                 source: .transcript(TranscriptEntry(content: .plan(text))))
            ])
        })
        presentation.earlier = earlier
        return .conversation(presentation)
    }

    func testNothingFoundSaysWhenOnlyThePartReadWasSearched() async {
        let find = ConversationFindModel(), part = L10n.string("0 results in the loaded messages")
        find.debounce = .zero
        find.open()
        find.updateSource(source(["one apple"], earlier: .provider(cursor: "older")))
        find.query = "pear"
        await find.waitForSearch()
        XCTAssertEqual(find.statusText, part)
        find.updateSource(source(["one pear", "one apple"], earlier: .provider(cursor: "oldest")))
        await find.waitForSearch()
        XCTAssertEqual(find.result?.matches.count, 1)
        XCTAssertNotEqual(find.statusText, part)
        find.updateSource(source(["one apple"]))
        await find.waitForSearch()
        XCTAssertEqual(find.statusText, L10n.string("0 results"))
    }

    func testAnOpenFindComesBackAtItsMatchAfterItsConversationWasLetGo() async {
        let find = ConversationFindModel(), found = source(["one apple", "two apple", "three apple"])
        find.debounce = .zero
        find.open()
        find.updateSource(found)
        find.query = "apple"
        await find.waitForSearch()
        find.next()
        XCTAssertEqual(find.activeIndex, 1)
        let scroll = find.scrollRequest

        find.letSourceGo()
        XCTAssertTrue(find.isPresented)
        find.updateSource(found)
        await find.waitForSearch()
        XCTAssertEqual(find.result?.matches.count, 3)
        XCTAssertEqual(find.activeIndex, 1)
        XCTAssertEqual(find.scrollRequest, scroll)
    }

    func testAPageAnswersOnlyTheTextItWasAskedFor() {
        let found = BrowserFindResult(matches: 5, activeMatch: 1, isFinal: true, text: "ab", matchesCase: false)
        XCTAssertTrue(found.answers("ab", matchCase: false))
        XCTAssertFalse(found.answers("ab", matchCase: true))
        XCTAssertFalse(found.answers("abc", matchCase: false))
        XCTAssertFalse(found.answers("", matchCase: false))
        let empty = BrowserFindResult(matches: 0, activeMatch: 0, isFinal: true, text: "", matchesCase: false)
        XCTAssertFalse(empty.answers("", matchCase: false))
    }

    func testASearchCutOffByLeavingRunsOnReturn() async {
        let find = ConversationFindModel(), found = source(["one apple"])
        find.debounce = .seconds(60)
        find.open()
        find.updateSource(found)
        find.query = "apple"
        find.letSourceGo()
        XCTAssertFalse(find.isSearching)
        find.debounce = .zero
        find.updateSource(found)
        await find.waitForSearch()
        XCTAssertEqual(find.result?.matches.count, 1)
    }
}
