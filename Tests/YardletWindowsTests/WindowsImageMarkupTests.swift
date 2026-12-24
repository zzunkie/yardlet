import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsImageMarkupTests: XCTestCase {
    private func white(_ width: Int, _ height: Int) -> WindowsPixels {
        WindowsPixels(bytes: [UInt8](repeating: 255, count: width * height * 4), width: width, height: height)
    }

    private func color(_ pixels: WindowsPixels, _ x: Int, _ y: Int) -> [UInt8] {
        let start = (y * pixels.width + x) * 4
        return Array(pixels.bytes[start..<start + 4])
    }

    private func painted(_ width: Int, _ height: Int, _ kind: ImageMark.Kind, color: ImageMark.Color = .red,
                         lineWidth: CGFloat = 4) -> WindowsPixels {
        var pixels = white(width, height)
        ImageMarkPainter(width: width, height: height).paint([ImageMark(kind: kind, color: color, lineWidth: lineWidth)], into: &pixels.bytes)
        return pixels
    }

    @MainActor
    func testAMarkedCopyLeavesTheOriginalAlone() async throws {
        let made = try await white(40, 30).png()
        let original = try XCTUnwrap(made)
        let model = ImageMarkupModel(size: CGSize(width: 40, height: 30))
        model.tool = .rectangle
        model.drag(from: CGPoint(x: 4, y: 4), to: CGPoint(x: 20, y: 12))
        model.endDrag()
        model.drag(from: CGPoint(x: 30, y: 28), to: CGPoint(x: 30, y: 28))
        model.endDrag()
        XCTAssertEqual(model.marks.count, 1, "a click leaves no mark")
        let saved = await ImageMarkPainter.saveCopy(of: original, marks: model.marks)
        let copy = try XCTUnwrap(saved)
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        let read = try await WindowsPixels.upright(Data(contentsOf: copy))
        let marked = try XCTUnwrap(read)
        XCTAssertEqual([marked.width, marked.height], [40, 30])
        let edge = color(marked, 4, 8)
        XCTAssertGreaterThan(edge[2], 200)
        XCTAssertLessThan(edge[1], 100, "the rectangle's left edge, 8 px from the top")
        XCTAssertEqual(color(marked, 12, 8), [255, 255, 255, 255], "the rectangle is hollow")
        XCTAssertEqual(color(marked, 12, 24), [255, 255, 255, 255], "nothing drawn under it")
        let nothing = await ImageMarkPainter.saveCopy(of: Data("not a picture".utf8), marks: model.marks)
        XCTAssertNil(nothing)
    }

    func testAnArrowHasItsHeadAtTheEndOfTheDrag() {
        let arrow = painted(100, 60, .arrow(from: CGPoint(x: 10, y: 30), to: CGPoint(x: 90, y: 30)), color: .blue)
        XCTAssertEqual(color(arrow, 30, 30), [242, 117, 26, 255])
        XCTAssertEqual(color(arrow, 30, 34), [255, 255, 255, 255], "the shaft is as thick as the line")
        XCTAssertEqual(color(arrow, 77, 34), [242, 117, 26, 255], "the head is wider")
        XCTAssertEqual(color(arrow, 95, 30), [255, 255, 255, 255])
    }

    func testAPenLineIsCutAtThePicturesEdge() {
        let line = painted(20, 20, .pen([CGPoint(x: 0, y: 0), CGPoint(x: 20, y: 20), CGPoint(x: 20, y: 0)]), color: .black)
        XCTAssertEqual(color(line, 10, 10), [20, 20, 20, 255])
        XCTAssertEqual(color(line, 19, 10), [20, 20, 20, 255])
        XCTAssertEqual(color(line, 3, 16), [255, 255, 255, 255])
    }

    @MainActor
    func testADragStaysInsideThePictureAndCanBeUndone() {
        let model = ImageMarkupModel(size: CGSize(width: 1600, height: 900))
        XCTAssertEqual(model.lineWidth, 6)
        model.drag(from: CGPoint(x: -20, y: 10), to: CGPoint(x: 4000, y: 1000))
        XCTAssertEqual(model.drawing?.kind, .arrow(from: CGPoint(x: 0, y: 10), to: CGPoint(x: 1600, y: 900)))
        model.endDrag()
        XCTAssertNil(model.drawing)
        XCTAssertEqual(model.marks.count, 1)
        model.undo()
        model.undo()
        XCTAssertTrue(model.marks.isEmpty)
    }

    @MainActor
    func testAMarkedCopyTakesThePlaceOfAPickedElementsPicture() {
        let folder = FileManager.default.temporaryDirectory
        let picture = folder.appending(path: "element.png"), copy = folder.appending(path: "element marked.png")
        let picked = [picture, folder.appending(path: "other.png")].map {
            BrowserComment(pageURL: "https://example.com", target: "button", selector: "#buy", html: "<b>",
                           x: 1, y: 2, viewportWidth: 3, viewportHeight: 4, image: $0)
        }
        let draft = TaskComposerDraft()
        draft.browserComments = picked
        draft.replaceCapture(of: UUID(), with: copy)
        XCTAssertEqual(draft.browserComments, picked, "an element taken out meanwhile")
        draft.replaceCapture(of: picked[0].id, with: copy)
        XCTAssertEqual(draft.browserComments.map(\.image), [copy, picked[1].image])
        XCTAssertEqual(draft.submission.imageURLs.map(\.lastPathComponent), ["element marked.png", "other.png"])
    }
}
