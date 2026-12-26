import Foundation
import UWP
@preconcurrency import WindowsFoundation
import XCTest
@testable import NativeHarnessClient

final class WindowsDroppedFilesTests: XCTestCase {
    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "yardlet drops \(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @MainActor
    func testDroppedFilesAndFoldersKeepTheirPaths() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "메모 1.txt", directoryHint: .notDirectory)
        let inner = folder.appending(path: "사진", directoryHint: .isDirectory)
        try Data("note".utf8).write(to: file)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: false)
        let stored = try await StorageFolder.getFolderFromPathAsync(folder.nativePath)?.get()
        let items = try await stored?.getItemsAsync()?.get()
        let package = DataPackage()
        try package.setStorageItems(XCTUnwrap(items))
        let view = try XCTUnwrap(package.getView())
        XCTAssertTrue(WindowsClipboard.holdsAttachment(view))
        guard case let .files(urls)? = await WindowsClipboard.attachments(in: view).first else { return XCTFail("no files") }
        let read = Dictionary(uniqueKeysWithValues: urls.map { ($0.nativePath.lowercased(), $0.hasDirectoryPath) })
        XCTAssertEqual(read, [file.nativePath.lowercased(): false, inner.nativePath.lowercased(): true])
    }

    @MainActor
    func testADroppedPictureIsReadAsAPNG() async throws {
        let made = try await WindowsPixels(bytes: [UInt8](repeating: 120, count: 6 * 4 * 4), width: 6, height: 4).png()
        let stream = try await WindowsStreams.stream(XCTUnwrap(made))
        let package = DataPackage()
        try package.setBitmap(RandomAccessStreamReference.createFromStream(stream))
        let view = try XCTUnwrap(package.getView())
        XCTAssertTrue(WindowsClipboard.holdsAttachment(view))
        guard case let .png(png)? = await WindowsClipboard.attachments(in: view).first else { return XCTFail("no picture") }
        let read = try await WindowsPixels.upright(png)
        XCTAssertEqual([read?.width, read?.height], [6, 4])
    }

    @MainActor
    func testDroppedTextIsLeftToTheMessageBox() async throws {
        let package = DataPackage()
        try package.setText("C:\\notes.txt")
        let view = try XCTUnwrap(package.getView())
        XCTAssertFalse(WindowsClipboard.holdsAttachment(view))
        let found = await WindowsClipboard.attachments(in: view)
        XCTAssertEqual(found, [])
    }
}
