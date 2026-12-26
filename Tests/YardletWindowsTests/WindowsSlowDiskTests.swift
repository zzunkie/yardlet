import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsSlowDiskTests: XCTestCase {
    private let share = URL(filePath: "//server/share/work", directoryHint: .isDirectory)
    private var here: URL { FileManager.default.temporaryDirectory }

    func testOnlyAPlaceOnThisPCAnswersAtOnce() throws {
        let system = try XCTUnwrap(ProcessInfo.processInfo.environment["SystemDrive"])
        for path in [system + "\\work", system + "/work", "/" + system + "/work", "notes.md"] {
            XCTAssertTrue(DiskLook.isQuick(path), path)
        }
        for path in ["\\\\server\\share\\work", "//server/share/work", "\\\\?\\UNC\\server\\share\\work"] {
            XCTAssertFalse(DiskLook.isQuick(path), path)
        }
        XCTAssertFalse(DiskLook.isQuick(share))
        let free = try XCTUnwrap((0..<26).reversed().first { GetLogicalDrives() & (1 << $0) == 0 })
        XCTAssertTrue(DiskLook.isQuick("\(Character(UnicodeScalar(UInt8(65 + free)))):\\work"))
    }

    func testPlacesOfOneShareWaitTogether() {
        XCTAssertEqual(DiskLook.root(of: "//Server/share/a"), DiskLook.root(of: "\\\\server\\Share\\b\\c"))
        XCTAssertNotEqual(DiskLook.root(of: "//server/share/a"), DiskLook.root(of: "//server/other/a"))
        XCTAssertEqual(DiskLook.root(of: "d:/work"), "D:")
        XCTAssertNil(DiskLook.root(of: "Sources/a.swift"))
    }

    @MainActor
    func testASlowPlaceIsLookedAtAwayFromTheWindow() async {
        let slow = await DiskLook.answer(at: share) { GetCurrentThreadId() }
        XCTAssertNotEqual(slow, GetCurrentThreadId())
        let quick = await DiskLook.answer(at: here) { GetCurrentThreadId() }
        XCTAssertEqual(quick, GetCurrentThreadId())
    }

    @MainActor
    func testAPlaceThatDoesNotAnswerHoldsUpNoOther() async {
        let gate = DispatchSemaphore(value: 0)
        let stuck = (0..<6).map { number in
            Task { [share] in await DiskLook.wait(at: share.appending(path: "\(number)")) { gate.wait() } }
        }
        let other = await DiskLook.wait(at: URL(filePath: "//elsewhere/share/work")) { true }
        XCTAssertTrue(other)
        for _ in stuck { gate.signal() }
        for task in stuck { await task.value }
    }

    @MainActor
    func testAnAnswersFileStaysALinkWhileItIsLookedUpAgain() async {
        let file = share.appending(path: "a.swift")
        let disk = Disk(files: ["a.swift": file])
        let links = RememberedFileLinks(stays: .zero, look: disk.look)
        XCTAssertEqual(links.known(["a.swift"], in: share), [:])
        let isNew = await links.ask(["a.swift", "b.swift"], in: share)
        XCTAssertTrue(isNew)
        XCTAssertEqual(links.known(["a.swift", "b.swift"], in: share), ["a.swift": file])
        let isNewAgain = await links.ask(["a.swift"], in: share)
        XCTAssertFalse(isNewAgain)
        XCTAssertEqual(disk.asked, [["a.swift", "b.swift"], ["a.swift"]])
        disk.files = [:]
        let isGone = await links.ask(["a.swift"], in: share)
        XCTAssertTrue(isGone)
        XCTAssertEqual(links.known(["a.swift"], in: share), [:])
    }

    @MainActor
    func testAnAnswerIsKeptForAWhileAndOnlyForItsFolder() async {
        let other = URL(filePath: "//server/share/other", directoryHint: .isDirectory)
        let disk = Disk(files: ["a.swift": share.appending(path: "a.swift")])
        let links = RememberedFileLinks(stays: .seconds(60), look: disk.look)
        _ = await links.ask(["a.swift"], in: share)
        let again = await links.ask(["a.swift"], in: share)
        XCTAssertFalse(again)
        XCTAssertEqual(disk.asked.count, 1)
        XCTAssertEqual(links.known(["a.swift"], in: other), [:])
    }

    @MainActor
    func testTheWordsOfOneConversationAreAskedForTogether() async {
        let disk = Disk(files: ["1.md": share.appending(path: "1.md"), "2.md": share.appending(path: "2.md")])
        let links = RememberedFileLinks(look: disk.look)
        let asks = ["1.md", "2.md", "3.md"].map { [share] name in Task { await links.ask([name], in: share) } }
        var changed: [Bool] = []
        for ask in asks { changed.append(await ask.value) }
        XCTAssertEqual(changed, [true, true, false])
        XCTAssertEqual(disk.asked.flatMap { $0 }.sorted(), ["1.md", "2.md", "3.md"])
        XCTAssertLessThan(disk.asked.count, 3)
    }

    @MainActor
    func testAFolderThatDoesNotAnswerIsLeftAlone() async {
        let disk = Disk(files: nil)
        let links = RememberedFileLinks(stays: .zero, rest: .seconds(60), look: disk.look)
        for _ in 0..<3 {
            let isNew = await links.ask(["a.swift"], in: share)
            XCTAssertFalse(isNew)
        }
        XCTAssertEqual(disk.asked.count, 1)
    }

    @MainActor
    func testARepositorysAnswerStaysWhileItsFolderIsLookedAtAgain() async {
        let disk = Repository()
        let folders = RememberedFolders(stays: .zero, isQuick: { _ in false }, look: disk.look)
        XCTAssertTrue(folders.isFolder(share))
        XCTAssertFalse(folders.isInRepository(share))
        await folders.refresh(share)
        XCTAssertTrue(folders.isInRepository(share))
        XCTAssertFalse(folders.isInRepository(share.appending(path: "other")))
        disk.facts = RememberedFolders.Facts(isFolder: false, isInRepository: false)
        XCTAssertTrue(folders.isInRepository(share))
        await folders.refresh(share)
        XCTAssertFalse(folders.isFolder(share))
        XCTAssertGreaterThan(disk.looks, 1)
    }

    @MainActor
    func testAFolderJustLookedAtIsNotAskedAgain() async {
        let disk = Repository()
        let folders = RememberedFolders(stays: .seconds(60), isQuick: { _ in false }, look: disk.look)
        await folders.refresh(share)
        await folders.refresh(share)
        XCTAssertTrue(folders.isInRepository(share))
        XCTAssertEqual(disk.looks, 1)
    }

    func testNothingOnAShareIsAskedForWhileDrawing() {
        let answer = TranscriptInlineContent(line: "See `Sources/a.swift`, `C:/other/b.swift` and `swift build`.")
        let drawn = answer.resolved(relativeTo: share)
        XCTAssertEqual(drawn.runs.compactMap(\.link), [])
        XCTAssertEqual(TranscriptFileReference.waiting(in: drawn, workspace: share), ["Sources/a.swift"])
        let file = share.appending(path: "Sources/a.swift")
        XCTAssertEqual(answer.resolved(relativeTo: share, found: ["Sources/a.swift": file]).runs.compactMap(\.link), [file])
        XCTAssertEqual(TranscriptFileReference.waiting(in: answer.resolved(relativeTo: here), workspace: here), [])
        XCTAssertFalse(ChatWorkspaces.isChat(share.appending(path: "new-chat")))
        XCTAssertNotNil(WorkspaceFileLocation.webPage(share.appending(path: "a.html"), in: share))
        XCTAssertTrue(WindowsFileExplorer.runs(share.appending(path: "setup.exe")))
        XCTAssertFalse(WindowsFileExplorer.runs(share.appending(path: "notes.txt")))
    }

    @MainActor
    func testAnImportedConversationsShareIsNotAskedForItsRepository() {
        let store = SessionStore(workspaceOrigin: { _ in WorkspaceGitOrigin(branch: "main") })
        XCTAssertEqual(store.workspaceOrigin(for: share), WorkspaceGitOrigin.none)
        XCTAssertEqual(store.workspaceOrigin(for: here).branch, "main")
    }

    @MainActor
    func testAFileFoundAheadOpensTheSameTab() async throws {
        let folder = here.appending(path: "yardlet-slow-\(Foundation.UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "notes.md")
        try Data("one".utf8).write(to: file)
        let found = await WorkspaceFilePlace.read(file, in: folder), inside = await WorkspaceFilePlace.read(folder, in: folder)
        XCTAssertEqual(found, WorkspaceFilePlace(file, in: folder))
        guard case .folder = inside else { return XCTFail("\(inside)") }
        let state = TaskWorkspaceStore().state(for: Foundation.UUID())
        XCTAssertFalse(state.openFileTab(inside, in: folder))
        XCTAssertTrue(state.openFileTab(found, in: folder))
        XCTAssertTrue(state.openFileTab(file, in: folder))
        let path = try XCTUnwrap(state.openFilePaths.first)
        XCTAssertEqual(state.openFilePaths.count, 1)
        XCTAssertTrue(state.fileTabs.hasReader(for: path, in: folder))
        XCTAssertFalse(state.fileTabs.hasReader(for: path, in: here))
        XCTAssertEqual(state.fileTabs.reader(for: path, in: folder).preferences.selectedPath, "notes.md")
    }

    func testALongReviewIsListedPageByPage() {
        XCTAssertEqual(PagedChoices.next(after: 0, of: 320), 0..<50)
        XCTAssertEqual(PagedChoices.next(after: 300, of: 320), 300..<320)
        XCTAssertTrue(PagedChoices.next(after: 320, of: 320).isEmpty)
        XCTAssertTrue(PagedChoices.next(after: 50, of: 10).isEmpty)
    }

    @MainActor
    private final class Repository {
        var facts = RememberedFolders.Facts(isFolder: true, isInRepository: true)
        private(set) var looks = 0

        func look(at folder: URL) async -> RememberedFolders.Facts {
            looks += 1
            return facts
        }
    }

    @MainActor
    private final class Disk {
        var files: [String: URL]?
        private(set) var asked: [[String]] = []

        init(files: [String: URL]?) { self.files = files }

        func look(_ names: [String], in folder: URL) async -> [String: URL]? {
            asked.append(names)
            await Task.yield()
            return files?.filter { names.contains($0.key) }
        }
    }
}
