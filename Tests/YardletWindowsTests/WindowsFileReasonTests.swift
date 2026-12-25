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
        XCTAssertEqual(reason(for: "메모.txt"), L10n.string("This file can't be read now. Another program may have it open."))
    }

    func testTheAppsOwnReasonsStayAsTheyAre() {
        XCTAssertEqual(WorkspaceFileError.words(for: WorkspaceFileError.notAFile), WorkspaceFileError.notAFile.localizedDescription)
    }
}
