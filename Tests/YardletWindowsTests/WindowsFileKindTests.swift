import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsFileKindTests: XCTestCase {
    func testAKindNamesItsEndings() {
        XCTAssertEqual(FileTypes.extensions(ofMimeType: "IMAGE/JPEG"), ["jpeg", "jpg"])
        XCTAssertEqual(FileTypes.extensions(ofMimeType: "text/html"), ["htm", "html"])
        let sounds = FileTypes.extensions(ofMimeType: "Audio/*")
        XCTAssertTrue(sounds.contains("mp3"))
        XCTAssertTrue(sounds.allSatisfy { FileTypes.mediaKind(forExtension: $0) == .audio })
        for unknown in ["", "*", "*/*", "/*", "image", "image/", "application/x-none"] {
            XCTAssertEqual(FileTypes.extensions(ofMimeType: unknown), [], unknown)
        }
    }

    func testAnEndingIsReadInAnyCase() {
        XCTAssertEqual(FileTypes.mimeType(forExtension: "PNG"), "image/png")
        XCTAssertEqual(FileTypes.mediaKind(forExtension: "PDF"), .pdf)
        XCTAssertEqual(FileTypes.mediaKind(forExtension: "Mov"), .movie)
        XCTAssertEqual(FileTypes.mediaKind(forExtension: "svg"), .image)
        for other in ["", ".png", "tar.gz", "txt", "docx", "한글"] { XCTAssertNil(FileTypes.mediaKind(forExtension: other), other) }
    }

    func testOnlyAProgramOfTheFolderCountsAsYardlets() {
        let folder = URL(filePath: "C:/Users/가 나/Yardlet/current", directoryHint: .isDirectory)
        func runs(_ command: String) -> Bool { WindowsRegistry.runs(command, from: folder) }
        XCTAssertTrue(runs("\"c:\\users\\가 나\\yardlet\\CURRENT\\Yardlet.exe\" \"%1\""))
        XCTAssertTrue(runs("C:\\Users\\가 나\\Yardlet\\current\\Yardlet.exe %1"))
        XCTAssertFalse(runs("\"C:\\Users\\가 나\\Yardlet\\current2\\Yardlet.exe\""), "a folder with a longer name is another")
        XCTAssertFalse(runs("\"C:\\Users\\가 나\\Yardlet\\current\""))
        XCTAssertFalse(runs("\"D:\\x.exe\" \"C:\\Users\\가 나\\Yardlet\\current\\Yardlet.exe\""))
        for nothing in ["", " ", "\"", "\"\"", "notepad"] { XCTAssertFalse(runs(nothing), nothing) }
    }

    func testALinkIsTakenOnlyInItsOwnPlace() {
        func link(_ arguments: [String]) -> String? { WindowsLinkProtocol.link(in: arguments)?.absoluteString }
        let pair = "yardlet-remote://pair?code=1"
        XCTAssertNil(link([]))
        XCTAssertNil(link([pair]), "the first word is the program")
        XCTAssertEqual(link(["Yardlet.exe", "--quiet", "C:\\a b", pair]), pair)
        XCTAssertNil(link(["Yardlet.exe", "https://example.com/"]))
        XCTAssertNil(link(["Yardlet.exe", WindowsOutsideLink.flag, pair]))
    }

    func testAPageFromAnotherAppKeepsItsPlace() {
        for path in ["C:\\문서\\쪽 #1 100%.html", "D:\\a?b;c&d.HTM"] {
            XCTAssertEqual(WindowsOutsideLink.link(in: ["Yardlet.exe", WindowsOutsideLink.flag, path])?.nativePath, path)
        }
        for other in ["C:\\문서\\쪽.html.exe", "C:\\문서", "C:쪽.html", "쪽.html", "", "javascript:alert(1)", "http://",
                      "file:///C:/a.lnk"] {
            XCTAssertNil(WindowsOutsideLink.link(in: ["Yardlet.exe", WindowsOutsideLink.flag, other]), other)
        }
    }

    @MainActor
    func testAChoiceBelongsToOneSite() {
        func origin(_ address: String) -> String? { WebPageSiteChoices.origin(of: address) }
        XCTAssertEqual(origin("HTTPS://Example.COM:443/a?b#c"), "https://example.com")
        XCTAssertEqual(origin("http://example.com:443"), "http://example.com:443")
        XCTAssertEqual(origin("https://example.com:80"), "https://example.com:80")
        XCTAssertEqual(origin("https://example.com@evil.test/"), "https://evil.test")
        XCTAssertNotEqual(origin("https://example.com.evil.test"), origin("https://example.com"))
        for nothing in ["", "example.com", "about:blank", "https://", "data:text/html,x"] {
            XCTAssertNil(origin(nothing), nothing)
        }
    }
}
