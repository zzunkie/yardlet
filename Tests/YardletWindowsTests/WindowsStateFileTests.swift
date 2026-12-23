import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsStateFileTests: XCTestCase {
    private var folder: URL!
    private var file: URL { folder.appending(path: "state.json") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-state-\(Foundation.UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: file)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    func testAFileAnotherProgramReadsForAMomentIsSaved() throws {
        let reader = try openedByAnotherProgram()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { CloseHandle(reader.handle) }
        try StateFile.write(Data("new".utf8), to: file)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "new")
    }

    func testAFileThatStaysOpenIsReportedAsNotSaved() throws {
        let reader = try openedByAnotherProgram()
        defer { CloseHandle(reader.handle) }
        XCTAssertThrowsError(try StateFile.write(Data("new".utf8), to: file))
    }

    private struct Reader: @unchecked Sendable {
        let handle: HANDLE
    }

    private func openedByAnotherProgram() throws -> Reader {
        let handle = file.withUnsafeFileSystemRepresentation { path in
            String(cString: path!).withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), 0, nil)
            }
        }
        return Reader(handle: try XCTUnwrap(handle == INVALID_HANDLE_VALUE ? nil : handle))
    }
}
