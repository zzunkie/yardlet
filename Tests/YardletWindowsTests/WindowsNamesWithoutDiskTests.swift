import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsNamesWithoutDiskTests: XCTestCase {
    func testTheKindOfAMailsFileIsToldFromItsNameAlone() {
        func file(_ name: String) -> MailAttachment {
            MailAttachment(id: "a", name: name, size: 1, mimeType: "application/octet-stream")
        }
        for name in ["사진.PNG", #"folder\photo.jpg"#, "folder/photo.png"] {
            XCTAssertTrue(MailAttachmentFiles.isImage(file(name)), name)
        }
        for name in ["folder/report.pdf", "film.mp4", "archive.zip", "no ending", ""] {
            XCTAssertFalse(MailAttachmentFiles.isImage(file(name)), name)
        }
        XCTAssertTrue(MailAttachmentFiles.isPicture(file("folder/report.pdf")))
    }

    func testNoFileAddressOfSharedOrWindowsCodeAsksTheDiskWhatItIs() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources", directoryHint: .isDirectory)
        let apple = ["/Views/", "/macOS/", "/iOS/"]
        var read = 0, asking: [String] = []
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        while let file = files.nextObject() as? URL {
            let path = file.path(percentEncoded: false)
            guard path.hasSuffix(".swift"), !apple.contains(where: path.contains) else { continue }
            read += 1
            let text = try String(contentsOf: file, encoding: .utf8)
            guard text.contains("fileURLWithPath:") || text.contains(".checkFileSystem") else { continue }
            if text.contains(".checkFileSystem") || Self.calls("fileURLWithPath:", in: text).contains(where: { !$0.contains("isDirectory:") }) {
                asking.append(file.lastPathComponent)
            }
        }
        XCTAssertGreaterThan(read, 500)
        XCTAssertEqual(asking, [], "Say isDirectory or use URL(filePath:directoryHint:)")
    }

    func testACallIsReadToItsClosingBracket() {
        XCTAssertEqual(Self.calls("fileURLWithPath:", in: "URL(fileURLWithPath: a(b), isDirectory: true) + URL(fileURLWithPath: c)"),
                       ["fileURLWithPath: a(b), isDirectory: true", "fileURLWithPath: c"])
    }

    private static func calls(_ label: String, in text: String) -> [String] {
        text.ranges(of: label).map { found in
            var depth = 0
            return String(text[found.lowerBound...].prefix { letter in
                if letter == "(" { depth += 1 }
                if letter == ")" { depth -= 1 }
                return depth >= 0
            })
        }
    }
}
