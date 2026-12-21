import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsInstructionsTextTests: XCTestCase {
    func testTheEditorsLineEndingsAreSavedAsNewlines() {
        XCTAssertEqual(YardletInstructionsSettings.normalizedNewlines("one\rtwo\r\nthree\nfour\r"),
                       "one\ntwo\nthree\nfour\n")
        XCTAssertEqual(YardletInstructionsSettings.normalizedNewlines("\r\r\n\n"), "\n\n\n")
        XCTAssertEqual(YardletInstructionsSettings.normalizedNewlines("plain"), "plain")
    }
}
