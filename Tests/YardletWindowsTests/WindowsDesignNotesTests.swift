import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsDesignNotesTests: XCTestCase {
    private var folder = URL(filePath: "")
    private var defaults = UserDefaults()
    private var suite = ""

    override func setUp() async throws {
        suite = "WindowsDesignNotesTests-" + UUID().uuidString
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        folder = FileManager.default.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
    }

    private func place(_ name: String) throws -> URL {
        let place = folder.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        return place
    }

    @MainActor
    private func book(in place: URL) -> NoteBook {
        NoteFolder.remember(place, in: defaults)
        let book = NoteBook(defaults: defaults)
        book.saveDelay = .seconds(60)
        return book
    }

    func testTheBoxGivesBackTheLettersItWasGiven() {
        let text = "제목\n\n- one\n\ttwo\n"
        XCTAssertEqual(NoteBoxText.shown(text), "제목\r\r- one\r\ttwo\r")
        XCTAssertEqual(NoteBoxText.source(NoteBoxText.shown(text) + "\r"), text)
        XCTAssertEqual(NoteBoxText.source("\r"), "")
        XCTAssertEqual(NoteBoxText.source("a\u{0B}b\r"), "a\nb")
        XCTAssertNotEqual(NoteBoxText.source(NoteBoxText.shown("a\u{0B}b") + "\r"), "a\u{0B}b")
    }

    func testALongNoteGoesInByPiecesThatCutNoLetter() {
        let text = String(repeating: "가😀", count: 10)
        let pieces = NoteBoxText.pieces(of: text, letters: 5)
        XCTAssertEqual(pieces.joined(), text)
        XCTAssertTrue(pieces.allSatisfy { $0.utf16.count <= 5 && !$0.contains("\u{FFFD}") })
        XCTAssertEqual(NoteBoxText.pieces(of: ""), [])
        XCTAssertEqual(NoteBoxText.pieces(of: "one"), ["one"])
    }

    func testReturnGoesOnWithAList() throws {
        func next(_ text: String, at place: Int? = nil) -> String? {
            let caret = NSRange(location: place ?? text.utf16.count, length: 0)
            return NoteBoxText.continuation(of: text, at: caret)
                .map { (text as NSString).replacingCharacters(in: $0.range, with: $0.replacement) }
        }
        XCTAssertEqual(next("- one"), "- one\n- ")
        XCTAssertEqual(next("x\n  9. nine"), "x\n  9. nine\n  10. ")
        XCTAssertEqual(next("- [x] done"), "- [x] done\n- [ ] ")
        XCTAssertEqual(next("- one\n- "), "- one\n")
        XCTAssertNil(next("plain"))
        XCTAssertNil(next("- one", at: 0))
        XCTAssertNil(next("```\n- one"))
        XCTAssertEqual(next("```\n```\n- one"), "```\n```\n- one\n- ")
        XCTAssertNil(NoteBoxText.continuation(of: "- one", at: NSRange(location: 2, length: 2)))
    }

    func testALineTypedWhileAWordWasComposedGoesOnWithTheList() {
        func next(_ text: String, at caret: Int? = nil) -> String? {
            NoteBoxText.continuation(typedIn: text, caret: caret ?? text.utf16.count)
                .map { (text as NSString).replacingCharacters(in: $0.range, with: $0.replacement) }
        }
        XCTAssertEqual(next("- 사과\n"), "- 사과\n- ")
        XCTAssertEqual(next("1. 사과\n"), "1. 사과\n2. ")
        XCTAssertEqual(next("- [x] 사과\n"), "- [x] 사과\n- [ ] ")
        XCTAssertEqual(next("> 사과\n"), "> 사과\n> ")
        XCTAssertEqual(next("- 사\n과", at: 4), "- 사\n- 과")
        XCTAssertEqual(next("- 사과\n- \n"), "- 사과\n")
        XCTAssertNil(next("- 사과"))
        XCTAssertNil(next("사과\n"))
        XCTAssertNil(next("- 사\n과", at: 5))
        XCTAssertNil(next("```\n- 사과\n"))
        XCTAssertNil(next("", at: 0))
    }

    func testACheckBoxIsTurnedOverOnlyInAList() throws {
        let text = "- [ ] one\n- [x] two\nthree"
        let open = try XCTUnwrap(NoteBoxText.task(at: 3, in: text)), done = try XCTUnwrap(NoteBoxText.task(at: 19, in: text))
        XCTAssertEqual(open.box, NSRange(location: 2, length: 3))
        XCTAssertEqual([open.replacement, done.replacement], ["[x]", "[ ]"])
        XCTAssertEqual(done.box, NSRange(location: 12, length: 3))
        XCTAssertNil(NoteBoxText.task(at: text.utf16.count, in: text))
        XCTAssertNil(NoteBoxText.task(at: 6, in: "~~~\n- [ ] one"))
    }

    func testOnlyWebAndMailAddressesAreOpened() {
        func link(_ text: String, at words: String) -> String? {
            NoteBoxText.link(at: (text as NSString).range(of: words).location, in: text)?.absoluteString
        }
        XCTAssertEqual(link("see [the page](https://example.com/a_(b)) now", at: "page"), "https://example.com/a_(b)")
        XCTAssertEqual(link("x\n(https://example.com/a).", at: "example"), "https://example.com/a")
        XCTAssertEqual(link("write mailto:a@example.com, please", at: "example"), "mailto:a@example.com")
        XCTAssertNil(link("see [the page](https://example.com) now", at: "now"))
        for address in ["file:///C:/a.txt", "yardlet://open", "ms-settings:", "javascript:alert(1)", "notes.md"] {
            XCTAssertNil(link("[open](\(address))", at: "open"), address)
        }
    }

    func testTheBoxLeavesOutTheKeysThatWouldFormatLetters() {
        for key: Int32 in [0x31, 0x32, 0x35, 0x45, 0x4A, 0x4C, 0x52] {
            XCTAssertTrue(NoteBoxText.formats(WindowsKeyChord(key, control: true)))
            XCTAssertFalse(NoteBoxText.formats(WindowsKeyChord(key)))
        }
        for key: Int32 in [0x41, 0x43, 0x56, 0x58, 0x59, 0x5A] {
            XCTAssertFalse(NoteBoxText.formats(WindowsKeyChord(key, control: true)))
        }
        XCTAssertTrue(NoteBoxText.formats(WindowsKeyChord(0x58, alt: true)))
        XCTAssertTrue(NoteBoxText.formats(WindowsKeyChord(0x72, shift: true)))
    }

    func testTheColumnStaysInTheMiddle() {
        XCTAssertEqual(NoteBoxText.column(width: 400), NotesLook.side)
        XCTAssertEqual(NoteBoxText.column(width: 1_020), 200)
        XCTAssertEqual(NotesLook.cardHeight(in: 100), 120)
    }

    func testTheStatusSaysWhyANoteIsOnlyShown() {
        XCTAssertEqual(NoteStatusLine(.saved, isOpen: true).words, L10n.string("Saved"))
        XCTAssertNil(NoteStatusLine(.idle, isOpen: false).words)
        XCTAssertTrue(NoteStatusLine(.idle, isOpen: true, isFilling: true).isWaiting)
        XCTAssertNotEqual(NoteStatusLine(.idle, isOpen: true, isFaithful: false).words, L10n.string("Saved"))
        let failed = NoteStatusLine(.failed("why"), isOpen: true)
        XCTAssertTrue(failed.isFailure && failed.words == "why")
    }

    func testTheAskBarKnowsWhatSendingDoes() {
        XCTAssertNil(NoteAskState(request: "  ").deed)
        XCTAssertEqual(NoteAskState(request: "shorter").deed, .startTask)
        XCTAssertEqual(NoteAskState(hasSelection: true).deed, .revise)
        XCTAssertNil(NoteAskState(.asking(NSRange(location: 0, length: 1)), hasSelection: true, request: "x").deed)
        XCTAssertNil(NoteAskState(hasSelection: true, canRevise: false).deed)
        XCTAssertEqual(NoteAskState(.failed("why")).failure, "why")
        XCTAssertFalse(NoteAskState(hasSelection: true).showsAgent)
    }

    func testTheSuggestionShowsWhatGoesAndWhatComes() {
        let text = "One two three.\nFour."
        let revision = NoteRevision(range: NSRange(location: 4, length: 3), replacement: "2", summary: "", in: text)
        let words = NoteSuggestionWords(revision)
        XCTAssertEqual(words.parts.filter { $0.kind != .new }.map(\.words).joined(), "One two  three.")
        XCTAssertEqual(words.parts.filter { $0.kind == .new }.map(\.words), ["2"])
        XCTAssertEqual(words.summary, L10n.string("Suggested revision"))
    }

    func testARowSaysItsWholeNote() {
        let note = NoteSummary(name: "a.md", title: "A", excerpt: "", modified: .now, searchText: "")
        XCTAssertEqual(NoteRow.State(note, isPinned: false, time: "9:00").words, "A, 9:00")
        XCTAssertEqual(NoteRow.State(note, isPinned: true, time: "9:00").words, "A, \(L10n.string("Pinned")), 9:00")
    }

    func testLeavingNamesTheNotesWhoseEditsAreLost() {
        let many = (1...10).map { "Note \($0)" }
        let leaving = NotesLeaving(many, quits: true)
        XCTAssertTrue(leaving.message.contains("• Note 8") && leaving.message.contains("…"))
        XCTAssertFalse(leaving.message.contains("Note 9"))
        XCTAssertNotEqual(leaving.button, NotesLeaving(many, quits: false).button)
        XCTAssertEqual(NotesLeaving.quitting(nil, notes: ["A"]), NotesLeaving(["A"], quits: true))
        let work = QuitConfirmation(active: [], continuing: [])
        XCTAssertEqual(NotesLeaving.quitting(work, notes: []).message, work.message)
        XCTAssertTrue(NotesLeaving.quitting(work, notes: ["A"]).message.hasSuffix("• A"))
    }

    @MainActor
    func testEditsThatCannotBeSavedAreNamed() throws {
        let place = try place("notes"), book = book(in: place)
        book.create()
        book.edit("First\nwords")
        XCTAssertEqual(book.unsavedTitles, ["First"])
        book.flush()
        XCTAssertEqual(book.unsavedTitles, [])
        let name = try XCTUnwrap(book.selection)
        try Data("Other".utf8).write(to: XCTUnwrap(book.url(of: name)))
        book.edit("First\nmine")
        book.flush()
        XCTAssertEqual(book.conflict, .changed)
        XCTAssertEqual(book.unsavedTitles, ["First"])
    }

    @MainActor
    func testWordsLeftAtTheEndOfTheSessionBecomeANoteOfTheirOwn() throws {
        let place = try place("notes"), book = book(in: place), old = place.appending(path: "Plan.md")
        try Data("Plan\r\nold\r\n".utf8).write(to: old)
        book.open("Plan.md")
        book.edit("Plan\nmine\n")
        try Data("Plan\r\ntheirs\r\n".utf8).write(to: old)
        book.flush()
        var written: Set<String> = []
        XCTAssertEqual(book.rescue(skipping: &written), 1)
        let name = try XCTUnwrap(book.selection), file = try XCTUnwrap(book.url(of: name))
        XCTAssertNotEqual(name, "Plan.md")
        XCTAssertEqual(try Data(contentsOf: file), Data("Plan\r\nmine\r\n".utf8))
        XCTAssertEqual(try Data(contentsOf: old), Data("Plan\r\ntheirs\r\n".utf8))
        XCTAssertFalse(book.hasUnsavedEdits)
        XCTAssertEqual(defaults.string(forKey: NoteBook.shownKey), name)
        XCTAssertEqual(book.rescue(skipping: &written), 0)
        XCTAssertEqual(book.notes.count, 2)
    }

    @MainActor
    func testOnlyWordsThatAreNowhereElseAreKeptAtTheEndOfTheSession() throws {
        let place = try place("notes"), book = book(in: place), other = NoteBook(defaults: defaults)
        try Data("Same".utf8).write(to: place.appending(path: "Same.md"))
        try Data("Held".utf8).write(to: place.appending(path: "Held.md"))
        other.saveDelay = .seconds(60)
        for each in [book, other] {
            each.open("Held.md")
            each.edit("Held\nmine")
        }
        try Data("Held\ntheirs".utf8).write(to: place.appending(path: "Held.md"))
        for each in [book, other] { each.flush() }
        book.open("Same.md")
        book.edit("Same\nmine")
        try Data("Same\nmine".utf8).write(to: place.appending(path: "Same.md"))
        book.flush()
        XCTAssertEqual(book.unsavedTitles, ["Same", "Held"])
        var written: Set<String> = []
        XCTAssertEqual(book.rescue(skipping: &written), 1)
        XCTAssertEqual(other.rescue(skipping: &written), 0)
        XCTAssertEqual(written, ["Held\nmine"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: place.nativePath).count, 3)
    }

    @MainActor
    func testAnotherFolderWaitsForEveryOpenNote() throws {
        let first = try place("first"), second = try place("second")
        let book = book(in: first), other = NoteBook(defaults: defaults)
        book.create()
        book.edit("Mine")
        book.flush()
        let name = try XCTUnwrap(book.selection), file = try XCTUnwrap(book.url(of: name))
        other.refresh()
        other.open(name)
        try Data("Changed".utf8).write(to: file)
        other.edit("Theirs")
        XCTAssertNotNil(NotesFolderChoice.choose(second, for: [book, other], in: defaults, projectRoots: []))
        XCTAssertEqual(NoteFolder.chosen(in: defaults)?.lastPathComponent, "first")
        other.reloadFromDisk()
        XCTAssertNil(NotesFolderChoice.choose(second, for: [book, other], in: defaults, projectRoots: []))
        XCTAssertEqual(NoteFolder.chosen(in: defaults)?.lastPathComponent, "second")
        XCTAssertTrue(book.selection == nil && other.selection == nil && other.notes.isEmpty)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Changed")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: second.nativePath), [])
        let project = second.appending(path: "project")
        XCTAssertNotNil(NotesFolderChoice.choose(second, for: [], in: defaults, projectRoots: [project]))
    }

    func testTheNotesAreShownOnlyWithTheirPart() {
        XCTAssertFalse(NewDesign.shows(.notes))
        NewDesign.isOn = true
        NewDesign.parts = [.notes]
        XCTAssertTrue(NewDesign.shows(.notes))
        NewDesign.parts = [.mail]
        XCTAssertFalse(NewDesign.shows(.notes))
    }
}
