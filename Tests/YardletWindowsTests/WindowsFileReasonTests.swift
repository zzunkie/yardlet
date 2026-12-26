import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsFileReasonTests: XCTestCase {
    private var root = FileManager.default.temporaryDirectory

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "yardlet 이유 \(Foundation.UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private func reason(for path: String) -> String? {
        do { _ = try WorkspaceFileService.read(.init(relativePath: path), in: root) } catch {
            return WorkspaceFileError.words(for: error)
        }
        return nil
    }

    func testAFileThatCannotBeReadSaysWhyInTheAppsLanguage() throws {
        XCTAssertEqual(reason(for: "없는 파일.txt"), L10n.string("This file doesn't exist."))
        XCTAssertEqual(reason(for: "없는 폴더/a.txt"), L10n.string("This file doesn't exist."))

        let file = root.appending(path: "메모.txt")
        try Data("하나\n".utf8).write(to: file)
        XCTAssertNil(reason(for: "메모.txt"))
        let handle = file.nativePath.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), 0, nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        XCTAssertNotEqual(handle, INVALID_HANDLE_VALUE)
        defer { CloseHandle(handle) }
        XCTAssertEqual(reason(for: "메모.txt"),
                       L10n.format("Another program has “%@” open. Close it there, then try again.", "메모.txt"))
    }

    func testAFileWithALongPathIsReadAndSaved() throws {
        let folders = Array(repeating: String(repeating: "가", count: 60), count: 5).joined(separator: "/")
        let path = folders + "/메모.txt", folder = root.appending(path: folders, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("하나\n".utf8).write(to: root.appending(path: path))
        let document = try WorkspaceFileService.read(.init(relativePath: path), in: root)
        XCTAssertEqual(document.text, "하나\n")
        let saved = try WorkspaceFileService.save(path: path, text: "둘\n", expectedDigest: XCTUnwrap(document.sourceDigest),
                                                  encoding: .utf8, in: root)
        XCTAssertEqual(saved.text, "둘\n")
        XCTAssertEqual(try Data(contentsOf: root.appending(path: path)), Data("둘\n".utf8))
    }

    func testALongPathThroughAJunctionIsNeitherReadNorSaved() throws {
        let folders = Array(repeating: String(repeating: "a", count: 60), count: 5).joined(separator: "/")
        let work = root.appending(path: "work", directoryHint: .isDirectory), file = root.appending(path: "other/" + folders + "/a.txt")
        for folder in [work, file.deletingLastPathComponent()] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("secret".utf8).write(to: file)
        try FileLinks.make(at: work.appending(path: "jump").nativePath, to: root.appending(path: "other").nativePath)
        let path = "jump/" + folders + "/a.txt"
        XCTAssertThrowsError(try WorkspaceFileService.read(.init(relativePath: path), in: work))
        XCTAssertThrowsError(try WorkspaceFileService.save(
            path: path, text: "x", expectedDigest: WorkspaceFileService.digest(Data("secret".utf8)), encoding: .utf8, in: work))
        XCTAssertEqual(try Data(contentsOf: file), Data("secret".utf8))
    }

    func testAReadOnlyFileSaysSoWhenItIsSaved() throws {
        let file = root.appending(path: "메모.txt")
        try Data("하나".utf8).write(to: file)
        func mark(_ attributes: Int32) { _ = file.nativePath.withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, DWORD(attributes)) } }
        mark(FILE_ATTRIBUTE_READONLY)
        defer { mark(FILE_ATTRIBUTE_NORMAL) }
        XCTAssertThrowsError(try WorkspaceFileService.save(
            path: "메모.txt", text: "둘", expectedDigest: WorkspaceFileService.digest(Data("하나".utf8)), encoding: .utf8, in: root)) {
            XCTAssertEqual($0.localizedDescription, L10n.format(
                "“%@” is read-only. Turn off Read-only in its properties in File Explorer, then save again.", "메모.txt"))
        }
        XCTAssertEqual(try Data(contentsOf: file), Data("하나".utf8))
    }

    func testTheAppsOwnReasonsStayAsTheyAre() {
        XCTAssertEqual(WorkspaceFileError.words(for: WorkspaceFileError.notAFile), WorkspaceFileError.notAFile.localizedDescription)
    }
}
