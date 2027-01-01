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

    func testBuildOutputIsListedAfterTheSources() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-solution-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ path: String) throws {
            let file = root.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        for number in 1...12 { try write("bin/\(number).dll") }
        try write("packages/one/lib.dll")
        try write("src/a.cs")
        XCTAssertEqual(Set(try WorkspaceFileService.index(in: root, limit: 2).paths), ["packages/one/lib.dll", "src/a.cs"])
        try write("Shop.sln")
        let limited = try WorkspaceFileService.index(in: root, limit: 3)
        XCTAssertTrue(limited.isLimited)
        XCTAssertTrue(limited.paths.contains("src/a.cs"))
        XCTAssertTrue(limited.paths.contains("Shop.sln"))
        let whole = try WorkspaceFileService.index(in: root)
        XCTAssertEqual(Set(whole.paths), Set((1...12).map { "bin/\($0).dll" } + ["packages/one/lib.dll", "Shop.sln", "src/a.cs"]))
        XCTAssertEqual(whole.paths, whole.paths.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        XCTAssertFalse(whole.isLimited)
    }

    func testAUserFolderIsSearchedBeforeItsProgramData() throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "yardlet-home-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: home) }
        for path in [".cache/1", ".cache/2", ".tool/3", "AppData/Local/4", "AppData/Roaming/5", "Desktop/report.txt", "Work/.github/a.yml",
                     ".git/objects/a", ".venv/Lib/b.py"] {
            let file = home.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        let last = FoldersReadLast(in: home, home: home, environment: [:])
        let near: Set = ["Desktop/report.txt", "Work/.github/a.yml"]
        XCTAssertEqual(Set(try WorkspaceFileService.index(in: home, limit: 2, last: last).paths), near)
        XCTAssertEqual(Set(try XCTUnwrap(WorkspaceFileListing.walkedFiles(in: home, limit: 2, last: last))), near)
        XCTAssertEqual(try WorkspaceFileService.index(in: home, last: last).paths.count, 7)
        XCTAssertEqual(WorkspaceFileListing.walkedFiles(in: home, last: last)?.count, 7)
    }

    func testOnlyFoldersOfWindowsAndOfProgramsAreReadLast() {
        let home = URL(filePath: "C:\\Users\\me", directoryHint: .isDirectory)
        let windows = ["SystemRoot": "C:\\Windows", "ProgramFiles": "C:\\Program Files", "ProgramData": "C:\\ProgramData"]
        func isLast(_ folder: String, in root: String) -> Bool {
            FoldersReadLast(in: URL(filePath: root, directoryHint: .isDirectory), home: home, environment: windows)
                .contains(URL(filePath: folder, directoryHint: .isDirectory))
        }
        for folder in ["C:\\WINDOWS", "C:\\Program Files", "C:\\ProgramData", "C:\\Users\\me\\AppData", "C:\\Users\\me\\.cargo"] {
            XCTAssertTrue(isLast(folder, in: "C:\\"), folder)
        }
        XCTAssertTrue(isLast("C:\\Users\\me\\AppData", in: "C:\\Users\\me"))
        for folder in ["C:\\work", "C:\\Users", "C:\\Users\\me\\Desktop", "C:\\work\\.github", "D:\\Windows"] {
            XCTAssertFalse(isLast(folder, in: "C:\\"), folder)
        }
        XCTAssertFalse(isLast("C:\\Users\\me\\AppData", in: "C:\\Users\\me\\AppData"))
        XCTAssertFalse(isLast("C:\\Users\\me\\app\\.git", in: "C:\\Users\\me\\app"))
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
