import Foundation
import UWP
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsImageViewerTests: XCTestCase {
    private static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    func testAPictureIsFittedButNeverMadeLarger() {
        let large = ImageZoom(picture: CGSize(width: 2_000, height: 1_000), viewport: CGSize(width: 1_000, height: 800))
        XCTAssertEqual(large.fit, 0.5)
        XCTAssertEqual(large.smallest, 0.25)
        let small = ImageZoom(picture: CGSize(width: 100, height: 100), viewport: CGSize(width: 1_000, height: 800))
        XCTAssertEqual(small.fit, 1)
        let huge = ImageZoom(picture: CGSize(width: 10_000, height: 1_000), viewport: CGSize(width: 1_000, height: 800))
        XCTAssertEqual(huge.smallest, 0.1, accuracy: 0.0001, "the whole picture can always be seen")
        XCTAssertEqual(ImageZoom(picture: .zero, viewport: .zero).fit, 1)
    }

    func testZoomGoesFromStepToStep() {
        let zoom = ImageZoom(picture: CGSize(width: 2_000, height: 1_000), viewport: CGSize(width: 640, height: 800))
        XCTAssertEqual(zoom.fit, 0.32, accuracy: 0.0001)
        XCTAssertEqual(zoom.next(.in, from: zoom.fit), 0.5)
        XCTAssertEqual(zoom.next(.out, from: zoom.fit), 0.25)
        XCTAssertEqual(zoom.next(.out, from: 0.25), 0.25)
        XCTAssertEqual(zoom.next(.in, from: 8), 8)
        XCTAssertEqual(zoom.next(.actualSize, from: 0.32), 1)
        XCTAssertEqual(zoom.next(.fit, from: 3), zoom.fit)
        XCTAssertTrue(zoom.isFit(0.3201))
    }

    func testTheMiddleStaysInTheMiddle() {
        let zoom = ImageZoom(picture: CGSize(width: 2_000, height: 1_000), viewport: CGSize(width: 1_000, height: 500))
        XCTAssertEqual(zoom.offset(from: .zero, zoom: 0.5, to: 1), CGPoint(x: 500, y: 250))
        XCTAssertEqual(zoom.offset(from: CGPoint(x: 500, y: 250), zoom: 1, to: 0.5), .zero)
        XCTAssertEqual(zoom.offset(from: CGPoint(x: 5, y: 5), zoom: 0, to: 1), .zero)
    }

    func testAPictureNarrowerThanTheViewGrowsFromItsMiddle() {
        let zoom = ImageZoom(picture: CGSize(width: 2_000, height: 4_000), viewport: CGSize(width: 1_000, height: 1_000))
        XCTAssertEqual(zoom.offset(from: .zero, zoom: 0.25, to: 1), CGPoint(x: 500, y: 1_500))
        XCTAssertEqual(zoom.offset(from: .zero, zoom: 0.25, to: 0.5), CGPoint(x: 0, y: 500))
    }

    func testADoubleClickKeepsItsPlace() {
        let zoom = ImageZoom(picture: CGSize(width: 2_000, height: 4_000), viewport: CGSize(width: 1_000, height: 1_000))
        XCTAssertEqual(zoom.offset(from: .zero, zoom: 0.25, to: 1, around: CGPoint(x: 500, y: 250)), CGPoint(x: 500, y: 750))
        XCTAssertEqual(zoom.offset(from: .zero, zoom: 0.25, to: 1, around: CGPoint(x: 250, y: 0)), .zero)
        XCTAssertEqual(zoom.offset(from: .zero, zoom: 0.25, to: 1, around: CGPoint(x: 750, y: 1_000)), CGPoint(x: 1_000, y: 3_000))
        XCTAssertEqual(zoom.stepOfDoubleClick(fitsWindow: true), .actualSize)
        XCTAssertEqual(zoom.stepOfDoubleClick(fitsWindow: false), .fit)
        let small = ImageZoom(picture: CGSize(width: 100, height: 100), viewport: CGSize(width: 1_000, height: 800))
        XCTAssertEqual(small.stepOfDoubleClick(fitsWindow: true), .in)
    }

    func testAnEnormousPictureIsReadSmaller() {
        XCTAssertEqual(ImageZoom.decodedWidth(of: ImagePixelSize(width: 3_000, height: 2_000)), 3_000)
        XCTAssertEqual(ImageZoom.decodedWidth(of: ImagePixelSize(width: 16_384, height: 4_096)), 8_192)
        XCTAssertEqual(ImageZoom.decodedWidth(of: ImagePixelSize(width: 4_096, height: 16_384)), 2_048)
        XCTAssertEqual(ImageZoom.decodedWidth(of: ImagePixelSize(width: 1, height: 100_000)), 1)
    }

    func testASavedPictureIsNamedAfterWhatItIs() {
        XCTAssertEqual(ImageFileKind(head: Self.png), .png)
        XCTAssertEqual(ImageFileKind(head: Data([0xFF, 0xD8, 0xFF, 0xE0])), .jpeg)
        XCTAssertEqual(ImageFileKind(head: Data("RIFF....WEBPVP8 ".utf8)), .webP)
        XCTAssertEqual(ImageFileKind(head: Data("<?xml version=\"1.0\"?><svg xmlns=\"x\"/>".utf8)), .svg)
        XCTAssertNil(ImageFileKind(head: Data("hello".utf8)))
        XCTAssertEqual(ImageFileKind.fileName(for: "chart.png", data: Self.png), "chart.png")
        XCTAssertEqual(ImageFileKind.fileName(for: "photo.JPEG", data: Data([0xFF, 0xD8, 0xFF])), "photo.JPEG")
        XCTAssertEqual(ImageFileKind.fileName(for: "a/b: c?", data: Self.png), "a-b- c-.png")
        XCTAssertEqual(ImageFileKind.fileName(for: "", data: Self.png), L10n.string("Image") + ".png")
        XCTAssertEqual(ImageFileKind.fileName(for: "shot.txt", data: Self.png), "shot.txt.png")
    }

    func testACopiedPictureCarriesTheFileItself() async throws {
        let made = await ImageActions.package(Self.png)
        let view = try XCTUnwrap(made?.getView())
        XCTAssertTrue(try view.contains("Bitmap"))
        XCTAssertTrue(try view.contains("PNG"))
        let other = await ImageActions.package(Data([0xFF, 0xD8, 0xFF, 0xE0]))
        XCTAssertFalse(try XCTUnwrap(other?.getView()).contains("PNG"))
    }
}
