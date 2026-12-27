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

    func testAnAttachmentIsReadAsBeforeAndItsNameCleaned() throws {
        let sent = #"{"id":"1","name":"\#(turned)","size":2,"mimeType":"application/pdf"}"#
        let read = try JSONDecoder().decode(MailAttachment.self, from: Data(sent.utf8))
        XCTAssertEqual(read, MailAttachment(id: "1", name: "invoicefdp.exe", size: 2, mimeType: "application/pdf"))
        let written = try JSONSerialization.jsonObject(with: JSONEncoder().encode(read)) as? [String: Any]
        XCTAssertEqual(written?["name"] as? String, "invoicefdp.exe")
    }
}
