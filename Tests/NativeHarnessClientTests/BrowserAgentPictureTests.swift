import AppKit
import ImageIO
import XCTest
@testable import NativeHarnessClient

@MainActor
final class BrowserAgentPictureTests: XCTestCase {
    func testMarksDrawOnThinBoxesAndKeepTheFormat() throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 40))
        let png = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let marks = [
            BrowserAgentMark(label: "@e1", box: BrowserAgentBox(x: 2, y: 2, width: 0.4, height: 30)),
            BrowserAgentMark(label: "@e2", box: BrowserAgentBox(x: 10, y: 39.5, width: 60, height: 0.5)),
            BrowserAgentMark(label: "@e123456", box: BrowserAgentBox(x: 70, y: 0, width: 10, height: 1)),
            BrowserAgentMark(label: "@e3", box: BrowserAgentBox(x: 90, y: 50, width: 10, height: 10))
        ]
        for (format, type) in [("png", "public.png"), ("jpeg", "public.jpeg")] {
            let drawn = try XCTUnwrap(BrowserScreenshotMarks.draw(png as Data, format: format, marks: marks, cssWidth: 40))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(drawn as CFData, nil))
            XCTAssertEqual(CGImageSourceGetType(source) as String?, type)
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual([image.width, image.height], [80, 40], "the picture keeps its pixels at twice the CSS width")
        }
    }

    func testCursorMovesOnlyWhileShownAndStandsStillWithReduceMotion() {
        let overlay = BrowserAgentCursorOverlay()
        var reduces = false
        overlay.reducesMotion = { reduces }
        let bounds = CGRect(x: 0, y: 0, width: 600, height: 400)
        let appearance = NSAppearance(named: .aqua)!
        overlay.show(.click, at: CGPoint(x: 100, y: 100), in: bounds, appearance: appearance, scale: 2)
        XCTAssertTrue(overlay.isShown)
        XCTAssertNil(overlay.badge.animation(forKey: "move"), "appearing, the label starts where it belongs")
        XCTAssertNotNil(overlay.ripple.animation(forKey: "pulse"))
        overlay.show(.type, at: CGPoint(x: 300, y: 200), in: bounds, appearance: appearance, scale: 2)
        XCTAssertNotNil(overlay.pointer.animation(forKey: "move"))
        XCTAssertNotNil(overlay.badge.animation(forKey: "move"), "while shown, the label follows the pointer")

        overlay.hide()
        XCTAssertFalse(overlay.isShown)
        XCTAssertEqual(overlay.badge.frame, .zero)
        XCTAssertNil(overlay.badge.animation(forKey: "move"))

        reduces = true
        overlay.show(.click, at: CGPoint(x: 100, y: 100), in: bounds, appearance: appearance, scale: 2)
        overlay.show(.click, at: CGPoint(x: 300, y: 200), in: bounds, appearance: appearance, scale: 2)
        XCTAssertNil(overlay.pointer.animation(forKey: "move"))
        XCTAssertNil(overlay.badge.animation(forKey: "move"))
        XCTAssertNil((overlay.ripple.animation(forKey: "pulse") as? CAAnimationGroup)?.animations?
            .first { ($0 as? CABasicAnimation)?.keyPath == "transform.scale" }, "with Reduce Motion the ripple only fades")
    }
}
