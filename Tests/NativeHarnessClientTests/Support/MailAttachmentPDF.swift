import CoreText
import Foundation
import XCTest
import YardletAgentTools

func mailAttachmentPDF(_ text: String) throws -> Data {
    let bytes = NSMutableData()
    var page = CGRect(x: 0, y: 0, width: 240, height: 80)
    let consumer = try XCTUnwrap(CGDataConsumer(data: bytes))
    let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &page, nil))
    context.beginPDFPage(nil)
    context.textPosition = CGPoint(x: 20, y: 20)
    let line = NSAttributedString(string: text, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 12, nil)
    ])
    CTLineDraw(CTLineCreateWithAttributedString(line), context)
    context.endPDFPage()
    context.closePDF()
    return bytes as Data
}

extension XCTestCase {
    func checkedMailDownload(_ result: ToolJSON, taskID: UUID) throws -> URL {
        let file = URL(fileURLWithPath: try XCTUnwrap(result["path"]?.stringValue))
        let folder = file.deletingLastPathComponent()
        let prefix = "yardlet-mail-\(taskID.uuidString)-"
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
        let parent = folder.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        guard parent.path == temporary.path, folder.lastPathComponent.hasPrefix(prefix),
              UUID(uuidString: String(folder.lastPathComponent.dropFirst(prefix.count))) != nil else {
            XCTFail("Expected a new directory for this task in the temporary folder.")
            throw CocoaError(.fileReadInvalidFileName)
        }
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? NSNumber, 0o700)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber, 0o600)
        return file
    }
}
