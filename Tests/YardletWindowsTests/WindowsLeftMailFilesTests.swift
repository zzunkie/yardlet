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

    private var data: URL { root.appending(path: "data", directoryHint: .isDirectory) }

    private func save(_ contents: Data, as name: String) throws {
        let file = data.appending(path: name)
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: file)
    }

    private var later: Date { Date() + WindowsLeftMailFiles.age + 3600 }

    func testOnlyAttachmentsNobodyTouchedForThreeDaysGo() throws {
        let one = try folder(files: ["보고서.pdf"]), empty = try folder(files: [])
        XCTAssertEqual(WindowsLeftMailFiles.remove(in: root, unlessNamedIn: data), [])
        XCTAssertEqual(Set(WindowsLeftMailFiles.remove(in: root, unlessNamedIn: data, now: later)), [one, empty])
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
        XCTAssertEqual(WindowsLeftMailFiles.remove(in: root, unlessNamedIn: data, now: later), [])
        XCTAssertEqual(Set(try files.contentsOfDirectory(atPath: root.nativePath)), Set(kept + [nested]))
    }

    func testALinkIsNotFollowed() throws {
        let target = try folder("elsewhere", files: ["mine.txt"])
        let link = MailAttachmentDownload.folderName(taskID: UUID())
        try FileLinks.make(at: root.appending(path: link).nativePath, to: root.appending(path: target).nativePath)
        XCTAssertEqual(WindowsLeftMailFiles.remove(in: root, unlessNamedIn: data, now: later), [])
        XCTAssertTrue(files.fileExists(atPath: root.appending(path: target).appending(path: "mine.txt").nativePath))
    }

    func testAnAttachmentSomethingUnsentNamesStays() throws {
        let kept = try (0..<4).map { _ in try folder(files: ["a.txt"]) }, gone = try folder(files: ["a.txt"])
        func path(_ index: Int) throws -> Data {
            try JSONEncoder().encode([root.appending(path: kept[index]).appending(path: "a.txt")])
        }
        try save(path(0), as: "drafts/drafts.json")
        try save(path(1), as: "drafts/mail.json")
        try save(path(2), as: "schedules.json")
        let copied = try folder(files: ["a.txt"])
        try save(Data("[\(copied)".utf8), as: "drafts/mail-unreadable-1.json")
        let preferences = ["NativeHarnessClient.codexQueue.outgoing.1": try path(3)]
        try save(PropertyListSerialization.data(fromPropertyList: preferences, format: .xml, options: 0), as: "preferences.plist")
        XCTAssertEqual(WindowsLeftMailFiles.remove(in: root, unlessNamedIn: data, now: later), [gone])
    }

    func testNothingGoesWhenWhatIsUnsentCannotBeRead() throws {
        let kept = try folder(files: ["a.txt"])
        for name in ["drafts/drafts.json", "drafts/mail.json", "schedules.json", "preferences.plist"] {
            try save(Data("{ cut off".utf8), as: name)
            XCTAssertEqual(WindowsLeftMailFiles.remove(in: root, unlessNamedIn: data, now: later), [], name)
            try files.removeItem(at: data.appending(path: name))
        }
        XCTAssertEqual(WindowsLeftMailFiles.remove(in: root, unlessNamedIn: data, now: later), [kept])
    }

    @MainActor
    func testAnUploadStaysWhileItsTabIsOpen() {
        let day: TimeInterval = 24 * 3600
        var given = BrowserGivenFiles(), isClosed = false
        given.note(["C:\\Temp\\uploads\\1\\a.txt"], isClosed: { isClosed })
        XCTAssertEqual(given.takeUnneeded(now: Date() + 5 * day), [])
        isClosed = true
        XCTAssertEqual(given.takeUnneeded(), [], "It closed a moment after the upload")
        XCTAssertEqual(given.takeUnneeded(now: Date() + 2 * day).map(\.lastPathComponent), ["1"])
        XCTAssertEqual(given.takeUnneeded(now: Date() + 5 * day), [])
    }
}
