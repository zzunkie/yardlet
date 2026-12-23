import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsMemoryTests: XCTestCase {
    func testMemoryIsLowByWhatIsLeft() {
        XCTAssertEqual(WindowsMemory.pressure(available: 8 << 30), .normal)
        XCTAssertEqual(WindowsMemory.pressure(available: 1000 << 20), .normal)
        XCTAssertEqual(WindowsMemory.pressure(available: 999 << 20), .warning)
        XCTAssertEqual(WindowsMemory.pressure(available: 399 << 20), .critical)
        XCTAssertEqual(WindowsMemory.pressure(available: 0), .critical)
    }

    func testWindowsTellsWhatIsLeft() throws {
        let available = try XCTUnwrap(WindowsMemory.availableBytes())
        XCTAssertGreaterThan(available, 0)
        XCTAssertLessThan(available, ProcessInfo.processInfo.physicalMemory)
    }
}
