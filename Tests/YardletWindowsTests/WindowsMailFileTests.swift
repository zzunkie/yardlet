import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsMailFileTests: XCTestCase {
    private var temporary = FileManager.default.temporaryDirectory
    private var kept = MailAttachmentFiles.temporary

    override func setUp() async throws {
        kept = MailAttachmentFiles.temporary
        temporary = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-mail-test-\(Foundation.UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        MailAttachmentFiles.temporary = temporary
    }

    override func tearDown() async throws {
        MailAttachmentFiles.temporary = kept
        try? FileManager.default.removeItem(at: temporary)
    }

    func testAFileThatRunsIsOfferedInFileExplorer() {
        for name in ["setup.exe", "invoice.js", "a.bat", "a.lnk", "a.unknown", "a"] {
            XCTAssertEqual(MailAttachmentSaving.openTitle(temporary.appending(path: name)), L10n.string("Show in File Explorer"), name)
        }
        for name in ["보고서.pdf", "photo.png", "a.docx", "a.txt"] {
            XCTAssertEqual(MailAttachmentSaving.openTitle(temporary.appending(path: name)), L10n.string("Open in Another App"), name)
        }
    }
}
