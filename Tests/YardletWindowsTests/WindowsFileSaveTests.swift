import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsFileSaveTests: XCTestCase {
    private struct Refusal: Error {}

    private var root = FileManager.default.temporaryDirectory

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "yardlet 저장 \(Foundation.UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "문서"), withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private func save(_ path: String, _ words: String, over reviewed: String, most: Int = 1_000,
                      authorize: () throws -> Void = {}) throws {
        try WorkspaceFileReplacement.replace(path: path, in: root, with: Data(words.utf8),
                                             expectedDigest: WorkspaceFileReplacement.digest(Data(reviewed.utf8)),
                                             maximumBytes: most, authorize: authorize)
    }

    private func failure(_ body: () throws -> Void) -> WorkspaceFileError? {
        do { try body() } catch { return error as? WorkspaceFileError }
        return nil
    }

    private var names: [String] {
        get throws { try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "문서").nativePath).sorted() }
    }

    func testAFileOfAnyNameIsSavedWhole() throws {
        let file = root.appending(path: "문서/메모 😀.md")
        try Data("첫 줄\r\n".utf8).write(to: file)
        try save("문서/메모 😀.md", "둘째 줄\r\n😀", over: "첫 줄\r\n")
        XCTAssertEqual(try Data(contentsOf: file), Data("둘째 줄\r\n😀".utf8))
        try save("문서\\메모 😀.md", "", over: "둘째 줄\r\n😀")
        XCTAssertEqual(try Data(contentsOf: file), Data())
        let long = String(repeating: "가나다\n", count: 250_000)
        try save("문서/메모 😀.md", long, over: "")
        XCTAssertEqual(try Data(contentsOf: file), Data(long.utf8))
        XCTAssertEqual(try names, ["메모 😀.md"])
    }

    func testAFileIsReplacedWithoutChangingItsRightsOnlyWhenTheyAreTheSame() throws {
        let files = try ["a", "b"].map { name in
            let file = root.appending(path: name)
            try Data().write(to: file)
            return file
        }
        func sameAccess() throws -> Bool {
            let handles = try files.map { file in
                let handle = file.nativePath.withCString(encodedAs: UTF16.self) {
                    CreateFileW($0, DWORD(READ_CONTROL), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil, DWORD(OPEN_EXISTING), 0, nil)
                }
                return try XCTUnwrap(handle == INVALID_HANDLE_VALUE ? nil : handle)
            }
            defer { for handle in handles { CloseHandle(handle) } }
            return WorkspaceFileReplacement.hasSameAccess(handles[0], handles[1])
        }
        XCTAssertTrue(try sameAccess())
        var descriptor: PSECURITY_DESCRIPTOR?
        XCTAssertTrue("D:P(A;;FA;;;WD)".withCString(encodedAs: UTF16.self) {
            ConvertStringSecurityDescriptorToSecurityDescriptorW($0, 1, &descriptor, nil)
        })
        defer { LocalFree(descriptor) }
        XCTAssertTrue(files[1].nativePath.withCString(encodedAs: UTF16.self) {
            SetFileSecurityW($0, DWORD(DACL_SECURITY_INFORMATION), descriptor)
        })
        XCTAssertFalse(try sameAccess())
    }

    func testAFileThatMayOnlyBeReadIsLeftAlone() throws {
        let file = root.appending(path: "문서/a.txt")
        try Data("one".utf8).write(to: file)
        func mark(_ attributes: Int32) {
            XCTAssertTrue(file.nativePath.withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, DWORD(attributes)) })
        }
        mark(FILE_ATTRIBUTE_READONLY)
        defer { mark(FILE_ATTRIBUTE_NORMAL) }
        XCTAssertThrowsError(try save("문서/a.txt", "two", over: "one")) {
            XCTAssertEqual($0.localizedDescription, WindowsFileOpening.readOnly("a.txt").localizedDescription)
        }
        XCTAssertEqual(try Data(contentsOf: file), Data("one".utf8))
        XCTAssertEqual(try names, ["a.txt"])
    }

    func testAFileThatGrewPastWhatWasReadIsLeftAlone() throws {
        let file = root.appending(path: "문서/a.txt")
        try Data("one and more".utf8).write(to: file)
        XCTAssertEqual(failure { try save("문서/a.txt", "two", over: "one", most: 3) }, .changedOnDisk)
        XCTAssertEqual(try Data(contentsOf: file), Data("one and more".utf8))
        try save("문서/a.txt", "two", over: "one and more", most: 12)
        XCTAssertEqual(try Data(contentsOf: file), Data("two".utf8))
    }

    func testAFileAnotherProgramReadsForAMomentIsSavedAfterIt() throws {
        let file = root.appending(path: "문서/a.txt"), shared = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE)
        try Data("one".utf8).write(to: file)
        func reader() throws -> HANDLE {
            let handle = file.nativePath.withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(GENERIC_READ), shared, nil, DWORD(OPEN_EXISTING), 0, nil)
            }
            return try XCTUnwrap(handle == INVALID_HANDLE_VALUE ? nil : handle)
        }
        func save(_ words: String, over reviewed: String, pause: (TimeInterval) -> Void) throws {
            try WorkspaceFileReplacement.replace(path: "문서/a.txt", in: root, with: Data(words.utf8),
                                                 expectedDigest: WorkspaceFileReplacement.digest(Data(reviewed.utf8)),
                                                 maximumBytes: 1_000, pause: pause)
        }
        var held = try reader(), pauses = 0
        try save("two", over: "one") { _ in
            pauses += 1
            if pauses == 2 { CloseHandle(held) }
        }
        XCTAssertEqual(pauses, 2)
        XCTAssertEqual(try Data(contentsOf: file), Data("two".utf8))

        held = try reader()
        pauses = 0
        XCTAssertThrowsError(try save("three", over: "two") { _ in pauses += 1 })
        CloseHandle(held)
        XCTAssertEqual(pauses, 4)
        XCTAssertEqual(try Data(contentsOf: file), Data("two".utf8))
        XCTAssertEqual(try names, ["a.txt"])

        pauses = 0
        XCTAssertThrowsError(try save("three", over: "one") { _ in pauses += 1 })
        XCTAssertEqual(pauses, 0)
    }

    func testARefusedSaveLeavesNothingBehind() throws {
        let file = root.appending(path: "문서/a.txt")
        try Data("one".utf8).write(to: file)
        XCTAssertThrowsError(try save("문서/a.txt", "two", over: "one") { throw Refusal() }) { XCTAssertTrue($0 is Refusal) }
        XCTAssertEqual(try Data(contentsOf: file), Data("one".utf8))
        XCTAssertEqual(try names, ["a.txt"])
    }

    func testOnlyAFileOfTheFolderIsSaved() throws {
        try Data("one".utf8).write(to: root.appending(path: "문서/a.txt"))
        for path in ["문서", "문서/", "문서/gone.txt"] { XCTAssertThrowsError(try save(path, "two", over: "one"), path) }
        for path in ["", "없음/a.txt", "문서/a.txt:stream", "문서/a.txt.", "문서/a.txt ", "문서/NUL",
                     root.appending(path: "문서/a.txt").nativePath] {
            XCTAssertEqual(failure { try save(path, "two", over: "one") }, .notWritable, path)
        }
        XCTAssertEqual(try Data(contentsOf: root.appending(path: "문서/a.txt")), Data("one".utf8))
        XCTAssertEqual(try names, ["a.txt"])
    }
}
