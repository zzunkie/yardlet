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
}
