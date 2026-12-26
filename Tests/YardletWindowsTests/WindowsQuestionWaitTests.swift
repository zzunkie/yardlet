import Foundation
import WindowsFoundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsQuestionWaitTests: XCTestCase {
    func testAQuestionWaitsOnlyForAnotherDialog() {
        XCTAssertTrue(PasswordParts.waitsForAnother(WindowsFoundation.Error(hr: Int32(bitPattern: 0x8000_0019))))
        for code: UInt32 in [0x8000_FFFF, 0x8007_0057, 0x8000_0013] {
            XCTAssertFalse(PasswordParts.waitsForAnother(WindowsFoundation.Error(hr: Int32(bitPattern: code))))
        }
        XCTAssertFalse(PasswordParts.waitsForAnother(CancellationError()))
    }
}
