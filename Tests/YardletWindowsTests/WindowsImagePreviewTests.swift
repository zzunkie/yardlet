import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsImagePreviewTests: XCTestCase {
    func testAPictureIsMadeSmallForADevice() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-preview-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "wide picture.bmp")
        try WindowsPersonalAgentTests.bitmap(width: 1200, height: 300).write(to: file)
        let made = await WindowsImagePreviews.make(file, RemoteImagePreviews.maximumSide)
        let jpeg = try XCTUnwrap(made)
        XCTAssertEqual(ImageFileKind(head: jpeg), .jpeg)
        let size = await PersonalAgentImagePreparation.uprightSize(jpeg)
        XCTAssertEqual(size?.width, 480)
        XCTAssertEqual(size?.height, 120)
    }

    func testAPictureInsideAMessageIsReadToo() async throws {
        let drawn = await PersonalAgentImagePreparation.redraw(WindowsPersonalAgentTests.bitmap(width: 30, height: 20), as: .png, side: nil)
        let png = try XCTUnwrap(drawn)
        let url = try XCTUnwrap(InlineImageInput.url(mimeType: "image/png", base64: png.base64EncodedString()))
        let made = await WindowsImagePreviews.make(url, RemoteImagePreviews.maximumSide)
        let size = await PersonalAgentImagePreparation.uprightSize(try XCTUnwrap(made))
        XCTAssertEqual(size?.width, 30)
        XCTAssertEqual(size?.height, 20)
    }

    func testOnlyAReadablePictureOfThisComputerIsAskedFor() async {
        XCTAssertNil(WindowsImagePreviews.picture(at: URL(filePath: "//server/share/a.png")))
        XCTAssertNil(WindowsImagePreviews.picture(at: URL(filePath: "C:\\yardlet-no-such-folder\\a.png")))
        XCTAssertNil(WindowsImagePreviews.picture(at: URL(string: "data:text/html,hello")!))
        let made = await WindowsImagePreviews.make(URL(string: "data:image/png;base64,AAAA")!, 480)
        XCTAssertNil(made)
    }
}
