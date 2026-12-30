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
        let barred = try XCTUnwrap(WebPageShot(params(x: 0, y: 30, width: 970, height: 605.3333740234375))?.part(ofPageWith: metrics()))
        let withBar = try XCTUnwrap(WebPageShot.bounds(of: barred, in: (1_455, 908))).bounds
        XCTAssertEqual([withBar.x, withBar.y, withBar.width, withBar.height], [0, 0, 970, 605], "With the scroll bar")
        let element = try XCTUnwrap(WebPageShot(params(x: 20, y: 60, width: 200.4, height: 90.6))?.part(ofPageWith: metrics()))
        let cut = try XCTUnwrap(WebPageShot.bounds(of: element, in: (1_455, 908))).bounds
        XCTAssertEqual([cut.x, cut.y, cut.width, cut.height], [20, 30, 200, 91])
        XCTAssertTrue(shot.whole.contains("png"))
        XCTAssertFalse(shot.whole.contains("clip"), "Only a picture of the whole view leaves the page as it is")
    }

    func testWhatIsNotAllInViewIsLeftToTheBrowser() throws {
        let long = try XCTUnwrap(WebPageShot(params(x: 0, y: 0, width: 954, height: 3_040, more: #","captureBeyondViewport":true"#)))
        XCTAssertNil(long.part(ofPageWith: metrics(pageY: 0)))
        let little = try XCTUnwrap(WebPageShot(params(x: 0, y: 0, width: 954, height: 620, more: #","captureBeyondViewport":true"#)))
        XCTAssertNil(little.part(ofPageWith: metrics(pageY: 0)), "A page a little longer than the view has no scroll bar there")
        XCTAssertNil(WebPageShot(params(x: 20, y: 30, width: 950, height: 100))?.part(ofPageWith: metrics()))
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

    func testAZoomedPageIsCutFromWhatIsSeen() throws {
        let whole = (width: 1_432, height: 908)
        for (percent, wide, tall) in [(110, 868.0, 551.0), (150, 637.0, 404.0), (200, 478.0, 303.0), (80, 1_194.0, 757.0)] {
            let seen = try XCTUnwrap(WebPageShot.Seen(width: 954.6666870117188, height: 605.3333740234375, displayScale: 1.5,
                                                      zoomPercent: percent, emulation: nil))
            XCTAssertTrue(seen.isWhole(whole))
            let page = metrics(wide: wide, tall: tall)
            let shot = try XCTUnwrap(WebPageShot(params(x: 0, y: 30, width: wide, height: tall)))
            let part = try XCTUnwrap(shot.part(ofPageWith: page, seen: seen))
            let cut = try XCTUnwrap(WebPageShot.bounds(of: part, in: whole))
            XCTAssertEqual([cut.bounds.width, cut.bounds.height], [UInt32(wide), UInt32(tall)], "\(percent)")
            let element = try XCTUnwrap(WebPageShot(params(x: 100, y: 80, width: 200, height: 90))?.part(ofPageWith: page, seen: seen))
            let box = try XCTUnwrap(WebPageShot.bounds(of: element, in: whole)).bounds
            XCTAssertEqual([box.x, box.y, box.width, box.height], [100, 50, 200, 90], "\(percent)")
        }
        let small = try XCTUnwrap(WebPageShot.Seen(width: 954, height: 605, displayScale: 1.5, zoomPercent: 50, emulation: nil))
        XCTAssertNil(WebPageShot(params(x: 0, y: 30, width: 10, height: 10))?.part(ofPageWith: metrics(wide: 1_908, tall: 1_210), seen: small),
                     "A picture is never enlarged")
        XCTAssertFalse(small.isWhole((954, 605)))
    }

    func testAPictureWithoutAPartIsTheWholeZoomedView() throws {
        let asked = #"{"format":"jpeg","quality":60}"#
        let shot = try XCTUnwrap(WebPageShot(asked, ofWholeView: true))
        for (percent, wide, tall, size) in [(125, 749.0, 485.0, [1_146, 728]), (110, 853, 551, [1_302, 827]), (500, 176, 122, [287, 183])] {
            let seen = try XCTUnwrap(WebPageShot.Seen(width: 954.6666870117188, height: 605.3333740234375, displayScale: 1.5,
                                                      zoomPercent: percent, emulation: nil))
            let part = try XCTUnwrap(shot.part(ofPageWith: metrics(wide: wide, tall: tall), seen: seen))
            let cut = try XCTUnwrap(WebPageShot.bounds(of: part, in: (1_432, 908))).bounds
            XCTAssertEqual([Int(cut.x), Int(cut.y), Int(cut.width), Int(cut.height)], [0, 0] + size, "\(percent), with its scroll bar")
        }
        let small = try XCTUnwrap(WebPageShot.Seen(width: 954, height: 605, displayScale: 1.5, zoomPercent: 80, emulation: nil))
        XCTAssertNil(shot.part(ofPageWith: metrics(wide: 1_178, tall: 757), seen: small), "A picture is never enlarged")
        XCTAssertNil(shot.part(ofPageWith: metrics()), "Only of a view whose size is known")
        XCTAssertNil(WebPageShot(asked))
        XCTAssertNil(WebPageShot(#"{"captureBeyondViewport":true}"#, ofWholeView: true))
    }

    func testALayoutHoldEndsWithAnyOtherSize() {
        let set = "Emulation.setDeviceMetricsOverride", clear = "Emulation.clearDeviceMetricsOverride"
        XCTAssertEqual(WebPageCoverRule.layout(set, isHeld: false, holdsLayout: true), .hold)
        XCTAssertEqual(WebPageCoverRule.layout(set, isHeld: true, holdsLayout: false), .release, "A size was picked during the picture")
        XCTAssertEqual(WebPageCoverRule.layout(clear, isHeld: true, holdsLayout: false), .release)
        XCTAssertEqual(WebPageCoverRule.layout(set, isHeld: false, holdsLayout: false), .other)
        XCTAssertEqual(WebPageCoverRule.layout(clear, isHeld: false, holdsLayout: false), .other)
        XCTAssertEqual(WebPageCoverRule.layout("Page.reload", isHeld: true, holdsLayout: false), .other)
    }

    @MainActor
    func testAHiddenSecretIsKnownFromTheScriptsThatHideIt() throws {
        func params(_ script: String) throws -> String {
            String(decoding: try JSONEncoder().encode(JSONValue.object(["expression": .string(script)])), as: UTF8.self)
        }
        for script in [CredentialText.coverScript, BrowserElementPicker.hideTypedValues] {
            XCTAssertTrue(WebPageHiddenText.hides(try params(script)))
            XCTAssertFalse(WebPageHiddenText.shows(try params(script)))
        }
        for script in ["window.__yardletKeyCover?.release()", BrowserElementPicker.showTypedValuesScript] {
            XCTAssertTrue(WebPageHiddenText.shows(try params(script)))
            XCTAssertFalse(WebPageHiddenText.hides(try params(script)))
        }
        var hidden = WebPageHiddenText()
        hidden.hid(#"{"result":{"type":"number","value":0}}"#)
        XCTAssertFalse(hidden.isAny, "The page shows no secret")
        hidden.hid(#"{"result":{"type":"number","value":2}}"#)
        hidden.hid(#"{"result":{"type":"number","value":1}}"#)
        hidden.showed()
        XCTAssertTrue(hidden.isAny, "Another frame still hides one")
        hidden.showed()
        hidden.showed()
        XCTAssertEqual(hidden, WebPageHiddenText())
    }

    func testAPageAtAnotherScreenSizeIsCutOnlyWhenItIsDrawnAsItIs() {
        func seen(_ emulation: String, width: Double = 768) -> WebPageShot.Seen? {
            WebPageShot.Seen(width: width, height: 1_024, displayScale: 1.5, zoomPercent: 150, emulation: WebPageShot.Emulation(emulation))
        }
        let tablet = #"{"width":768,"height":1024,"deviceScaleFactor":0,"mobile":false}"#
        XCTAssertEqual(seen(tablet)?.pixelsPerPoint, 1.5, "The screen size takes the place of the zoom")
        XCTAssertNil(seen(tablet, width: 640), "The panel hasn't followed yet")
        XCTAssertNil(seen(#"{"width":768,"height":1024,"deviceScaleFactor":2,"mobile":true}"#))
        XCTAssertNil(seen(#"{"width":768,"height":1024,"deviceScaleFactor":0,"mobile":false,"scale":2}"#))
    }

    func testAPictureThatChangesThePageNeedsACover() {
        XCTAssertFalse(WebPageCoverRule.changesSize(#"{"format":"png"}"#, isPlain: true))
        XCTAssertTrue(WebPageCoverRule.changesSize(#"{"format":"png"}"#, isPlain: false))
        XCTAssertTrue(WebPageCoverRule.changesSize(#"{"captureBeyondViewport":true}"#, isPlain: true))
        XCTAssertTrue(WebPageCoverRule.changesSize(params(x: 0, y: 0, width: 10, height: 10), isPlain: true))
    }

    func testTheCoverStaysUntilThePageHasItsOwnSize() {
        var rule = WebPageCoverRule()
        let start = ContinuousClock.now
        XCTAssertEqual(rule.next(at: start), .lay)
        XCTAssertEqual(rule.next(at: start), .wait, "Another picture waits for the same cover")
        XCTAssertTrue(rule.laid(rule.turn, at: start))
        rule.began(holding: true)
        XCTAssertEqual(rule.next(at: start), .go)
        rule.began(holding: false)
        XCTAssertFalse(rule.ended(holding: false), "The page's layout is still held")
        XCTAssertTrue(rule.ended(holding: true))
        XCTAssertTrue(rule.isSettling(rule.turn))
        XCTAssertEqual(rule.next(at: start + .milliseconds(100)), .go, "A picture right after keeps the cover")
        XCTAssertFalse(rule.isSettling(rule.turn))
        rule.began(holding: false)
        XCTAssertTrue(rule.ended(holding: false))
        XCTAssertEqual(rule.next(at: start + .milliseconds(500)), .wait, "An older cover goes first")
        rule.lifted()
        XCTAssertEqual(rule.next(at: start + .milliseconds(520)), .lay)
    }

    func testACoverThatCameTooLateIsNotLaid() {
        var rule = WebPageCoverRule()
        XCTAssertEqual(rule.next(at: .now), .lay)
        let turn = rule.turn
        rule.lifted()
        XCTAssertFalse(rule.laid(turn, at: .now))
        rule.began(holding: false)
        XCTAssertEqual(rule.next(at: .now), .go, "No still of a page whose size is changed")
        XCTAssertFalse(rule.ended(holding: false), "There is nothing to take away")
        XCTAssertEqual(rule.next(at: .now), .lay)
        XCTAssertFalse(rule.laid(turn, at: .now), "An earlier still isn't this one")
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
