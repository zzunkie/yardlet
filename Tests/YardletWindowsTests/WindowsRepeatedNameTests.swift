import XCTest
@testable import NativeHarnessClient

final class WindowsRepeatedNameTests: XCTestCase {
    private let reducer = CodexTaskReducer()

    func testAPageJoinsAConversationThatNamesATurnTwice() {
        var state = CodexTaskState.empty
        XCTAssertTrue(reducer.applySnapshot(.object([
            "id": .string("thread"), "turns": .array([turn("middle"), turn("middle"), turn("latest")])
        ]), to: &state))
        reducer.mergeTurnPage(page("oldest", "middle", "middle"), prepending: true, into: &state)
        XCTAssertEqual(state.thread?.turns.map(\.id), ["oldest", "middle", "latest"])
        reducer.mergeTurnPage(page("first"), prepending: true, into: &state)
        XCTAssertEqual(state.thread?.turns.map(\.id), ["first", "oldest", "middle", "latest"])
    }

    private func page(_ ids: String...) -> CodexTurnPage {
        CodexTaskDecoder().turnPage(from: .object(["data": .array(ids.map(turn))]))
    }

    private func turn(_ id: String) -> JSONValue {
        .object(["id": .string(id), "status": .string("completed"), "itemsView": .string("full"), "items": .array([])])
    }
}
