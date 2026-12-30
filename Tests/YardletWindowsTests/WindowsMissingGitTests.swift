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

    func testVisualStudiosGitIsTheLastChoice() {
        let environment = ["Path": "C:\\tools", "ProgramFiles": "C:\\Program Files"]
        let candidates = GitExecutableLocator.windowsCandidates(environment: environment)
        XCTAssertEqual(Array(candidates.prefix(2)), ["C:\\tools\\git.exe", "C:\\Program Files\\Git\\cmd\\git.exe"])
        let inside = "\\Common7\\IDE\\CommonExtensions\\Microsoft\\TeamFoundation\\Team Explorer\\Git\\cmd\\git.exe"
        XCTAssertEqual(Array(candidates.suffix(3)), ["Community", "Professional", "Enterprise"].map {
            "C:\\Program Files\\Microsoft Visual Studio\\2022\\" + $0 + inside
        })
        XCTAssertEqual(GitExecutableLocator.preferredURL(candidates: candidates) { $0.contains("Visual Studio\\2022") }.nativePath,
                       candidates[5])
    }

    func testMissingGitIsNamedOnlyForARepository() throws {
        XCTAssertEqual(GitDiffService.withoutGit(in: root), .notARepository)
        try FileManager.default.createDirectory(at: root.appending(path: ".git"), withIntermediateDirectories: true)
        XCTAssertEqual(GitDiffService.withoutGit(in: root), .gitMissing)
        XCTAssertEqual(GitDiffServiceError.gitMissing.localizedDescription, HostWords.gitMissing)
    }
}
