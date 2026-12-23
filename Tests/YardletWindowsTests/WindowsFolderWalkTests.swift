import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsFolderWalkTests: XCTestCase {
    private func parents(of path: String) -> [String] {
        var folders: [String] = []
        var folder = URL(filePath: path, directoryHint: .isDirectory)
        while let parent = folder.parentFolder, folders.count < 20 {
            folders.append(parent.nativePath)
            folder = parent
        }
        return folders
    }

    func testAWalkUpEndsAtTheDrive() {
        XCTAssertEqual(parents(of: "C:\\work\\app\\src"), ["C:\\work\\app", "C:\\work", "C:\\"])
        XCTAssertEqual(parents(of: "C:\\"), [])
        XCTAssertEqual(parents(of: "\\\\server\\share\\work\\app"), ["\\\\server\\share\\work", "\\\\server\\share"])
        XCTAssertEqual(parents(of: "\\\\server\\share"), [])
        XCTAssertEqual(PathRules.windows.parent(of: "C:\\work\\app\\..\\src\\"), "C:/work")
        XCTAssertNil(PathRules.windows.parent(of: "work\\app"))
    }

    func testAFolderOnADriveThatIsNotThereStillCompares() throws {
        let drive = try XCTUnwrap("QRSTUVWXYZ".first { !FileManager.default.fileExists(atPath: "\($0):\\") })
        let folder = URL(filePath: "\(drive):\\work\\app", directoryHint: .isDirectory)
        let other = URL(filePath: "\(drive):\\work\\other", directoryHint: .isDirectory)
        XCTAssertEqual(TaskWorktreeService.comparablePath(folder), TaskWorktreeService.comparablePath(folder))
        XCTAssertNotEqual(TaskWorktreeService.comparablePath(folder), TaskWorktreeService.comparablePath(other))
    }

    func testAFolderInsideARepositoryIsFoundAndOneOutsideIsNot() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-walk-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let inside = root.appending(path: "repository/src/app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appending(path: "repository/.git"), withIntermediateDirectories: true)
        XCTAssertTrue(CodexComposerCommands.isInsideGitRepository(inside))
        XCTAssertFalse(CodexComposerCommands.isInsideGitRepository(URL(filePath: "C:\\no-such-folder\\app")))
    }

    func testInstructionFilesAreLookedForUpToTheDrive() {
        let folder = URL(filePath: "C:\\work\\app", directoryHint: .isDirectory)
        XCTAssertEqual(InstructionSourceProjection.folderChain(from: folder).map(\.nativePath), ["C:\\work\\app", "C:\\work", "C:\\"])
        XCTAssertEqual(InstructionSourceProjection.folderChain(from: URL(filePath: "C:\\", directoryHint: .isDirectory)).count, 1)
    }

    func testAWorktreeNameThatNoFolderHasIsNotFound() {
        let folder = URL(filePath: "C:\\work\\app", directoryHint: .isDirectory)
        XCTAssertNil(TaskWorktreeService().worktreeURL(containing: folder, named: "another-tree"))
        XCTAssertEqual(TaskWorktreeService().worktreeURL(containing: folder.appending(path: "src"), named: "app")?.lastPathComponent, "app")
        XCTAssertEqual(TaskWorktreeService().worktreeURL(containing: folder, named: "work")?.nativePath, "C:\\work")
    }
}
