import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsFilePreviewTests: XCTestCase {
    func testAFilmIsNeverShownLargerThanItIs() {
        let small = FilePreviews.playerSize(of: ImagePixelSize(width: 320, height: 240), in: (900, 700))
        XCTAssertEqual(small.width, 320)
        XCTAssertEqual(small.height, 240)
    }

    func testAFilmShrinksIntoThePageWithItsShape() {
        let wide = FilePreviews.playerSize(of: ImagePixelSize(width: 1920, height: 1080), in: (512, 900))
        XCTAssertEqual(wide.width, 480, accuracy: 0.001)
        XCTAssertEqual(wide.height, 270, accuracy: 0.001)
        let tall = FilePreviews.playerSize(of: ImagePixelSize(width: 1080, height: 1920), in: (900, 512))
        XCTAssertEqual(tall.width, 270, accuracy: 0.001)
        XCTAssertEqual(tall.height, 480, accuracy: 0.001)
    }

    func testSoundHasOneLowPlayer() {
        let broad = FilePreviews.playerSize(of: nil, in: (900, 700))
        XCTAssertEqual(broad.width, 640)
        XCTAssertEqual(broad.height, 160)
        XCTAssertEqual(FilePreviews.playerSize(of: nil, in: (332, 700)).width, 300)
    }
}
