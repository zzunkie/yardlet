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

    func testOnlyOldUnfinishedSavesAreRemoved() throws {
        let inside = folder.appending(path: "drafts", directoryHint: .isDirectory)
        let deeper = inside.appending(path: "task", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: deeper, withIntermediateDirectories: true)
        let old = [folder.appending(path: ".dat.nosync3A58.a23940"), inside.appending(path: ".dat.nosync1C.b00001")]
        let kept = [folder.appending(path: ".dat.nosync3A58.a23941"), folder.appending(path: ".dat.nosync.txt"),
                    folder.appending(path: "x.dat.nosync3A58.a23940"), deeper.appending(path: ".dat.nosync3A58.a23940")]
        for url in old + kept { try Data("a".utf8).write(to: url) }
        let now = Date()
        for url in old + kept.dropFirst() {
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-1_000)],
                                                  ofItemAtPath: url.path(percentEncoded: false))
        }
        XCTAssertEqual(WindowsUnfinishedSaves.remove(in: folder, before: now.addingTimeInterval(-500)), 2)
        XCTAssertEqual(old.filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }, [])
        XCTAssertEqual(kept.filter { !FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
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
