import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsHeldFileTests: XCTestCase {
    private var folder = FileManager.default.temporaryDirectory
    private var root: URL { folder.appending(path: "작업 폴더", directoryHint: .isDirectory) }
    private var outside: URL { folder.appending(path: "밖", directoryHint: .isDirectory) }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-held-\(Foundation.UUID().uuidString)", directoryHint: .isDirectory)
        for made in [root, outside] { try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true) }
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func write(_ words: String, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(words.utf8).write(to: file)
    }

    private func hold(_ file: URL, sharing: Int32) throws -> HANDLE {
        let handle = file.nativePath.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(sharing), nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        let held = try XCTUnwrap(handle)
        XCTAssertNotEqual(held, INVALID_HANDLE_VALUE)
        return held
    }

    private func setAttributes(_ file: URL, _ attributes: Int32) {
        XCTAssertTrue(file.nativePath.withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, DWORD(attributes)) })
    }

    func testAFolderNobodyUsesCanGo() async throws {
        let empty = await UndeletableFiles.first(in: root)
        XCTAssertNil(empty)
        let kept = root.appending(path: "깊은/폴더/읽기 전용.txt")
        try write("하나", to: kept)
        setAttributes(kept, FILE_ATTRIBUTE_READONLY)
        defer { setAttributes(kept, FILE_ATTRIBUTE_NORMAL) }
        let found = await UndeletableFiles.first(in: root)
        XCTAssertNil(found, "a file that may only be read is not in use")
    }

    func testAFileInUseIsNamedByItsPlace() async throws {
        let file = root.appending(path: "깊은/열린 파일 😀.txt")
        try write("하나", to: file)
        let handle = try hold(file, sharing: FILE_SHARE_READ)
        defer { CloseHandle(handle) }
        let found = await UndeletableFiles.first(in: root)
        XCTAssertEqual(found, "깊은\\열린 파일 😀.txt")
    }

    func testAFileThatMayGoWhileItIsReadDoesNotCount() async throws {
        let file = root.appending(path: "읽는 중.txt")
        try write("하나", to: file)
        let handle = try hold(file, sharing: FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)
        defer { CloseHandle(handle) }
        let found = await UndeletableFiles.first(in: root)
        XCTAssertNil(found)
    }

    func testFilesBehindALinkDoNotCount() async throws {
        let file = outside.appending(path: "열린 파일.txt")
        try write("하나", to: file)
        try FileLinks.make(at: root.appending(path: "링크").nativePath, to: outside.nativePath)
        let handle = try hold(file, sharing: FILE_SHARE_READ)
        defer { CloseHandle(handle) }
        let found = await UndeletableFiles.first(in: root)
        XCTAssertNil(found)
    }

    func testRemovingALinkKeepsWhatItLeadsTo() throws {
        let file = outside.appending(path: "글.txt"), link = root.appending(path: "링크")
        try write("소중한 글", to: file)
        for path in [link.nativePath, link.path(percentEncoded: false)] {
            try FileLinks.make(at: path, to: outside.path(percentEncoded: false))
            XCTAssertNotNil(FileLinks.destination(at: path))
            XCTAssertEqual(try String(contentsOf: link.appending(path: "글.txt"), encoding: .utf8), "소중한 글")
            XCTAssertTrue(FileLinks.remove(at: path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: link.nativePath))
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "소중한 글")
        }
    }

    func testOnlyALinkIsRemovedAsOne() throws {
        let file = root.appending(path: "글.txt")
        try write("글", to: file)
        for path in [root, file, root.appending(path: "없음")].map(\.nativePath) {
            XCTAssertNil(FileLinks.destination(at: path), path)
            XCTAssertFalse(FileLinks.remove(at: path), path)
        }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "글")
    }

    func testALinkIsMadeNeitherToNothingNorOverSomething() throws {
        let link = root.appending(path: "링크"), kept = root.appending(path: "폴더/글.txt")
        XCTAssertThrowsError(try FileLinks.make(at: link.nativePath, to: folder.appending(path: "없음").nativePath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: link.nativePath))
        try write("글", to: kept)
        XCTAssertThrowsError(try FileLinks.make(at: kept.deletingLastPathComponent().nativePath, to: outside.nativePath))
        XCTAssertThrowsError(try FileLinks.make(at: kept.nativePath, to: outside.nativePath))
        XCTAssertEqual(try String(contentsOf: kept, encoding: .utf8), "글")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.nativePath), [])
    }

    func testOnlyAnEmptyFolderIsRemovedAsOne() throws {
        let file = root.appending(path: "폴더/글.txt"), full = file.deletingLastPathComponent().nativePath
        try write("글", to: file)
        XCTAssertFalse(FileLinks.removeEmptyFolder(at: full))
        XCTAssertFalse(FileLinks.removeEmptyFolder(at: file.nativePath))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "글")
        XCTAssertTrue(FileLinks.removeEmptyFolder(at: outside.path(percentEncoded: false)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.nativePath))
        XCTAssertFalse(FileLinks.removeEmptyFolder(at: outside.nativePath))
    }

    func testAPrivateFileIsMadeOnceAndNeverReplaced() throws {
        let files = ScopedFiles(root: root), file = root.appending(path: "메모/오늘 😀.md")
        XCTAssertTrue(files.createPrivateFile(["메모", "오늘 😀.md"]))
        XCTAssertEqual(try Data(contentsOf: file), Data())
        try write("글", to: file)
        XCTAssertFalse(files.createPrivateFile(["메모", "오늘 😀.md"]))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "글")
        XCTAssertTrue(files.createPrivateFile(["메모", "내일.md"]))
    }

    func testAPrivateFileStaysInItsFolder() throws {
        let files = ScopedFiles(root: root)
        for path in [[], ["a.md"], ["..", "a.md"], ["x", ".."], ["x", "..\\a.md"], ["x", "a/b.md"], ["x", ""], ["", "a.md"],
                     ["x", "a.md:hidden"], ["x", "CON"], ["x", "nul.md"], ["x", "a.md."], ["x", "a\u{0}b"],
                     ["gone", "x", "a.md"]] {
            XCTAssertFalse(files.createPrivateFile(path), "\(path)")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.nativePath), [])
        try FileLinks.make(at: root.appending(path: "링크").nativePath, to: outside.nativePath)
        XCTAssertFalse(files.createPrivateFile(["링크", "a.md"]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.nativePath), [])
    }
}
