import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class DesignSharedMetricsTests: XCTestCase {
    func testTheWritingSizesAreTheSharedOnes() {
        XCTAssertEqual(ParityWritingType.title.rawValue, DesignTypeMetrics.writingTitle)
        XCTAssertEqual(ParityWritingType.section.rawValue, DesignTypeMetrics.writingSection)
        XCTAssertEqual(ParityWritingType.body.rawValue, DesignTypeMetrics.writingBody)
    }
}
