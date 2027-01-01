import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsNoteNamesTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory
        .appending(path: "yardlet 노트 이름 \(UUID().uuidString)", directoryHint: .isDirectory)
    private let suite = "WindowsNoteNamesTests-\(UUID().uuidString)"
    private var folder: URL { root.appending(path: "Notes", directoryHint: .isDirectory) }

    override func setUp() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private func makeBook() throws -> NoteBook {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        NoteFolder.remember(folder, in: defaults)
        let book = NoteBook(defaults: defaults)
        book.saveDelay = .seconds(60)
        book.trash = { _ in throw CocoaError(.featureUnsupported) }
        return book
    }

    private func file(_ name: String) -> URL { folder.appending(path: name, directoryHint: .notDirectory) }

    func testTitlesWindowsRefusesMakeNamesItTakes() throws {
        let book = try makeBook()
        for title in ["CON", "a:b", "ends with a dot.", "what? <yes> | \"no\"", "com1.txt", String(repeating: "가나", count: 200)] {
            book.create()
            book.edit(title + "\nbody")
            book.flush()
            XCTAssertEqual(book.status, .saved, title)
            let name = try XCTUnwrap(book.selection)
            XCTAssertTrue(NoteTitle.isNoteName(name), name)
            XCTAssertLessThan(name.utf16.count, 255)
            XCTAssertEqual(try Data(contentsOf: file(name)), Data((title + "\nbody").utf8))
        }
        XCTAssertNotNil(book.notes.first { $0.name == "Note CON.md" })
        XCTAssertNotNil(book.notes.first { $0.name == "a b.md" })
        for name in ["CON.md", "a:b.md", "*.md", "a?.md", "NUL.txt.md", "..\\a.md", "a.md "] {
            XCTAssertFalse(NoteTitle.isNoteName(name), name)
            XCTAssertThrowsError(try book.library.read(name), name)
        }
        XCTAssertNil(book.library.imageURL("Images/a.png:b.png"))
    }

    func testNamesThatDifferOnlyInLetterCaseGetANumber() throws {
        let book = try makeBook()
        for title in ["Plan", "plan", "PLAN"] {
            book.create()
            book.edit(title)
            book.flush()
        }
        XCTAssertEqual(Set(book.notes.map(\.name)), ["Plan.md", "plan 2.md", "PLAN 3.md"])
        book.edit("Plan")
        book.flush()
        XCTAssertEqual(book.selection, "Plan 3.md")
    }

    func testANameFollowsItsTitleInLetterCaseAlone() throws {
        let book = try makeBook()
        book.create()
        book.edit("plan")
        book.flush()
        book.edit("Plan")
        book.flush()
        XCTAssertEqual(book.selection, "Plan.md")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.nativePath), ["Plan.md"])
    }

    func testPinsAndTheShownNoteFollowALetterCaseChangedElsewhere() throws {
        let book = try makeBook()
        book.create()
        book.edit("Trip\npassport")
        book.flush()
        book.togglePin("Trip.md")
        try WindowsNoteFiles.move(file("Trip.md"), to: file("TRIP.md"))
        book.check()
        XCTAssertEqual(book.selection, "TRIP.md")
        XCTAssertEqual(book.moved?.from, "Trip.md")
        XCTAssertNil(book.conflict)
        XCTAssertEqual(book.ordered.pinned.map(\.name), ["TRIP.md"])
        XCTAssertEqual(book.ordered.recent, [])
        XCTAssertTrue(NotePins.isPinned("trip.md", in: book.defaults))
        book.togglePin("TRIP.md")
        XCTAssertEqual(NotePins.pinned(in: book.defaults), [])

        book.defaults.set("trip.md", forKey: NoteBook.shownKey)
        let next = NoteBook(defaults: book.defaults)
        next.start()
        defer { next.stop() }
        XCTAssertEqual(next.selection, "TRIP.md")
    }

    func testKoreanNamesInBothFormsAreTwoNotes() throws {
        let whole = "한글.md", apart = whole.decomposedStringWithCanonicalMapping
        XCTAssertNotEqual(NoteKey(whole), NoteKey(apart))
        XCTAssertEqual(NoteKey(whole, rules: .posix), NoteKey(apart, rules: .posix))
        XCTAssertNotEqual(NoteKey("a.md", rules: .posix), NoteKey("A.md", rules: .posix))
        try Data("한글\n하나".utf8).write(to: file(whole))
        try Data("한글\n둘".utf8).write(to: file(apart))
        let book = try makeBook()
        book.refresh()
        XCTAssertEqual(book.notes.count, 2)
        book.open(whole)
        XCTAssertEqual(book.text, "한글\n하나")
        book.open(apart)
        XCTAssertEqual(book.text, "한글\n둘")
        book.togglePin(apart)
        XCTAssertEqual(book.ordered.pinned.map(\.excerpt), ["둘"])
        XCTAssertEqual(book.ordered.recent.map(\.excerpt), ["하나"])
        book.create()
        book.edit("한글\n셋")
        book.flush()
        XCTAssertEqual(book.selection, "한글 2.md")
    }

    func testTheFolderFollowsDocumentsThatMoved() throws {
        let home = root.appending(path: "home", directoryHint: .isDirectory)
        let cloud = root.appending(path: "OneDrive/문서", directoryHint: .isDirectory)
        let old = home.appending(path: "Documents/Yardlet/Notes", directoryHint: .isDirectory)
        let new = cloud.appending(path: "Yardlet/Notes", directoryHint: .isDirectory)
        let moved: PersonalFolder.Places = { folder, _ in folder == .documents ? cloud : nil }
        XCTAssertNil(NoteFolder.movedPlace(of: old, home: home, moved: moved))
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        let place = try XCTUnwrap(NoteFolder.movedPlace(of: old, home: home, moved: moved))
        XCTAssertTrue(Project.isSamePath(place, new))
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        XCTAssertNil(NoteFolder.movedPlace(of: old, home: home, moved: moved))
        let yardlet = ChatWorkspaces.yardletRoot(home: home, moved: moved)
        XCTAssertTrue(Project.isSamePath(NoteFolder.candidate(in: yardlet, avoiding: []), new))
    }

    func testWhichFoldersMayBeChosen() throws {
        let project = root.appending(path: "Work/app", directoryHint: .isDirectory)
        let inside = project.appending(path: "docs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        let link = root.appending(path: "link", directoryHint: .isDirectory)
        try FileLinks.make(at: link.nativePath, to: inside.nativePath)
        func problem(_ place: URL) -> NoteFolderProblem? { NoteFolder.problem(choosing: place, projectRoots: [project]) }
        XCTAssertNil(problem(folder))
        XCTAssertNil(problem(inside))
        XCTAssertEqual(problem(project), .holdsProject)
        XCTAssertEqual(problem(root.appending(path: "WORK", directoryHint: .isDirectory)), .holdsProject)
        XCTAssertEqual(problem(link), .notAFolder)
        XCTAssertEqual(problem(root.appending(path: "gone", directoryHint: .isDirectory)), .missing)

        let book = try makeBook()
        book.projectRoots = { [project] }
        book.create()
        book.edit("Here")
        book.choose(project)
        XCTAssertEqual(book.failure, NoteFolderProblem.holdsProject.errorDescription)
        XCTAssertEqual(book.selection, "Here.md")
        book.failure = nil
        book.choose(inside)
        XCTAssertNil(book.failure)
        XCTAssertNil(book.selection)
        XCTAssertTrue(book.notes.isEmpty)
        XCTAssertTrue(Project.isSamePath(book.library.folder, inside))
        XCTAssertEqual(book.defaults.string(forKey: NoteFolder.key), inside.nativePath)
    }
}
