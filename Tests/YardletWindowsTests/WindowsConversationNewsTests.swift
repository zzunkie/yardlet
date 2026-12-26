import XCTest
@testable import NativeHarnessClient

final class WindowsConversationNewsTests: XCTestCase {
    private func conversation(_ turns: [String], pending: Set<String> = []) -> ConversationPresentation {
        ConversationPresentation(harness: .codex, turns: turns.map {
            ConversationTurn(id: $0, status: .completed, timing: ConversationTurnTiming())
        }, pendingRequestIDs: pending)
    }

    func testANewMessageIsNewsAndOpeningTheConversationIsNot() {
        var news = ConversationNews()
        XCTAssertFalse(news.arrived(in: conversation(["one", "two"]), threadID: nil))
        XCTAssertFalse(news.arrived(in: conversation(["one", "two"]), threadID: nil))
        XCTAssertTrue(news.arrived(in: conversation(["one", "two", "three"]), threadID: nil))
        XCTAssertFalse(news.arrived(in: conversation(["one", "two", "three"]), threadID: nil))
    }

    func testEarlierTurnsAreNoNews() {
        var news = ConversationNews()
        _ = news.arrived(in: conversation(["three", "four"]), threadID: nil)
        XCTAssertFalse(news.arrived(in: conversation(["one", "two", "three", "four"]), threadID: nil))
    }

    func testARequestThatStartsToWaitIsNewsAndItsAnswerIsNot() {
        var news = ConversationNews()
        _ = news.arrived(in: conversation(["one"]), threadID: nil)
        XCTAssertTrue(news.arrived(in: conversation(["one"], pending: ["first"]), threadID: nil))
        XCTAssertFalse(news.arrived(in: conversation(["one"], pending: ["first"]), threadID: nil))
        XCTAssertTrue(news.arrived(in: conversation(["one"], pending: ["first", "second"]), threadID: nil))
        XCTAssertFalse(news.arrived(in: conversation(["one"], pending: ["second"]), threadID: nil))
        XCTAssertFalse(news.arrived(in: conversation(["one"]), threadID: nil))
    }
}
