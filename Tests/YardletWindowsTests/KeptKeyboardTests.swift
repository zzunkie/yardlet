import XCTest
@testable import NativeHarnessClient

@MainActor
final class KeptKeyboardTests: XCTestCase {
    func testOnlyAKeyThatStandsAloneFindsAButtonAgain() {
        XCTAssertEqual(KeptKeyboard.single(["stop a", "Stop agent", "stop b", "Stop agent", ""]), ["stop a", "stop b"])
    }
}
