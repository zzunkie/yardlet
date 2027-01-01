import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsNoteFilesTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory
        .appending(path: "yardlet 노트 \(Foundation.UUID().uuidString)", directoryHint: .isDirectory)
    private let suite = "WindowsNoteFilesTests-\(Foundation.UUID().uuidString)"
    private var folder: URL { root.appending(path: "Notes", directoryHint: .isDirectory) }
    private var trashed: URL { root.appending(path: "Trash", directoryHint: .isDirectory) }

    override func setUp() async throws {
        for made in [folder, trashed] { try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true) }
    }

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private func makeBook() throws -> NoteBook {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite)), trashed = trashed
        NoteFolder.remember(folder, in: defaults)
        let book = NoteBook(defaults: defaults)
        book.saveDelay = .seconds(60)
        book.trash = { url in try FileManager.default.moveItem(at: url, to: trashed.appending(path: url.lastPathComponent)) }
        return book
    }

    private func file(_ name: String) -> URL { folder.appending(path: name, directoryHint: .notDirectory) }

    private func write(_ words: String, to name: String) throws { try Data(words.utf8).write(to: file(name)) }

    private func words(of name: String) throws -> String { String(decoding: try Data(contentsOf: file(name)), as: UTF8.self) }

    private func hold(_ name: String, sharing: Int32) throws -> HANDLE {
        let handle = file(name).nativePath.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(sharing), nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        return try XCTUnwrap(handle == INVALID_HANDLE_VALUE ? nil : handle)
    }

    private func waitUntil(_ isDone: @MainActor () -> Bool) async throws {
        for _ in 0..<500 where !isDone() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(isDone())
    }

    private func isFailed(_ status: NoteBook.Status) -> Bool { if case .failed = status { true } else { false } }

    func testAHeldNoteIsSavedOnceItIsLetGo() async throws {
        try write("Plan\none", to: "Plan.md")
        let book = try makeBook()
        book.retryDelay = .milliseconds(20)
        book.start()
        defer { book.stop() }
        book.open("Plan.md")
        let handle = try hold("Plan.md", sharing: FILE_SHARE_READ)
        book.edit("Plan\ntwo")
        book.flush()
        XCTAssertTrue(isFailed(book.status))
        XCTAssertNil(book.conflict)
        XCTAssertTrue(book.hasUnsavedEdits)
        XCTAssertEqual(try words(of: "Plan.md"), "Plan\none")
        CloseHandle(handle)
        try await waitUntil { book.status == .saved }
        XCTAssertEqual(try words(of: "Plan.md"), "Plan\ntwo")
        XCTAssertFalse(book.hasUnsavedEdits)
    }

    func testEditsOfAHeldNoteStayWhenAnotherOneIsOpened() throws {
        try write("Plan\none", to: "Plan.md")
        try write("Other", to: "Other.md")
        let book = try makeBook()
        book.refresh()
        book.open("Plan.md")
        let handle = try hold("Plan.md", sharing: FILE_SHARE_READ)
        book.edit("Plan\ntwo")
        book.open("Other.md")
        XCTAssertEqual(book.text, "Other")
        XCTAssertTrue(book.hasUnsavedEdits)
        book.open("Plan.md")
        XCTAssertEqual(book.text, "Plan\ntwo")
        XCTAssertNil(book.conflict)
        book.close()
        XCTAssertTrue(book.hasUnsavedEdits)
        CloseHandle(handle)
        book.retryDelay = .zero
        book.check()
        XCTAssertFalse(book.hasUnsavedEdits)
        XCTAssertEqual(try words(of: "Plan.md"), "Plan\ntwo")
    }

    func testEditsThatAreNotToBeSavedDoNotComeBack() throws {
        try write("Plan\none", to: "Plan.md")
        try write("Other", to: "Other.md")
        let book = try makeBook()
        book.refresh()
        book.open("Plan.md")
        let plan = try hold("Plan.md", sharing: FILE_SHARE_READ), other = try hold("Other.md", sharing: FILE_SHARE_READ)
        book.edit("Plan\ntwo")
        book.open("Other.md")
        book.edit("Other\ntwo")
        book.flush()
        XCTAssertEqual(book.unsavedTitles, ["Other", "Plan"])
        book.dropUnsaved()
        XCTAssertFalse(book.hasUnsavedEdits)
        XCTAssertEqual(book.selection, "Other.md")
        XCTAssertEqual(book.text, "Other")
        book.close()
        CloseHandle(plan)
        CloseHandle(other)
        book.retryDelay = .zero
        book.check()
        var written: Set<String> = []
        XCTAssertEqual(book.rescue(skipping: &written), 0)
        XCTAssertEqual(try words(of: "Plan.md"), "Plan\none")
        XCTAssertEqual(try words(of: "Other.md"), "Other")
        book.open("Plan.md")
        XCTAssertEqual(book.text, "Plan\none")
    }

    func testANoteThatCannotBeReadIsPutAwayWithItsDroppedEdits() throws {
        try write("Plan\none", to: "Plan.md")
        let book = try makeBook()
        book.refresh()
        book.open("Plan.md")
        let handle = try hold("Plan.md", sharing: 0)
        book.edit("Plan\ntwo")
        book.dropUnsaved()
        XCTAssertNil(book.selection)
        XCTAssertEqual(book.text, "")
        XCTAssertFalse(book.hasUnsavedEdits)
        CloseHandle(handle)
        XCTAssertEqual(try words(of: "Plan.md"), "Plan\none")
    }

    func testANoteNobodyElseMayReadIsNotMissing() throws {
        try write("Plan\none", to: "Plan.md")
        let book = try makeBook()
        book.refresh()
        book.open("Plan.md")
        let handle = try hold("Plan.md", sharing: 0)
        XCTAssertEqual(book.library.look(at: "Plan.md"), .unreadable)
        XCTAssertEqual(book.library.list().map(\.title), ["Plan"])
        book.check()
        XCTAssertNil(book.conflict)
        CloseHandle(handle)
        book.check()
        XCTAssertNil(book.conflict)
        XCTAssertEqual(book.library.look(at: "None.md"), .missing)
    }

    func testOwnWordsOnTheDiskAreNoConflict() throws {
        try write("Plan\none", to: "Plan.md")
        let book = try makeBook()
        book.retryDelay = .seconds(30)
        book.refresh()
        book.open("Plan.md")
        let handle = try hold("Plan.md", sharing: FILE_SHARE_READ)
        book.edit("Plan\ntwo")
        book.flush()
        CloseHandle(handle)
        try write("Plan\ntwo", to: "Plan.md")
        book.edit("Plan\ntwo and more")
        book.check()
        XCTAssertNil(book.conflict)
        book.flush()
        XCTAssertEqual(book.status, .saved)
        XCTAssertEqual(try words(of: "Plan.md"), "Plan\ntwo and more")

        try write("Plan\nelsewhere", to: "Plan.md")
        book.edit("Plan\nmine")
        book.flush()
        XCTAssertEqual(book.conflict, .changed)
        XCTAssertEqual(try words(of: "Plan.md"), "Plan\nelsewhere")
        book.keepMine()
        XCTAssertNil(book.conflict)
        XCTAssertEqual(try words(of: "Plan.md"), "Plan\nmine")
    }

    func testAnEditElsewhereInPlaceShowsInTheList() throws {
        try write("Plan\none", to: "Plan.md")
        try write("Other", to: "Other.md")
        let book = try makeBook()
        book.refresh()
        book.open("Other.md")
        try write("Plan\nsomething longer", to: "Plan.md")
        book.check()
        XCTAssertEqual(book.notes.first { $0.name == "Plan.md" }?.excerpt, "something longer")
        XCTAssertEqual(book.text, "Other")
    }

    func testAFolderThatGoesAndComesBackNeedsNoChoice() throws {
        try write("Plan\none", to: "Plan.md")
        let book = try makeBook(), aside = root.appending(path: "Aside", directoryHint: .isDirectory)
        book.refresh()
        book.open("Plan.md")
        try FileManager.default.moveItem(at: folder, to: aside)
        book.check()
        XCTAssertEqual(book.conflict, .missing)
        XCTAssertEqual(book.text, "Plan\none")
        XCTAssertTrue(book.notes.isEmpty)
        try FileManager.default.moveItem(at: aside, to: folder)
        book.check()
        XCTAssertNil(book.conflict)
        XCTAssertEqual(book.notes.map(\.name), ["Plan.md"])

        try FileManager.default.moveItem(at: folder, to: aside)
        book.edit("Plan\ntwo")
        book.flush()
        XCTAssertEqual(book.conflict, .missing)
        book.keepMine()
        XCTAssertNil(book.conflict)
        XCTAssertEqual(try words(of: "Plan.md"), "Plan\ntwo")
    }

    func testTheWatchSeesChangesAndEndsWithTheBook() async throws {
        final class Holder { weak var book: NoteBook? }
        try write("Plan\none", to: "Plan.md")
        let holder = Holder()
        var book: NoteBook? = try makeBook()
        holder.book = book
        book?.watchInterval = .milliseconds(20)
        book?.start()
        book?.open("Plan.md")
        try write("Plan\ntwo", to: "Plan.md")
        try await waitUntil { holder.book?.text == "Plan\ntwo" }
        XCTAssertNil(book?.conflict)
        book?.stop()
        try write("Plan\nthree", to: "Plan.md")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(book?.text, "Plan\ntwo")
        book?.start()
        book = nil
        try await waitUntil { holder.book == nil }
    }

    func testANoteGoesWhereItIsTold() throws {
        try write("Plan\none", to: "Plan.md")
        let book = try makeBook()
        book.refresh()
        book.open("Plan.md")
        let working = book.trash
        book.trash = { _ in throw CocoaError(.fileWriteUnknown) }
        book.edit("Plan\ntwo")
        book.moveToTrash("Plan.md")
        XCTAssertNotNil(book.failure)
        XCTAssertTrue(book.hasUnsavedEdits)
        XCTAssertEqual(book.text, "Plan\ntwo")
        book.trash = working
        book.failure = nil
        book.moveToTrash("plan.md")
        XCTAssertNil(book.failure)
        XCTAssertNil(book.selection)
        XCTAssertFalse(book.hasUnsavedEdits)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trashed.nativePath).count, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.nativePath), [])
    }

    func testLineEndsAndMarksStay() throws {
        let mark = Data([0xEF, 0xBB, 0xBF])
        try (mark + Data("# Plan\r\none\r\n".utf8)).write(to: file("Plan.md"))
        let book = try makeBook()
        book.refresh()
        XCTAssertEqual(book.notes.map(\.title), ["Plan"])
        book.open("Plan.md")
        XCTAssertEqual(Array(book.text.utf8), Array("# Plan\none\n".utf8))
        book.edit("# Plan\rone\rtwo")
        book.flush()
        XCTAssertEqual(book.status, .saved)
        XCTAssertEqual(try Data(contentsOf: file("Plan.md")), mark + Data("# Plan\r\none\r\ntwo".utf8))

        let wide = Data([0xFF, 0xFE]) + (try XCTUnwrap("넓은 글\r\n하나".data(using: .utf16LittleEndian)))
        try wide.write(to: file("넓은 글.md"))
        book.open("넓은 글.md")
        XCTAssertEqual(Array(book.text.utf8), Array("넓은 글\n하나".utf8))
        book.edit("넓은 글\n둘")
        book.flush()
        XCTAssertEqual(try Data(contentsOf: file("넓은 글.md")),
                       Data([0xFF, 0xFE]) + (try XCTUnwrap("넓은 글\r\n둘".data(using: .utf16LittleEndian))))
    }

    func testAFileInOtherLettersIsNotOpenedToBeSpoiled() throws {
        let older = Data([0xC7, 0xD1, 0xB1, 0xDB])
        try older.write(to: file("Older.md"))
        let book = try makeBook()
        book.refresh()
        XCTAssertEqual(book.notes.map(\.title), ["한글"])
        book.open("Older.md")
        XCTAssertNil(book.selection)
        XCTAssertEqual(book.failure, NoteLibraryError.unknownLetters.errorDescription)
        XCTAssertEqual(try Data(contentsOf: file("Older.md")), older)
    }

    func testANoteOnlyInTheCloudIsListedWithoutFetchingIt() throws {
        try write("Words inside", to: "Kept away.md")
        XCTAssertTrue(file("Kept away.md").nativePath.withCString(encodedAs: UTF16.self) {
            SetFileAttributesW($0, DWORD(FILE_ATTRIBUTE_OFFLINE))
        })
        XCTAssertEqual(NoteLibrary(folder: folder).list().map(\.title), ["Kept away"])
        let link = DWORD(FILE_ATTRIBUTE_REPARSE_POINT), directory = DWORD(FILE_ATTRIBUTE_DIRECTORY)
        XCTAssertEqual(WindowsNoteFiles.type(link | directory, tag: 0x9000_001A), .typeDirectory)
        XCTAssertEqual(WindowsNoteFiles.type(link, tag: 0x9000_001A), .typeRegular)
        XCTAssertEqual(WindowsNoteFiles.type(link | directory, tag: 0xA000_0003), .typeSymbolicLink)
        XCTAssertEqual(WindowsNoteFiles.type(link, tag: 0xA000_000C), .typeSymbolicLink)
    }
}
