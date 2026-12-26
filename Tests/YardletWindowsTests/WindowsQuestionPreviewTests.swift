import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsQuestionPreviewTests: XCTestCase {
    func testThePreviewGoesUnderItsAnswerWhereTheMacsDoes() {
        XCTAssertTrue(QuestionPreview.isNarrow(360))
        XCTAssertTrue(QuestionPreview.isNarrow(511))
        XCTAssertFalse(QuestionPreview.isNarrow(512))
        XCTAssertFalse(QuestionPreview.isNarrow(720))
    }

    func testOnlyALongCommandScrollsInARequest() {
        let twelve = Array(repeating: "swift test", count: 12).joined(separator: "\n")
        XCTAssertFalse(RequestParts.isLong(twelve))
        XCTAssertTrue(RequestParts.isLong(twelve + "\nswift build"))
        XCTAssertFalse(RequestParts.isLong(String(repeating: "a", count: 2_400)))
        XCTAssertTrue(RequestParts.isLong(String(repeating: "a", count: 2_401)))
    }
}
