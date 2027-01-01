import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

final class WindowsMailFolderTests: XCTestCase {
    private var temporary = FileManager.default.temporaryDirectory
    private var kept = MailAttachmentFiles.temporary

    override func setUpWithError() throws {
        kept = MailAttachmentFiles.temporary
        temporary = FileManager.default.temporaryDirectory
            .appending(path: "yardlet mail folder \(Foundation.UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        MailAttachmentFiles.temporary = temporary
    }

    override func tearDown() {
        MailAttachmentFiles.temporary = kept
        try? FileManager.default.removeItem(at: temporary)
    }

    func testAMailsFileIsKnownUnderTheShortAndTheLongNameOfItsFolder() throws {
        let short = URL(filePath: shortName(of: temporary.nativePath), directoryHint: .isDirectory)
        let long = temporary.resolvingSymlinksInPath()
        for (named, other) in [(short, long), (long, short)] {
            MailAttachmentFiles.temporary = named
            let file = try MailAttachmentFiles.write(Data("a".utf8), named: "사진.png", in: MailAttachmentFiles.folder(named: "1"))
            let same = other.appending(path: "\(MailAttachmentFiles.root.lastPathComponent)/1/사진.png", directoryHint: .notDirectory)
            for url in [file, same, URL(filePath: same.nativePath.uppercased())] {
                XCTAssertTrue(MailAttachmentFiles.holds(url), url.nativePath)
            }
            XCTAssertFalse(MailAttachmentFiles.holds(other.appending(path: "사진.png")))
            XCTAssertFalse(MailAttachmentFiles.holds(MailAttachmentFiles.root))
            XCTAssertFalse(MailAttachmentFiles.holds(MailAttachmentFiles.root.appending(path: "../사진.png")))
            try FileManager.default.removeItem(at: file)
            XCTAssertTrue(MailAttachmentFiles.holds(file), "A file that is gone by now came from there too")
            XCTAssertTrue(MailAttachmentFiles.holds(same), "A file that is gone by now came from there too")
            MailAttachmentFiles.removeAll()
        }
    }

    func testAnOldFolderStaysWhileAFileWithALongPathInItIsNew() throws {
        let left = temporary.appending(path: "yardlet-mail-view-\(Foundation.UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        let file = left.appending(path: String(repeating: "n", count: 220) + ".txt", directoryHint: .notDirectory)
        XCTAssertGreaterThan(file.nativePath.utf16.count, 260)
        try Data("a".utf8).write(to: file)
        let later = Date() + MailAttachmentFiles.leftAge
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: file.nativePath)
        XCTAssertEqual(MailAttachmentFiles.removeLeft(now: later + 3_600), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.nativePath))
        XCTAssertEqual(MailAttachmentFiles.removeLeft(now: later + 2 * MailAttachmentFiles.leftAge), [left.lastPathComponent])
        XCTAssertFalse(FileManager.default.fileExists(atPath: left.nativePath))
    }

    func testCleaningRemovesALinkWithALongPathAndKeepsWhatItLeadsTo() throws {
        let outside = temporary.appending(path: "outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let precious = outside.appending(path: "keep.txt")
        try Data("keep".utf8).write(to: precious)
        let folder = try MailAttachmentFiles.folder(named: "1")
        for name in ["link", String(repeating: "l", count: 220)] {
            let link = UndeletableFiles.extended(folder.appending(path: name).nativePath)
            try FileLinks.make(at: link, to: outside.nativePath)
            XCTAssertNotNil(FileLinks.destination(at: folder.appending(path: name).nativePath))
        }
        XCTAssertTrue(FileLinks.remove(at: folder.appending(path: String(repeating: "l", count: 220)).nativePath))
        MailAttachmentFiles.removeAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: MailAttachmentFiles.root.nativePath))
        XCTAssertEqual(try Data(contentsOf: precious), Data("keep".utf8))

        try FileLinks.make(at: MailAttachmentFiles.root.nativePath, to: outside.nativePath)
        XCTAssertThrowsError(try MailAttachmentFiles.folder(named: "2"))
        MailAttachmentFiles.removeAll()
        XCTAssertEqual(try Data(contentsOf: precious), Data("keep".utf8))
    }

    func testAFileStillOpenHoldsBackOnlyItself() throws {
        let folder = try MailAttachmentFiles.folder(named: "1")
        let open = try MailAttachmentFiles.write(Data("a".utf8), named: "a.mp4", in: folder.appending(path: "1"))
        let other = try MailAttachmentFiles.write(Data("b".utf8), named: "b.txt", in: folder.appending(path: "2"))
        let handle = open.nativePath.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        XCTAssertNotEqual(handle, INVALID_HANDLE_VALUE)
        MailAttachmentFiles.remove(folder)
        XCTAssertTrue(FileManager.default.fileExists(atPath: open.nativePath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.nativePath))
        CloseHandle(handle)
        MailAttachmentFiles.remove(folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.nativePath))
    }

    private func shortName(of path: String) -> String {
        var buffer = [UInt16](repeating: 0, count: 1_024)
        let count = path.withCString(encodedAs: UTF16.self) { GetShortPathNameW($0, &buffer, 1_024) }
        return count > 0 && count < 1_024 ? String(decoding: buffer.prefix(Int(count)), as: UTF16.self) : path
    }
}
