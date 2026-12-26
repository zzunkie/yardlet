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

    func testTheEditorTakesOnlyWordsThatDifferAndNeverOverUnheardLetters() {
        XCTAssertFalse(YardletInstructionsSettings.replaces("one\ntwo", heard: "one\ntwo", with: "one\r\ntwo"),
                       "a file written with Windows line ends is the same text")
        XCTAssertTrue(YardletInstructionsSettings.replaces("one", heard: "one", with: "two"))
        XCTAssertTrue(YardletInstructionsSettings.replaces("", heard: "", with: "one"))
        XCTAssertFalse(YardletInstructionsSettings.replaces("one!", heard: "one", with: "one"),
                       "a letter just typed is not taken back")
        XCTAssertFalse(YardletInstructionsSettings.replaces("one!", heard: "one", with: "two"))
    }
}
