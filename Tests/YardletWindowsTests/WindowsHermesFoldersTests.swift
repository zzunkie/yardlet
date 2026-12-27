import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsHermesFoldersTests: XCTestCase {
    private var root = URL(filePath: "/")

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "hermes-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "profiles/alpha"), withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testTheFolderSetForHermesIsUsedWhenItNamesADrive() {
        let chosen = HermesProfileFolders.live(environment: ["HERMES_HOME": root.nativePath])
        XCTAssertEqual(chosen.root.nativePath, root.nativePath)
        let usual = HermesProfileFolders.live(environment: [:]).root
        for other in ["hermes", "", root.nativePath + "\\Profiles\\alpha"] {
            XCTAssertEqual(HermesProfileFolders.live(environment: ["HERMES_HOME": other]).root, usual, other)
        }
    }

    func testAProfileIsKnownHoweverItsPathIsWritten() {
        let folders = HermesProfileFolders(root: root)
        let native = root.appending(path: "profiles/alpha").nativePath
        for path in [native, native + "\\", native.replacingOccurrences(of: "\\", with: "/"), native.uppercased()] {
            XCTAssertTrue(folders.isProfileFolder(path, named: "alpha"), path)
        }
        for path in [root.nativePath, "profiles\\alpha", "\\profiles\\alpha", "\\\\server\\share\\profiles\\alpha", ""] {
            XCTAssertFalse(folders.isProfileFolder(path, named: "alpha"), path)
        }
        XCTAssertFalse(folders.isProfileFolder(root.appending(path: "profiles/beta").nativePath, named: "beta"))
    }

    func testAMemoryFileIsReadWrittenAndFoundMissing() throws {
        let files = HermesMemoryFiles(folders: HermesProfileFolders(root: root))
        let empty = try files.read(.user, profile: "alpha")
        XCTAssertEqual(empty.revision, HermesMemoryFiles.absent)
        let written = try files.write(.user, text: "One\nTwo\n", replacing: empty.revision, profile: "alpha")
        XCTAssertEqual(try files.read(.user, profile: "alpha"), written)
        XCTAssertThrowsError(try files.write(.user, text: "Other", replacing: empty.revision, profile: "alpha"))
        XCTAssertEqual(try files.read(.user, profile: "alpha").text, "One\nTwo\n")
    }
}
