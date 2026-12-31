import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsAnswerPictureTests: XCTestCase {
    func testAPicturesSourceNamesAFileAPageOrNothing() {
        let workspace = URL(filePath: "C:\\work\\shop", directoryHint: .isDirectory)
        XCTAssertEqual(TranscriptPictureTarget("https://example.test/a.png", workspace: workspace), .web(URL(string: "https://example.test/a.png")!))
        XCTAssertEqual(TranscriptPictureTarget("charts/sales 100%.png", workspace: workspace),
                       .image(workspace.appending(path: "charts/sales 100%.png").standardizedFileURL))
        XCTAssertEqual(TranscriptPictureTarget("notes.txt", workspace: workspace), .file(workspace.appending(path: "notes.txt").standardizedFileURL))
        XCTAssertEqual(TranscriptPictureTarget("charts/a.png", workspace: nil), .none)
        for source in ["javascript:alert(1)", "data:text/html,x", "file://server/share/a.png"] {
            XCTAssertEqual(TranscriptPictureTarget(source, workspace: workspace), .none, source)
        }
        for source in ["C:\\work\\out\\a b.png", "C:/work/out/a b.png", "file:///C:/work/out/a%20b.png",
                       "/c/work/out/a b.png", "file:///c/work/out/a%20b.png"] {
            guard case let .image(file) = TranscriptPictureTarget(source, workspace: workspace) else { return XCTFail(source) }
            XCTAssertEqual(PathRules.current.nativePath(of: file), "C:\\work\\out\\a b.png", source)
        }
        for source in ["\\\\server\\share\\a.png", "%5C%5Cserver%5Cshare%5Ca.png", "file:////server/share/a.png", "\\\\.\\pipe\\a.png",
                       "C:/work/NUL.png"] {
            XCTAssertEqual(TranscriptPictureTarget(source, workspace: workspace), .none, "\(source) would be asked for without a click")
        }
        XCTAssertEqual(TranscriptPictureTarget("\\\\server\\share\\a.png", workspace: nil), .none)
        let shared = URL(filePath: "//server/share/work", directoryHint: .isDirectory)
        XCTAssertTrue(TranscriptPictureTarget("//server/share/work/a.png".replacingOccurrences(of: "/", with: "\\"), workspace: shared).isImage)
        XCTAssertTrue(TranscriptPictureTarget("out/a.png", workspace: shared).isImage)
        XCTAssertTrue(TranscriptPictureTarget("data:image/png;base64,AAAA", workspace: nil).isImage)
        XCTAssertFalse(TranscriptPictureTarget("https://example.test/a.png", workspace: workspace).isLocalFile)
    }

    func testAPictureIsNamedAfterItsFile() {
        func label(_ source: String, _ alt: String = "") -> String { TranscriptMarkdownPicture(source: source, alt: alt).label }
        for source in [#"C:\out\plot.png"#, "C:/out/plot.png", "out/plot.png", "https://example.test/a/plot.png?x=1/2"] {
            XCTAssertEqual(label(source), "plot.png", source)
        }
        XCTAssertEqual(label("out/a%20b.png"), "a b.png")
        XCTAssertEqual(label(#"C:\out\plot.png"#, "Sales"), "Sales")
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        for long in [String(repeating: "a", count: 400), String(repeating: "가", count: 400) + ".png"] {
            let name = ImageActions.savedName(for: long, data: png)
            XCTAssertLessThanOrEqual(name.utf16.count, 130)
            XCTAssertTrue(name.hasSuffix(".png"), name)
        }
        XCTAssertEqual(ImageActions.savedName(for: "plot.png", data: png), "plot.png")
        XCTAssertEqual(ImageActions.savedName(for: "Sales", data: png), "Sales.png")
    }

    func testTheViewerGoesThroughThePicturesOfTheWholeAnswer() {
        func pictures(_ sources: String...) -> TranscriptMarkdownBlock {
            .pictures(sources.map { TranscriptMarkdownPicture(source: $0, alt: "") })
        }
        let blocks: [TranscriptMarkdownBlock] = [
            pictures("a.png", "b.png"), .paragraph("Words between."), .blockQuote([pictures("c.png")]),
            .orderedList(start: 1, items: ["First", TranscriptMarkdownListItem(blocks: [.paragraph("Second"), pictures("d.png")])]),
            .details(summary: "More", isOpen: false, blocks: [.unorderedList([TranscriptMarkdownListItem(blocks: [pictures("e.png")])])])
        ]
        XCTAssertEqual(blocks.allPictures.map(\.source), ["a.png", "b.png", "c.png", "d.png", "e.png"])
        XCTAssertEqual([TranscriptMarkdownBlock]().allPictures, [])
    }

    func testOnlyAPictureThatAnswersQuicklyIsLookedUpBeforeItIsDrawn() {
        let work = URL(filePath: "C:\\work\\shop", directoryHint: .isDirectory)
        for workspace in [work, nil] {
            XCTAssertTrue(WorkspaceFileLocation.canLookQuickly(at: "C:/work/shop/a.png", from: workspace))
            XCTAssertFalse(WorkspaceFileLocation.canLookQuickly(at: "//server/share/a.png", from: workspace))
        }
        let shared = URL(filePath: "//server/share/work", directoryHint: .isDirectory)
        for path in ["//server/share/work/a.png", "Sources/a.png"] {
            XCTAssertTrue(WorkspaceFileLocation.mayLook(at: path, from: shared), path)
            XCTAssertFalse(WorkspaceFileLocation.canLookQuickly(at: path, from: shared), path)
        }
        XCTAssertFalse(WorkspaceFileLocation.mayLook(at: "//other/share/a.png", from: shared))
        XCTAssertTrue(WorkspaceFileLocation.canLookQuickly(at: "Sources/a.png", from: work))
        for path in ["/Users/dana/a.png", "\\home\\dana\\a.png"] {
            XCTAssertTrue(WorkspaceFileLocation.canLookQuickly(at: path, from: nil), path)
        }
        for path in [#"\\server\share\a.png"#, #"\\?\UNC\server\share\a.png"#, #"\\.\pipe\a.png"#] {
            XCTAssertFalse(WorkspaceFileLocation.canLookQuickly(at: path, from: nil), path)
        }
        let used = GetLogicalDrives()
        if let free = (0..<26).first(where: { used & (1 << $0) == 0 }), let letter = Unicode.Scalar(65 + free) {
            XCTAssertTrue(WorkspaceFileLocation.canLookQuickly(at: "\(letter):/a.png", from: nil))
        }
    }

    func testAToolsPictureOnAnotherComputerIsNotAskedFor() {
        let work = URL(filePath: "C:\\work\\shop", directoryHint: .isDirectory)
        let shared = URL(filePath: "//server/share/work", directoryHint: .isDirectory)
        let far = URL(filePath: "//server/share/work/a.png"), near = URL(filePath: "C:\\work\\shop\\a.png")
        let tool = ConversationTool(kind: .imageView, name: "a.png", images: [far, near].map { TranscriptImageAttachment(url: $0) })
        XCTAssertEqual(tool.pictures(in: work).map(\.file), [nil, near])
        XCTAssertEqual(tool.pictures(in: nil).map(\.file), [nil, near])
        XCTAssertEqual(tool.pictures(in: shared).map(\.file), [far, near])
    }

    @MainActor
    func testAnotherComputersAnswerShowsNoFileOfThisOne() {
        let open: @MainActor (URL) -> Void = { _ in }
        XCTAssertEqual(AnswerPictures.shown("C:/work/out/a.png", links: ConversationLinks()), .none)
        XCTAssertTrue(AnswerPictures.shown("C:/work/out/a.png", links: ConversationLinks(openFile: open)).isImage)
        var host = ConversationLinks()
        host.filesAreOnHost = true
        XCTAssertEqual(AnswerPictures.shown("C:/work/out/a.png", links: host), .none)
        host.openFile = open
        for (source, path) in [("C:/work/out/a.png", #"C:\work\out\a.png"#), (#"C:\work\out\a.mp4"#, #"C:\work\out\a.mp4"#),
                               ("file:///C:/work/out/a.png", #"C:\work\out\a.png"#), ("/Users/dana/a.png", "/Users/dana/a.png"),
                               ("~/a.png", "~/a.png"), ("charts/a.png", "charts/a.png")] {
            guard case let .file(link) = AnswerPictures.shown(source, links: host) else { XCTFail(source); continue }
            XCTAssertEqual(RemoteFileReference.location(link)?.relativePath, path, source)
        }
        XCTAssertEqual(AnswerPictures.shown("file://other/share/a.png", links: host), .none)
        XCTAssertEqual(AnswerPictures.shown("https://example.test/a.png", links: host), .web(URL(string: "https://example.test/a.png")!))
        XCTAssertTrue(AnswerPictures.shown("data:image/png;base64,AAAA", links: host).isImage)
    }

    func testAPlayingTimeMayBeAnyNumber() {
        XCTAssertEqual(TranscriptMediaDuration.text(61.4), "1:01")
        XCTAssertEqual(TranscriptMediaDuration.text(.nan), "0:00")
        XCTAssertFalse(TranscriptMediaDuration.text(1e300).isEmpty)
    }

    func testPicturesShareARowUntilTheyWouldBeTooLow() {
        let placement = TranscriptPicturePlacement(maximumHeight: 240)
        let wide = TranscriptPicturePlacement.Item(natural: CGSize(width: 1_600, height: 900), scales: true)
        let chip = TranscriptPicturePlacement.Item(natural: CGSize(width: 120, height: 28), scales: false)
        let two = placement.frames([wide, wide], width: 760)
        XCTAssertEqual(two.map(\.minY), [0, 0])
        XCTAssertEqual(two[0].height, two[1].height)
        XCTAssertLessThanOrEqual(two[1].maxX, 761)
        let four = placement.frames([wide, wide, wide, wide], width: 760)
        XCTAssertEqual(four[0].minY, four[1].minY)
        XCTAssertGreaterThan(four[3].minY, four[0].maxY)
        XCTAssertEqual(placement.frames([chip, chip], width: 760).map(\.minX), [0, 128])
        XCTAssertEqual(placement.frames([.init(natural: CGSize(width: 40, height: 20), scales: true)], width: 760).first?.size,
                       CGSize(width: 40, height: 20), "A small picture is not enlarged")
    }

    func testAnImagesSizeIsReadFromItsHead() {
        let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13] + Array("IHDR".utf8) + [0, 0, 6, 64, 0, 0, 3, 132, 8, 6, 0, 0, 0]
        XCTAssertEqual(ImagePixelSize(head: Data(png)), .init(width: 1_600, height: 900))
        let gif: [UInt8] = Array("GIF89a".utf8) + [0x40, 0x01, 0xF0, 0x00, 0, 0]
        XCTAssertEqual(ImagePixelSize(head: Data(gif)), .init(width: 320, height: 240))
        let frame: [UInt8] = [0xFF, 0xC2, 0, 17, 8, 0x03, 0x84, 0x06, 0x40, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        let plain: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0, 4, 1, 1]
        XCTAssertEqual(ImagePixelSize(head: Data(plain + frame)), .init(width: 1_600, height: 900))
        let exif: [UInt8] = Array("Exif".utf8) + [0, 0] + Array("II".utf8) + [42, 0, 8, 0, 0, 0, 1, 0, 0x12, 0x01, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0]
        let turned: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE1, 0, UInt8(exif.count + 2)] + exif
        XCTAssertEqual(ImagePixelSize(head: Data(turned + frame)), .init(width: 900, height: 1_600), "A camera's picture held upright")
        let adobe: [UInt8] = Array("http://ns.adobe.com/xap/1.0/".utf8) + [0, 1, 2]
        let described: [UInt8] = [0xFF, 0xE1, 0, UInt8(adobe.count + 2)] + adobe
        XCTAssertEqual(ImagePixelSize(head: Data(turned + described + frame)), .init(width: 900, height: 1_600))
        XCTAssertEqual(ImagePixelSize(head: Data(plain + described + frame)), .init(width: 1_600, height: 900))
        let webP: [UInt8] = Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WEBPVP8X".utf8) + [10, 0, 0, 0, 0, 0, 0, 0, 0x3F, 0x06, 0, 0x83, 0x03, 0]
        XCTAssertEqual(ImagePixelSize(head: Data(webP)), .init(width: 1_600, height: 900))
        for cut in [0, 3, 12, 18] { XCTAssertNil(ImagePixelSize(head: Data(png.prefix(cut)))) }
        XCTAssertNil(ImagePixelSize(head: Data([0xFF, 0xD8, 0xFF, 0xE0, 0xFF, 0xFF])))
    }

    func testABigImageIsFittedAndASmallOneIsNot() {
        XCTAssertEqual(ImagePixelSize(width: 6_000, height: 4_000).fitting(width: 1_920, height: 960), .init(width: 1_440, height: 960))
        XCTAssertEqual(ImagePixelSize(width: 300, height: 200).fitting(width: 1_920, height: 960), .init(width: 300, height: 200))
    }
}
