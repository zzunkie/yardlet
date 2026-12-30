import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

final class WindowsOutsideNameTests: XCTestCase {
    private let turned = "invoice\u{202E}fdp.exe"

    func testANameFromOutsideIsShownAndSavedWithoutHiddenCharacters() throws {
        for (name, shown) in [(turned, "invoicefdp.exe"), ("a\u{7}b\u{2028}c.txt", "abc.txt"), ("re\u{200B}port\u{200D}.pdf", "report.pdf"),
                              ("견적서 \u{1F469}\u{200D}\u{1F4BB}.pdf", "견적서 \u{1F469}\u{200D}\u{1F4BB}.pdf"),
                              ("\u{2764}\u{FE0F}\u{200D}\u{1F525}.png", "\u{2764}\u{FE0F}\u{200D}\u{1F525}.png"), ("보고서.pdf", "보고서.pdf")] {
            XCTAssertEqual(RemoteFileDownload.visible(name), shown)
            XCTAssertEqual(RemoteFileDownload.safeName(name), shown)
            XCTAssertEqual(MailAttachmentDownload.safeName(name), shown)
            XCTAssertEqual(RemoteUploadStore.safeName(name), shown)
            XCTAssertEqual(PersonalAgentFileRules.displayName(name), shown)
            XCTAssertEqual(GmailAttachmentFiles.displayName("C:\\made-up\\" + name), shown)
            XCTAssertEqual(MailAttachment(id: "1", name: name, size: 1, mimeType: "").name, shown)
            XCTAssertEqual(PersonalAgentAttachment(fileID: "1", name: name, type: "file").name, shown)
        }
        XCTAssertFalse(RemoteFileDownload.safeName("a/\u{0338}b").unicodeScalars.contains("/"))
        XCTAssertFalse(RemoteUploadStore.safeName("a\\\u{0338}b").unicodeScalars.contains("\\"))
    }

    func testANameAMacTookApartIsPutTogether() {
        let name = "보고서 é.pdf", apart = name.decomposedStringWithCanonicalMapping
        XCTAssertNotEqual(Array(apart.utf8), Array(name.utf8))
        for saved in [RemoteUploadStore.safeName(apart), RemoteFileDownload.safeName(apart), MailAttachmentDownload.safeName(apart),
                      RemoteHostFiles.copyName(for: apart)] {
            XCTAssertEqual(Array(saved.utf8), Array(name.utf8))
        }
    }

    func testACopysNameLeavesRoomForItsFolder() {
        for name in [String(repeating: "a", count: 180) + ".pdf", String(repeating: "각", count: 90) + ".pdf"] {
            let copy = RemoteHostFiles.copyName(for: name)
            XCTAssertLessThanOrEqual(copy.utf16.count, 100)
            XCTAssertLessThanOrEqual(copy.utf8.count, 200)
            XCTAssertTrue(copy.hasSuffix(".pdf"))
        }
        XCTAssertEqual(MailAttachmentDownload.safeName(String(repeating: "a", count: 180) + ".pdf").count, 184)
    }

    func testAWindowsPathIsWrittenAsWindowsReadsIt() {
        XCTAssertEqual(PathRules.written("/C:/work/a b.swift"), #"C:\work\a b.swift"#)
        XCTAssertEqual(PathRules.written("/C:"), "C:")
        for path in ["/Users/dana/a.swift", "/C:a", "/c/work/a.swift", "Sources/a.swift", "/", ""] {
            XCTAssertEqual(PathRules.written(path), path)
        }
    }

    func testAnAttachmentIsReadAsBeforeAndItsNameCleaned() throws {
        let sent = #"{"id":"1","name":"\#(turned)","size":2,"mimeType":"application/pdf"}"#
        let read = try JSONDecoder().decode(MailAttachment.self, from: Data(sent.utf8))
        XCTAssertEqual(read, MailAttachment(id: "1", name: "invoicefdp.exe", size: 2, mimeType: "application/pdf"))
        let written = try JSONSerialization.jsonObject(with: JSONEncoder().encode(read)) as? [String: Any]
        XCTAssertEqual(written?["name"] as? String, "invoicefdp.exe")
    }
}
