import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsLeftMailFilesTests: XCTestCase {
    private var root = URL(filePath: "")
    private let files = FileManager.default

    override func setUpWithError() throws {
        root = files.temporaryDirectory.appending(path: "yardlet-left-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? files.removeItem(at: root) }

    private func folder(_ name: String = MailAttachmentDownload.folderName(taskID: UUID()), files names: [String]) throws -> String {
        let folder = root.appending(path: name, directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in names { try Data("a".utf8).write(to: folder.appending(path: name)) }
        return name
    }

    private var later: Date { Date() + WindowsLeftMailFiles.age + 3600 }

    func testOnlyAttachmentsNobodyTouchedForThreeDaysGo() throws {
        let one = try folder(files: ["보고서.pdf"]), empty = try folder(files: [])
        XCTAssertEqual(WindowsLeftMailFiles.remove(in: root), [])
        XCTAssertEqual(Set(WindowsLeftMailFiles.remove(in: root, now: later)), [one, empty])
        XCTAssertEqual(try files.contentsOfDirectory(atPath: root.nativePath), [])
    }

    func testWhatIsNotAnAttachmentAloneStays() throws {
        let kept = [
            try folder(files: ["mail.txt", "notes.txt"]), try folder("yardlet-mail-batch", files: ["a.txt"]),
            try folder(MailAttachmentDownload.folderName(taskID: UUID()) + "-copy", files: ["a.txt"]),
            try folder("Yardlet-tools-1", files: ["a.txt"])
        ]
        let nested = try folder(files: [])
        try files.createDirectory(at: root.appending(path: nested).appending(path: "inner"), withIntermediateDirectories: true)
        XCTAssertEqual(WindowsLeftMailFiles.remove(in: root, now: later), [])
        XCTAssertEqual(Set(try files.contentsOfDirectory(atPath: root.nativePath)), Set(kept + [nested]))
    }

    func testALinkIsNotFollowed() throws {
        let target = try folder("elsewhere", files: ["mine.txt"])
        let link = MailAttachmentDownload.folderName(taskID: UUID())
        try FileLinks.make(at: root.appending(path: link).nativePath, to: root.appending(path: target).nativePath)
        XCTAssertEqual(WindowsLeftMailFiles.remove(in: root, now: later), [])
        XCTAssertTrue(files.fileExists(atPath: root.appending(path: target).appending(path: "mine.txt").nativePath))
    }
}
