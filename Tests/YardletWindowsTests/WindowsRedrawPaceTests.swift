import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsRedrawPaceTests: XCTestCase {
    func testThePauseGrowsWithTheTimeADrawingTakes() {
        XCTAssertEqual(RedrawPace.pause(after: .milliseconds(2)), .milliseconds(50))
        XCTAssertEqual(RedrawPace.pause(after: .milliseconds(40)), .milliseconds(120))
        XCTAssertEqual(RedrawPace.pause(after: .seconds(2)), .milliseconds(500), "A slow drawing still comes twice a second")
    }

    func testManyChangesInARowAreDrawnOnceMore() async throws {
        let pace = RedrawPace()
        var drawings = 0
        pace.drawSoon { pace.draw { drawings += 1 } }
        XCTAssertEqual(drawings, 1, "The first change is drawn at once")
        for _ in 0..<10 { pace.drawSoon { pace.draw { drawings += 1 } } }
        XCTAssertEqual(drawings, 1)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(drawings, 2)
    }

    func testADrawingAskedForDirectlyReplacesTheWaitingOne() async throws {
        let pace = RedrawPace()
        var drawings = 0
        pace.draw { drawings += 1 }
        pace.drawSoon { pace.draw { drawings += 1 } }
        pace.draw { drawings += 1 }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(drawings, 2)
    }
}
