import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsPageShotTests: XCTestCase {
    private func metrics(pageX: Double = 0, pageY: Double = 30, wide: Double = 954.6666870117188, tall: Double = 605.3333740234375,
                         ratio: Double = 1.5, pinched: Double = 1) -> String {
        """
        {"visualViewport":{"clientWidth":\(Int((wide * ratio).rounded())),"clientHeight":\(Int((tall * ratio).rounded()))},\
        "cssVisualViewport":{"pageX":\(pageX),"pageY":\(pageY),"clientWidth":\(wide),"clientHeight":\(tall),"scale":\(pinched),"zoom":1}}
        """
    }

    private func params(x: Double, y: Double, width: Double, height: Double, scale: Double = 1 / 1.5, format: String = "png",
                        more: String = "") -> String {
        #"{"format":"\#(format)"\#(more),"clip":{"x":\#(x),"y":\#(y),"width":\#(width),"height":\#(height),"scale":\#(scale)}}"#
    }

    func testThePictureOfWhatIsSeenIsCutFromTheWholeOne() throws {
        let shot = try XCTUnwrap(WebPageShot(params(x: 0, y: 30, width: 954.6666870117188, height: 605.3333740234375)))
        let part = try XCTUnwrap(shot.part(ofPageWith: metrics()))
        XCTAssertEqual([part.width, part.height], [955, 605], "The size the browser itself would give")
        let (scaled, bounds) = try XCTUnwrap(WebPageShot.bounds(of: part, in: (1_455, 908)))
        XCTAssertEqual([scaled.width, scaled.height], [970, 605])
        XCTAssertEqual([bounds.x, bounds.y, bounds.width, bounds.height], [0, 0, 955, 605], "Without the scroll bar")
        let element = try XCTUnwrap(WebPageShot(params(x: 20, y: 60, width: 200.4, height: 90.6))?.part(ofPageWith: metrics()))
        let cut = try XCTUnwrap(WebPageShot.bounds(of: element, in: (1_455, 908))).bounds
        XCTAssertEqual([cut.x, cut.y, cut.width, cut.height], [20, 30, 200, 91])
        XCTAssertTrue(shot.whole.contains("png"))
        XCTAssertFalse(shot.whole.contains("clip"), "Only a picture of the whole view leaves the page as it is")
    }

    func testWhatIsNotAllInViewIsLeftToTheBrowser() throws {
        let long = try XCTUnwrap(WebPageShot(params(x: 0, y: 0, width: 954, height: 3_040, more: #","captureBeyondViewport":true"#)))
        XCTAssertNil(long.part(ofPageWith: metrics(pageY: 0)))
        let below = try XCTUnwrap(WebPageShot(params(x: 0, y: 700, width: 100, height: 100)))
        XCTAssertNil(below.part(ofPageWith: metrics()))
        let seen = try XCTUnwrap(WebPageShot(params(x: 0, y: 30, width: 100, height: 100)))
        XCTAssertNil(seen.part(ofPageWith: metrics(pinched: 2)))
        XCTAssertNil(seen.part(ofPageWith: ""))
        XCTAssertNil(WebPageShot(#"{"format":"png"}"#), "A picture without a part changes nothing on the page")
        XCTAssertNil(WebPageShot(params(x: 0, y: 0, width: 10, height: 10, scale: 2)))
        XCTAssertNil(WebPageShot(params(x: 0, y: 0, width: 10, height: 10, format: "webp")))
        XCTAssertNil(WebPageShot(params(x: 0, y: 0, width: 10, height: 10, more: #","fromSurface":false"#)))
    }

    func testAPictureIsReducedAndCut() async throws {
        let wide = 300, tall = 150
        var bytes = [UInt8](repeating: 255, count: wide * tall * 4)
        for y in 0..<tall {
            for x in 0..<wide where x >= 150 {
                let at = (y * wide + x) * 4
                (bytes[at], bytes[at + 1], bytes[at + 2]) = (0, 0, 255)
            }
        }
        let png = try await WindowsPixels(bytes: bytes, width: wide, height: tall).png()
        let whole = #"{"data":""# + (try XCTUnwrap(png)).base64EncodedString() + #""}"#
        for format in ["png", "jpeg"] {
            let shot = try XCTUnwrap(WebPageShot(params(x: 90, y: 0, width: 100, height: 100, format: format)))
            let part = try XCTUnwrap(shot.part(ofPageWith: metrics(pageY: 0, wide: 200, tall: 100)))
            let answered = await shot.answer(part, from: whole)
            let answer = try JSONDecoder().decode(JSONValue.self, from: Data(try XCTUnwrap(answered).utf8))
            let picture = try XCTUnwrap(answer["data"]?.stringValue.flatMap { Data(base64Encoded: $0) })
            let drawn = try await WindowsPixels.upright(picture)
            let pixels = try XCTUnwrap(drawn)
            XCTAssertEqual([pixels.width, pixels.height], [100, 100])
            let left = (50 * 100 + 4) * 4, right = (50 * 100 + 60) * 4
            XCTAssertGreaterThan(pixels.bytes[left], 200, format)
            XCTAssertLessThan(pixels.bytes[right], 60, format)
            XCTAssertGreaterThan(pixels.bytes[right + 2], 200, format)
        }
        let broken = await WebPageShot(params(x: 0, y: 0, width: 10, height: 10))?
            .answer(WebPageShot.Part(scale: 1, x: 0, y: 0, width: 10, height: 10), from: #"{"data":"AAAA"}"#)
        XCTAssertNil(broken ?? nil)
    }
}
