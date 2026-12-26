import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsMissingGitTests: XCTestCase {
    private var root = FileManager.default.temporaryDirectory
    private var missing: URL { root.appending(path: "없는 Git/git.exe") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-no-git-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func testGitInstalledLaterIsFound() throws {
        let installed = root.appending(path: "git.exe")
        XCTAssertEqual(GitExecutableLocator.current(missing, preferred: { installed }), installed)
        try Data().write(to: installed)
        XCTAssertFalse(GitExecutableLocator.isMissing(installed))
        XCTAssertEqual(GitExecutableLocator.current(installed, preferred: { self.missing }), installed)
    }

    func testMissingGitIsNamedOnlyForARepository() throws {
        XCTAssertEqual(GitDiffService.withoutGit(in: root), .notARepository)
        try FileManager.default.createDirectory(at: root.appending(path: ".git"), withIntermediateDirectories: true)
        XCTAssertEqual(GitDiffService.withoutGit(in: root), .gitMissing)
        XCTAssertEqual(GitDiffServiceError.gitMissing.localizedDescription, HostWords.gitMissing)
    }
}
