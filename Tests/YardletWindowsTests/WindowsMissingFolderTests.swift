import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsMissingFolderTests: XCTestCase {
    private var root = FileManager.default.temporaryDirectory

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-missing-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func folder(_ path: String) -> URL { URL(filePath: path, directoryHint: .isDirectory) }

    func testATasksEmptyFolderIsMadeAgainWhereItsParentIs() throws {
        let gone = root.appending(path: "가게 앱", directoryHint: .isDirectory)
        XCTAssertTrue(MissingTaskDirectory.canCreate(gone))
        try MissingTaskDirectory.create(gone)
        XCTAssertNil(TaskFolderMissing(workspaceURL: gone))
        XCTAssertFalse(MissingTaskDirectory.canCreate(gone))
        XCTAssertThrowsError(try MissingTaskDirectory.create(gone))
        XCTAssertFalse(MissingTaskDirectory.canCreate(root.appending(path: "no parent/child", directoryHint: .isDirectory)))
    }

    func testWindowsOwnFoldersAndOtherPeoplesAreLeftAlone() throws {
        let environment = ProcessInfo.processInfo.environment
        for name in ["SystemRoot", "ProgramFiles", "ProgramData"] {
            let place = try XCTUnwrap(environment[name])
            XCTAssertFalse(MissingTaskDirectory.canCreate(folder(place + "\\yardlet-missing")), place)
        }
        let people = try XCTUnwrap(environment["PUBLIC"].flatMap(PathRules.windows.parent))
        XCTAssertFalse(MissingTaskDirectory.canCreate(folder(people + "\\yardlet-missing")))
        XCTAssertFalse(MissingTaskDirectory.canCreate(folder("\\\\server\\share\\yardlet-missing")))
    }

    func testAFolderOnADriveThatIsNotThereIsNotGone() throws {
        let taken = Set((0..<26).filter { GetLogicalDrives() & (1 << $0) != 0 })
        let free = try XCTUnwrap((0..<26).reversed().first { !taken.contains($0) })
        let letter = Character(UnicodeScalar(UInt8(65 + free)))
        XCTAssertTrue(MissingTaskDirectory.isOnUnmountedVolume(folder("\(letter):\\work\\shop")))
        XCTAssertFalse(MissingTaskDirectory.isOnUnmountedVolume(root.appending(path: "gone")))
    }

    @MainActor
    func testTheNoticeOffersWhatCanBeDone() {
        let none: @MainActor @Sendable () -> Void = {}
        var notice = TaskFolderMissingNotice(missing: TaskFolderMissing(path: "C:/shop", worktreeBranch: "yardlet/fix"),
                                             isRecreating: false, recreateWorktree: none)
        notice.recreateFolder = none
        notice.chooseFolder = none
        XCTAssertEqual(notice.actions.map(\.title), ["Recreate worktree", "Choose another folder…"].map { L10n.string($0) })
        notice = TaskFolderMissingNotice(missing: TaskFolderMissing(path: "C:/shop", worktreeBranch: nil),
                                         isRecreating: false, recreateWorktree: none, recreateFolder: none, archiveTask: none)
        XCTAssertEqual(notice.actions.map(\.title), ["Recreate empty folder", "Archive this task"].map { L10n.string($0) })
    }

    func testALongFolderPathKeepsItsOwnName() {
        func parts(_ path: String) -> [String] {
            let (start, name) = ProjectFolderList.split(path)
            return [start, name]
        }
        XCTAssertEqual(parts(#"C:\src\yardlet"#), [#"C:\src"#, #"\yardlet"#])
        XCTAssertEqual(parts(#"C:\src\"#), ["C:", #"\src\"#])
        XCTAssertEqual(parts(#"C:\"#), [#"C:\"#, ""])
        XCTAssertEqual(parts("notes"), ["notes", ""])
    }
}
