import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

@MainActor
final class WindowsHarnessSwitchTests: XCTestCase {
    func testAReaderKeepsTheirPlaceWhenAnotherAITakesOver() {
        let before = TranscriptReadingPosition(), after = TranscriptReadingPosition()
        let place = TranscriptReadingBookmark(anchorID: "turn", fraction: 0.25, followsLatest: false)
        before.bookmark = place
        after.bookmark = TranscriptReadingBookmark(anchorID: "old", fraction: 0.5, followsLatest: false)
        after.goOn(from: before)
        XCTAssertEqual(after.bookmark, place)
        XCTAssertEqual(before.bookmark, TranscriptReadingBookmark())
    }
}
