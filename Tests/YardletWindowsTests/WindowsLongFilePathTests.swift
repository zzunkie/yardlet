import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

final class WindowsLongFilePathTests: XCTestCase {
    private var root = FileManager.default.temporaryDirectory

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-long-\(Foundation.UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func file(_ name: String, _ text: String, letters: Int = 320) throws -> URL {
        var folder = root
        while folder.nativePath.utf16.count + name.utf16.count + 1 < letters {
            let missing = letters - folder.nativePath.utf16.count - name.utf16.count - 2
            folder.append(path: String(repeating: "d", count: min(100, max(1, missing))), directoryHint: .isDirectory)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: name, directoryHint: .notDirectory)
        try Data(text.utf8).write(to: file)
        return file
    }

    func testAFileWithALongPathIsReadFromAnyPlace() throws {
        for letters in [200, 239, 240, 259, 260, 320, 600] {
            let long = try file("메모.txt", "0123456789", letters: letters)
            XCTAssertGreaterThanOrEqual(long.nativePath.utf16.count, letters)
            let handle = try FileHandle.reading(long)
            XCTAssertEqual(try handle.seekToEnd(), 10, "\(letters)")
            try handle.seek(toOffset: 4)
            XCTAssertEqual(try handle.read(upToCount: 3), Data("456".utf8), "\(letters)")
            XCTAssertEqual(try handle.readToEnd(), Data("789".utf8), "\(letters)")
            try handle.close()
            try FileManager.default.removeItem(at: long)
        }
    }

    func testAMissingFileWithALongPathIsToldAsMissing() throws {
        let long = try file("메모.txt", "a")
        XCTAssertThrowsError(try FileHandle.reading(long.deletingLastPathComponent().appending(path: "다른 것.txt"))) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileReadNoSuchFile)
        }
    }

    func testAFileWithALongPathTellsWhatItIs() throws {
        for letters in [200, 239, 240, 259, 260, 320, 600] {
            let long = try file("메모.txt", "0123456789", letters: letters)
            let values = try long.fileValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
            XCTAssertEqual(values.isRegularFile, true, "\(letters)")
            XCTAssertEqual(values.isDirectory, false, "\(letters)")
            XCTAssertEqual(values.isSymbolicLink, false, "\(letters)")
            XCTAssertEqual(values.fileSize, 10, "\(letters)")
            XCTAssertNotNil(values.contentModificationDate, "\(letters)")
            let folder = try long.deletingLastPathComponent().fileValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            XCTAssertEqual(folder.isDirectory, true, "\(letters)")
            XCTAssertEqual(folder.isRegularFile, false, "\(letters)")
            try FileManager.default.removeItem(at: long)
            XCTAssertThrowsError(try long.fileValues(forKeys: [.isRegularFileKey]), "\(letters)")
        }
    }

    func testAFileWithALongPathIsReadForReviewAndMail() async throws {
        let long = try file("note.txt", "note")
        let text = try await GitDiffService().workingText(long)
        XCTAssertEqual(text, "note")
        let checked = try GmailAttachmentFiles.check([long.nativePath], roots: [root])
        XCTAssertEqual(checked.map(\.size), [4])
        XCTAssertEqual(try GmailAttachmentFiles.load([long.nativePath], roots: [root]).map(\.data), [Data("note".utf8)])
        XCTAssertTrue(ComposerAttachmentIntake.isDirectory(long.deletingLastPathComponent()))
    }

    func testAFileWithALongPathCanBeAttachedAndSent() async throws {
        let long = try file("note.txt", "note")
        XCTAssertEqual(AttachmentFile(long)?.size, 4)
        XCTAssertEqual(AttachmentFile.head(of: long), Data("note".utf8))
        let sent = await RemoteFileUpload.send(long, mediaType: "text/plain", uploadID: "u1") { part in
            guard part.data == Data("note".utf8) else { return .failure("", RemoteError(.badRequest)) }
            var response = RemoteResponse(re: "")
            response.received = 4
            return response
        }
        XCTAssertEqual(sent, .success("u1"))
        let draft = try await BotDraftLocalFiles().read(long.nativePath)
        XCTAssertEqual(draft.size, 4)
    }

    func testAConversationWithALongPathHasItsFolder() throws {
        let long = try file("a.jsonl", #"{"type":"user","cwd":"C:\\work\\app"}"# + "\n")
        XCTAssertEqual(ClaudeConversationCatalog.workingFolder(of: long)?.nativePath, "C:\\work\\app")
    }

    func testAReceivedFileWithALongPathIsMarked() throws {
        for letters in [210, 236, 244, 258, 320] {
            let long = try file("note.txt", "note", letters: letters)
            DownloadMark.set(on: long)
            let mark = try FileHandle.reading(URL(filePath: long.nativePath + ":Zone.Identifier", directoryHint: .notDirectory))
            XCTAssertEqual(try mark.readToEnd(), Data("[ZoneTransfer]\r\nZoneId=3\r\n".utf8), "\(letters)")
            try mark.close()
            try FileManager.default.removeItem(at: long)
        }
    }

    func testAReceivedFileStaysWithinWhatOtherProgramsOpen() throws {
        let name = String(repeating: "a", count: 180) + ".pdf"
        let saved = try MailAttachmentDownload.save(Data("a".utf8), filename: name, mimeType: "application/pdf", taskID: Foundation.UUID())
        guard case let .object(fields) = saved, case let .string(path)? = fields["path"] else { return XCTFail("no path") }
        let file = URL(filePath: path)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        XCTAssertEqual(file.lastPathComponent.utf16.count, 100)
        XCTAssertEqual(file.pathExtension, "pdf")
    }

    func testAFolderThatIsTooLongIsNamedWhenAProgramCannotStart() throws {
        let name = String(repeating: "f", count: 90)
        let folder = URL(filePath: #"C:\work\"# + String(repeating: "d", count: 170) + "\\" + name, directoryHint: .isDirectory)
        let program = URL(filePath: #"C:\Tools\claude.exe"#)
        let refused = CocoaError(.fileNoSuchFile)
        let told = WindowsProgramStart.failure(refused, of: program, running: program, arguments: [], in: folder)
        XCTAssertEqual(told.localizedDescription, L10n.format(
            "The path of “%@” is too long for Windows. Move it to a folder with a shorter path.", name))
        let near = WindowsProgramStart.failure(refused, of: program, running: program, arguments: [], in: folder.deletingLastPathComponent())
        XCTAssertEqual((near as? CocoaError)?.code, .fileNoSuchFile)
        XCTAssertNotEqual(near.localizedDescription, told.localizedDescription)
    }
}
