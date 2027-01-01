import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsConversationMarksTests: XCTestCase {
    private let entry = TranscriptEntry(id: UUID(), createdAt: Date(timeIntervalSince1970: 0), content: .user(text: ""))

    override func tearDown() async throws {
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
    }

    private func item(_ id: String, _ kind: ConversationItemKind, from sender: TaskMessage? = nil) -> ConversationItem {
        ConversationItem(id: id, kind: kind, phase: .completed, source: .transcript(entry), taskMessage: sender)
    }

    private func message(_ id: String, from sender: TaskMessage? = nil) -> ConversationItem {
        item(id, .userMessage(text: "Message \(id)", images: []), from: sender)
    }

    private func turn(_ id: String, _ prompt: [ConversationItem]) -> ConversationTurn {
        ConversationTurn(id: id, status: .completed, timing: ConversationTurnTiming(), prompt: prompt, work: [],
                         answers: [item("answer \(id)", .answer(text: "Done", isStreaming: false))])
    }

    private func turns(_ numbers: Range<Int>) -> [ConversationTurn] {
        numbers.map { turn("t\($0)", [message("m\($0)")]) }
    }

    private func placed(_ feed: inout ConversationMarkFeed, _ numbers: Range<Int>, height: CGFloat = 1_000) {
        for number in numbers { feed.place(.init(height: height, spans: ["m\(number)": 0...50]), of: "t\(number)") }
    }

    func testARowKnowsWhereItsMessagesStand() throws {
        let row = try XCTUnwrap(ConversationMarkFeed.Row([40, 0, 100, 30], lead: -5, spacing: 10, height: 215,
                                                         messages: [("a", 0), ("b", 3)]))
        XCTAssertEqual(row.height, 215)
        XCTAssertEqual(row.spans, ["a": -5...35, "b": 155...185])
    }

    func testARowNotLaidOutYetTellsNoPlaces() {
        XCTAssertNil(ConversationMarkFeed.Row([0], lead: 0, spacing: 10, height: 200, messages: [("a", 0)]))
        XCTAssertNil(ConversationMarkFeed.Row([40], lead: 0, spacing: 10, height: 0, messages: [("a", 0)]))
        XCTAssertNil(ConversationMarkFeed.Row([40], lead: 0, spacing: 10, height: 60, messages: [("a", 1)]))
    }

    func testTheLastMessageAboveTheViewIsPinnedUntilOneIsInView() {
        var feed = ConversationMarkFeed()
        feed.update(rows: turns(0..<4))
        placed(&feed, 0..<4)
        feed.read(below: "t0", by: -24, viewport: 600, atEnd: false)
        XCTAssertNil(feed.pinned)
        XCTAssertEqual(feed.active, 0)
        feed.read(below: "t0", by: 300, viewport: 600, atEnd: false)
        XCTAssertEqual(feed.pinned?.id, "m0")
        feed.read(below: "t0", by: 900, viewport: 600, atEnd: false)
        XCTAssertNil(feed.pinned)
        XCTAssertEqual(feed.active, 1)
        feed.read(below: "t0", by: 1_100, viewport: 600, atEnd: false)
        XCTAssertEqual(feed.pinned?.id, "m1")
    }

    func testRowsNeverDrawnNeedNoHeight() {
        var feed = ConversationMarkFeed()
        feed.update(rows: turns(0..<2_000))
        placed(&feed, 1_500..<1_510)
        feed.read(below: "t1500", by: 2_300, viewport: 600, atEnd: false)
        XCTAssertEqual(feed.pinned?.id, "m1502")
        XCTAssertEqual(feed.active, 1_502)
    }

    func testOlderTurnsArriveAboveWithoutAnotherReading() {
        var feed = ConversationMarkFeed()
        feed.update(rows: turns(10..<20))
        placed(&feed, 10..<20)
        feed.read(below: "t10", by: 2_300, viewport: 600, atEnd: false)
        XCTAssertEqual(feed.active, 2)
        XCTAssertTrue(feed.update(rows: turns(0..<20)))
        feed.read(below: "t10", by: 2_300, viewport: 600, atEnd: false)
        XCTAssertEqual(feed.pinned?.id, "m12")
        XCTAssertEqual(feed.active, 12)
    }

    func testAMessageThatLeftItsRowIsReadAtTheRowsTop() {
        var feed = ConversationMarkFeed()
        feed.update(rows: turns(0..<2))
        placed(&feed, 0..<2)
        feed.place(.init(height: 1_000), of: "t0")
        feed.read(below: "t0", by: 10, viewport: 600, atEnd: false)
        XCTAssertEqual(feed.pinned?.id, "m0")
    }

    func testATaskMessageIsMarkedButNeverPinned() {
        var feed = ConversationMarkFeed()
        let told = TaskMessage(senderID: UUID().uuidString, senderName: "Copy", body: "Done")
        feed.update(rows: [turn("t0", [message("m0")]), turn("t1", [message("m1", from: told)])])
        placed(&feed, 0..<2)
        feed.read(below: "t0", by: 1_200, viewport: 600, atEnd: false)
        XCTAssertEqual(feed.marks.count, 2)
        XCTAssertEqual(feed.pinned?.id, "m0")
    }

    func testAnEmptiedConversationHasNothingToShow() {
        var feed = ConversationMarkFeed()
        feed.update(rows: turns(0..<2))
        placed(&feed, 0..<2)
        feed.read(below: "t0", by: 300, viewport: 600, atEnd: false)
        feed.update(rows: [])
        XCTAssertNil(feed.pinned)
        XCTAssertNil(feed.active)
        XCTAssertTrue(feed.marks.isEmpty)
    }

    func testTheListDrawsOnlyTheRowsInViewAndAFewBeside() {
        let rows = ConversationMarkRows(count: 2_000, hasMore: true, rowHeight: 30)
        XCTAssertEqual(rows.total, 2_001)
        XCTAssertEqual(rows.height, 2_001 * 30 + 14)
        XCTAssertEqual([rows.place(of: 0), rows.index(at: 0), rows.place(of: ConversationMarkKeyboard.more)], [1, -1, 0])
        XCTAssertEqual(rows.drawn(from: 0, viewport: 300), 0..<12)
        XCTAssertEqual(rows.drawn(from: 3_007, viewport: 300), 98..<112)
        XCTAssertEqual(rows.drawn(from: rows.height - 300, viewport: 300).upperBound, 2_001)
        XCTAssertTrue(ConversationMarkRows().drawn(from: 0, viewport: 300).isEmpty)
    }

    func testTheListOpensAroundTheMessageInView() {
        let rows = ConversationMarkRows(count: 100, hasMore: false, rowHeight: 30)
        XCTAssertEqual(rows.offset(centering: 0, viewport: 300), 0)
        XCTAssertEqual(rows.offset(centering: 50, viewport: 300), 7 + 50 * 30 + 15 - 150)
        XCTAssertEqual(rows.offset(centering: 99, viewport: 300), rows.height - 300)
        XCTAssertEqual(ConversationMarkRows(count: 2).offset(centering: 1, viewport: 300), 0)
    }

    func testAChosenMessageStaysChosenWhenOlderOnesArrive() {
        let all = ConversationMarkIndex(rows: turns(0..<30)).marks
        let old = Array(all[10...])
        XCTAssertEqual(ConversationMarkRows.added(above: old, in: all), 10)
        XCTAssertEqual(ConversationMarkRows.added(above: [], in: all), 0)
        XCTAssertEqual(ConversationMarkRows.moved(3, by: 10, of: 30), 13)
        XCTAssertEqual(ConversationMarkRows.moved(ConversationMarkKeyboard.more, by: 10, of: 30), ConversationMarkKeyboard.more)
        XCTAssertNil(ConversationMarkRows.moved(25, by: 10, of: 30))
        XCTAssertNil(ConversationMarkRows.moved(nil, by: 10, of: 30))
    }

    func testTheListFitsNarrowAndLowPlaces() {
        let plain = WindowsTextScale(), large = WindowsTextScale(factor: 2)
        let wide = ConversationMarkRoom(width: 1_000, height: 800), narrow = ConversationMarkRoom(width: 300, height: 120)
        XCTAssertEqual([wide.leading, narrow.leading], [10, 4])
        XCTAssertEqual(wide.listWidth(plain), 330)
        XCTAssertGreaterThan(wide.listWidth(large), 330)
        XCTAssertEqual(narrow.listWidth(large), 300 - 4 - 30 - 10 - 12)
        XCTAssertEqual(wide.listHeight(rowHeight: 30, clearance: 48), 704)
        XCTAssertEqual(narrow.listHeight(rowHeight: 30, clearance: 48), 90)
        XCTAssertLessThanOrEqual(narrow.listHeight(rowHeight: 50, clearance: 80), narrow.height)
        XCTAssertEqual(ConversationMarkMenu.rowHeight(plain), 30)
    }

    func testThePinnedLineGrowsWithTheTextAndAJumpStaysClearOfIt() {
        let plain = WindowsTextScale(), large = WindowsTextScale(factor: 2)
        XCTAssertEqual(ConversationPinnedMessage.height(plain), 32)
        XCTAssertEqual(ConversationPinnedMessage.clearance(plain), 48)
        XCTAssertGreaterThanOrEqual(ConversationPinnedMessage.height(large), large.size(13) * 4 / 3)
        XCTAssertEqual(ConversationPinnedMessage.clearance(large), ConversationPinnedMessage.height(large) + 16)
    }
}
