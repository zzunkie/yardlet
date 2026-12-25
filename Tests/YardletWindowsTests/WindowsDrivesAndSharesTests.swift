import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsDrivesAndSharesTests: XCTestCase {
    private static let folders = [
        "D:\\", "D:\\work", "\\\\server\\share", "\\\\server\\share\\work", "\\\\wsl.localhost\\Ubuntu\\home\\me\\app"
    ]

    private func folder(_ path: String) -> URL { URL(filePath: path, directoryHint: .isDirectory) }

    func testAProjectAndATaskStayInTheChosenDriveOrShare() {
        for path in Self.folders {
            let project = Project(name: "", primaryRoot: folder(path))
            let program = URL(filePath: "C:\\claude.exe")
            let session = SessionRecord(harness: .claudeCode, workspaceURL: folder(path), runtimeExecutableURL: program, title: "")
            XCTAssertEqual(project.primaryRoot.nativePath, path)
            XCTAssertEqual(session.workspaceURL.nativePath, path)
            XCTAssertEqual(ProjectSidebarPresentation.displayPath(for: folder(path)), path)
            XCTAssertTrue(project.contains(root: folder(path.lowercased())), path)
            XCTAssertTrue(Project.isSamePath(project.primaryRoot, session.workspaceURL), path)
        }
        XCTAssertFalse(Project.isSamePath(folder("D:\\"), folder("E:\\")))
        XCTAssertFalse(Project.isSamePath(folder("\\\\server\\share\\work"), folder("\\\\other\\share\\work")))
    }

    func testADriveAndAShareAreNamedAfterThemselves() {
        let names = Self.folders.map { Project(name: "", primaryRoot: folder($0)).name }
        XCTAssertEqual(names, ["D:", "work", "share", "work", "app"])
    }

    func testAShareWrittenAsAnAddressIsTheSameFolder() throws {
        let address = try XCTUnwrap(URL(string: "file://server/share/work/"))
        XCTAssertTrue(Project.isSamePath(address, folder("\\\\server\\share\\work")))
        XCTAssertEqual(PathRules.windows.standardized(address).nativePath, "\\\\server\\share\\work")
    }

    func testAPlaceIsWrittenWithItsDriveOrShare() {
        let rules = PathRules.windows
        for (path, place) in [
            ("/D:/", "D:/"), ("/D:", "D:/"), ("D:\\work\\..", "D:/"), ("\\\\?\\D:\\", "D:/"), ("\\\\?\\D:\\work\\a", "D:/work/a"),
            ("//server/share/", "//server/share"), ("\\\\server\\share\\a\\..\\b\\", "//server/share/b"),
            ("\\\\server\\share\\..\\..", "//server/share"), ("\\\\?\\UNC\\server\\share\\a", "//server/share/a")
        ] {
            XCTAssertEqual(rules.placeOfItsOwn(path), place, path)
        }
        for path in ["D:\\work", "/D:/work/", "D:", "work", "/", "\\\\server", "\\\\.\\pipe\\name"] {
            XCTAssertNil(rules.placeOfItsOwn(path), path)
        }
        XCTAssertNil(PathRules.posix.placeOfItsOwn("//server/share"))
    }

    func testOnlyADriveKeepsItsLastSlash() {
        let rules = PathRules.windows
        XCTAssertEqual(rules.withoutTrailingSlash("/D:/"), "/D:/")
        XCTAssertEqual(rules.withoutTrailingSlash("/D:/work/"), "/D:/work")
        XCTAssertEqual(rules.withoutTrailingSlash("//server/share/"), "//server/share")
        XCTAssertEqual(PathRules.posix.withoutTrailingSlash("/D:/"), "/D:")
        XCTAssertEqual(PathRules.posix.withoutTrailingSlash("/"), "/")
        XCTAssertEqual(PathRules.current.nativePath(ShellLaunchEnvironment.directoryPath(folder("D:\\"))), "D:\\")
    }

    func testTheDriveOfThisWindowsKeepsItsPathWhenLinksAreFollowed() throws {
        let drive = try XCTUnwrap(ProcessInfo.processInfo.environment["SystemDrive"]) + "\\"
        XCTAssertEqual(PathRules.windows.resolvingLinks(folder(drive)).nativePath, drive)
    }

    func testARepositoryIsFoundAtTheTopOfADriveAndOfAShare() {
        for (path, top) in [("D:\\", "/D:"), ("D:\\work\\app", "/D:"), ("\\\\server\\share\\app", "//server/share")] {
            let reader = GitMetadataReader(
                kind: { $0 == top + "/.git" ? .directory : nil },
                text: { $0 == top + "/.git/HEAD" ? "ref: refs/heads/main\n" : nil })
            XCTAssertEqual(GitWorktreeOriginResolver.currentBranch(folder(path), reader: reader), "main", path)
        }
    }

    func testClaudeCodesFolderNameHoldsTheWholePlace() {
        XCTAssertEqual(Self.folders.map { ClaudeConversationCatalog.projectFolderName(for: folder($0)) },
                       ["D--", "D--work", "--server-share", "--server-share-work", "--wsl-localhost-Ubuntu-home-me-app"])
    }

    func testAnAddressOnAShareOpensOnlyFromATaskThere() throws {
        let page = try XCTUnwrap(URL(string: "file://server/share/work/page.html"))
        XCTAssertEqual(WorkspaceFileLocation.webPage(page, in: folder("\\\\server\\share\\work"))?.nativePath,
                       "\\\\server\\share\\work\\page.html")
        XCTAssertNil(WorkspaceFileLocation.webPage(page, in: folder("\\\\other\\share\\work")))
        XCTAssertNil(WorkspaceFileLocation.webPage(page, in: folder("D:\\work")))
    }

    func testTheRecycleBinOfADriveIsNotListed() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-drive-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["$RECYCLE.BIN", "System Volume Information", "work"] {
            try FileManager.default.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true)
            try Data("a".utf8).write(to: root.appending(path: name + "/a.txt"))
        }
        XCTAssertEqual(try WorkspaceFileService.index(in: root).paths, ["work/a.txt"])
        XCTAssertEqual(WorkspaceFileListing.walkedFiles(in: root), ["work/a.txt"])
    }
}
