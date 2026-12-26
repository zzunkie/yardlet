import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsDrawingTests: XCTestCase {
    private func file(_ data: Data, named name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: name)
        try data.write(to: file)
        return file
    }

    func testADrawingIsKnownByItsWords() {
        let drawing = "<svg xmlns=\"http://www.w3.org/2000/svg\"/>"
        XCTAssertTrue(DrawingPictures.isDrawing(Data(drawing.utf8)))
        XCTAssertTrue(DrawingPictures.isDrawing(Data(("<!--" + String(repeating: "x", count: 5_000) + "-->" + drawing).utf8)))
        XCTAssertFalse(DrawingPictures.isDrawing(Data("a letter".utf8)))
        XCTAssertFalse(DrawingPictures.isDrawing(Data([0x89, 0x50, 0x4E, 0x47]) + Data(drawing.utf8)))
    }

    func testADrawingInADataAddressIsReadHoweverItIsWritten() throws {
        let drawing = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"100%\" fill=\"#fff\"><text>그림</text></svg>"
        let base64 = Data(drawing.utf8).base64EncodedString()
        let escaped = try XCTUnwrap(drawing.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        func read(_ address: String) throws -> Data? {
            guard case let .image(url) = TranscriptPictureTarget(address, workspace: nil) else { return nil }
            return ConversationPicture(key: "", name: "", source: .url(url)).inlineData
        }
        for address in ["data:image/svg+xml;base64,\(base64)", "DATA:image/SVG+XML;charset=utf-8;BASE64,\(base64)",
                        "data:image/svg+xml,\(escaped)", "data:image/svg+xml;utf8,\(escaped)", "data:image/svg+xml,\(drawing)",
                        "data:image/svg+xml,\(drawing.replacingOccurrences(of: "#", with: "%23"))"] {
            XCTAssertEqual(try read(address).map { String(decoding: $0, as: UTF8.self) }, drawing, address)
        }
        XCTAssertNil(try read("data:image/svg+xml,a%20letter"))
        XCTAssertNil(try read("data:text/html,\(escaped)"))
        let link = try XCTUnwrap(URL(string: "data:image/svg+xml;base64,\(base64)"))
        XCTAssertNil(InlineImageInput.image(from: link), "An agent is not sent a drawing it can't read")
    }

    func testADrawingIsSavedAsADrawingHoweverLateItBegins() {
        let drawing = Data(("<!--" + String(repeating: "x", count: 5_000) + "--><svg xmlns=\"http://www.w3.org/2000/svg\"/>").utf8)
        XCTAssertEqual(ImageFileKind.fileName(for: "logo.svg", data: drawing), "logo.svg")
        XCTAssertEqual(ImageFileKind.fileName(for: "판매 그림", data: drawing), "판매 그림.svg")
        XCTAssertEqual(ImageFileKind.fileName(for: "a letter", data: Data("a letter".utf8)), "a letter.png")
    }

    func testAFileIsReadWholeUnlessItIsTooLargeOrNoDrawing() async throws {
        let start = Data("<svg xmlns=\"http://www.w3.org/2000/svg\">".utf8)
        let whole = start + Data(repeating: 32, count: 200_000) + Data("</svg>".utf8)
        let read = await DrawingPictures.source(at: try file(whole, named: "a.svg"))
        XCTAssertEqual(read, whole)
        let largest = start + Data(repeating: 32, count: DrawingPictures.sizeLimit - start.count)
        let kept = await DrawingPictures.source(at: try file(largest, named: "b.svg"))
        XCTAssertEqual(kept?.count, DrawingPictures.sizeLimit)
        let tooLarge = await DrawingPictures.source(at: try file(largest + Data([32]), named: "c.svg"))
        XCTAssertNil(tooLarge)
        let words = await DrawingPictures.source(at: try file(Data("a letter".utf8), named: "d.svg"))
        XCTAssertNil(words)
    }

    func testAnEnlargedDrawingKeepsItsOwnSize() {
        XCTAssertEqual(DrawingPictures.size(of: CGSize(width: 512, height: 256), enlarged: 512.0 / 24), CGSize(width: 24, height: 12))
        XCTAssertEqual(DrawingPictures.size(of: CGSize(width: 2_000, height: 1), enlarged: 0.2), CGSize(width: 10_000, height: 5))
        XCTAssertEqual(DrawingPictures.size(of: CGSize(width: 1, height: 1), enlarged: 64), CGSize(width: 1, height: 1))
        XCTAssertEqual(DrawingPictures.size(of: CGSize(width: 2_000, height: 1_000), enlarged: 1e-35), CGSize(width: 30_000, height: 15_000))
    }
}
