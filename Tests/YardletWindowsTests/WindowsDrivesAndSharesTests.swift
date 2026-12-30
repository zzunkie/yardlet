import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsDrivesAndSharesTests: XCTestCase {
    private static let folders = [
        "D:\\", "D:\\work", "\\\\server\\share", "\\\\server\\share\\work", "\\\\wsl.localhost\\Ubuntu\\home\\me\\app"
    ]

    private func folder(_ path: String) -> URL { URL(filePath: path, directoryHint: .isDirectory) }

    func testAPathShownToAnotherDeviceKeepsTheServerOfAShare() {
        let shown = Self.folders.map { PathRules.windows.shownPath(of: folder($0)) }
        XCTAssertEqual(shown.suffix(4), ["D:/work", "//server/share", "//server/share/work", "//wsl.localhost/Ubuntu/home/me/app"])
        XCTAssertTrue(shown.allSatisfy(PathRules.windows.isAbsolute))
        XCTAssertEqual(PathRules.windows.withoutTrailingSlash("//?/C:/"), "//?/C:/")
        XCTAssertEqual(PathRules.windows.withoutTrailingSlash("//server/share/"), "//server/share")
    }

    func testARepositoryOnAMappedDriveKeepsItsLetter() {
        func root(_ answered: String, _ cdup: String, from workspace: String) -> String {
            GitDiffService.root(answered: folder(answered), cdup: cdup, from: folder(workspace)).nativePath
        }
        XCTAssertEqual(root("//server/share/repo", "../", from: "Z:/repo/src"), "Z:\\repo")
        XCTAssertEqual(root("//server/share/repo", "../../", from: "Z:/repo/src/app/"), "Z:\\repo")
        XCTAssertEqual(root("//server/share/repo", "", from: "Z:/repo"), "Z:\\repo")
        XCTAssertEqual(root("//server/share", "../", from: "Z:/src"), "Z:\\")
        XCTAssertEqual(root("//server/share/repo", "../../", from: "Z:/src"), "\\\\server\\share\\repo")
        XCTAssertEqual(root("//server/share/repo", "../", from: "//server/share/repo/src"), "\\\\server\\share\\repo")
        XCTAssertEqual(root("C:/work/repo", "../", from: "C:/work/repo/src"), "C:\\work\\repo")
    }

    private func shareOfThisPC(_ local: URL) throws -> URL {
        guard ProcessInfo.processInfo.environment["YARDLET_SHARE_QA"] == "1" else {
            throw XCTSkip("Set YARDLET_SHARE_QA=1 to open this PC's own drive as a share")
        }
        let path = local.nativePath
        let share = folder("\\\\localhost\\\(path.prefix(1))$\(path.dropFirst(2))")
        guard DiskLook.holdsFolder(share) else { throw XCTSkip("This account can't open this PC's own drive as a share") }
        return share
    }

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

    func testTheFilesOfAFolderOnAShareAreListed() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-share-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["one.txt", "안쪽/둘째 %20#.txt", "안쪽/deep/third.md", "node_modules/left/out.js", ".git/config"] {
            let file = root.appending(path: name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("a".utf8).write(to: file)
        }
        let share = try shareOfThisPC(root)
        let files = ["one.txt", "안쪽/deep/third.md", "안쪽/둘째 %20#.txt"]
        XCTAssertEqual(try WorkspaceFileService.index(in: share).paths.sorted(), files)
        XCTAssertEqual(WorkspaceFileListing.walkedFiles(in: share)?.sorted(), files)
        XCTAssertEqual(try WorkspaceFileService.index(in: root).paths.sorted(), files)

        let deep = share.appending(path: "안쪽/deep", directoryHint: .isDirectory)
        for words in ["하나", "둘"] {
            try KeptFile.replace(deep.appending(path: "saved.txt", directoryHint: .notDirectory), with: Data(words.utf8))
            XCTAssertEqual(try Data(contentsOf: root.appending(path: "안쪽/deep/saved.txt")), Data(words.utf8))
        }
        XCTAssertEqual(try WorkspaceFileService.index(in: deep).paths.sorted(), ["saved.txt", "third.md"])

        let gone = share.appending(path: "gone", directoryHint: .isDirectory)
        let words = L10n.format("The folder %@ can't be reached now.", gone.nativePath)
        XCTAssertThrowsError(try WorkspaceFileService.index(in: gone)) { XCTAssertEqual($0.localizedDescription, words) }
        do {
            _ = try await GitDiffService().repositoryRoot(workspaceURL: gone)
            XCTFail("There is no folder to look in")
        } catch { XCTAssertEqual(error.localizedDescription, words) }
    }

    func testALinkInAFolderOnAShareIsFoundBeforeAnUpload() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-upload-\(UUID())", directoryHint: .isDirectory)
        let elsewhere = FileManager.default.temporaryDirectory.appending(path: "yardlet-elsewhere-\(UUID())", directoryHint: .isDirectory)
        defer { [root, elsewhere].forEach { try? FileManager.default.removeItem(at: $0) } }
        for folder in [root, elsewhere] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data("a".utf8).write(to: elsewhere.appending(path: "private.txt"))
        let made = Process()
        made.executableURL = URL(filePath: "C:\\Windows\\System32\\cmd.exe")
        made.arguments = ["/c", "mklink", "/J", root.appending(path: "link").nativePath, elsewhere.nativePath]
        made.standardOutput = FileHandle.nullDevice
        try made.run()
        made.waitUntilExit()
        try XCTSkipUnless(made.terminationStatus == 0, "No junction could be made")
        let walk = try XCTUnwrap(FolderWalk(root, reading: [.isSymbolicLinkKey]))
        XCTAssertEqual(walk.next()?.isLink, true)
        XCTAssertThrowsError(try BrowserAgentWorkspaceFile.checkFolder(root.nativePath, roots: [root]))
        let share = try shareOfThisPC(root)
        XCTAssertEqual(FolderWalk(share, reading: [.isSymbolicLinkKey])?.next()?.isLink, true)
        XCTAssertThrowsError(try BrowserAgentWorkspaceFile.checkFolder(share.nativePath, roots: [share]))
    }
}
