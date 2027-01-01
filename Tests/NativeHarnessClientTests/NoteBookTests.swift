import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class NoteBookTests: XCTestCase {
    private var folder: URL!
    private var trashed: URL!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-notes-\(UUID().uuidString)")
        folder = root.appending(path: "Notes", directoryHint: .isDirectory)
        trashed = root.appending(path: "Trash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trashed, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("Notes-\(UUID().uuidString)")))
        NoteFolder.remember(folder, in: defaults)
    }

    private func makeBook() -> NoteBook {
        let book = NoteBook(defaults: defaults)
        let trash = trashed!
        book.trash = { url in try FileManager.default.moveItem(at: url, to: trash.appending(path: url.lastPathComponent)) }
        return book
    }

    private func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).filter { $0.hasSuffix(".md") }.sorted()
    }

    func testANewNoteSavesAndItsFileFollowsTheFirstLineWithoutReloadingTheEditor() throws {
        let book = makeBook()
        book.create()
        XCTAssertEqual(book.selection, NoteTitle.untitled + ".md")
        let loaded = book.loadID
        book.togglePin(try XCTUnwrap(book.selection))
        book.edit("# Login was slow\n\nIt read every session.")
        XCTAssertEqual(book.status, .edited)
        book.flush()
        XCTAssertEqual(book.status, .saved)
        XCTAssertEqual(book.selection, "Login was slow.md")
        XCTAssertEqual(book.moved?.from, NoteTitle.untitled + ".md", "a tab showing the old name follows the rename")
        XCTAssertEqual(book.moved?.to, "Login was slow.md")
        XCTAssertEqual(try names(), ["Login was slow.md"])
        XCTAssertEqual(book.loadID, loaded, "Renaming the file keeps the open editor and its cursor")
        XCTAssertEqual(NotePins.pinned(in: defaults), ["Login was slow.md"], "A pin follows the rename")
        XCTAssertEqual(try String(contentsOf: folder.appending(path: "Login was slow.md"), encoding: .utf8),
                       "# Login was slow\n\nIt read every session.")

        book.create()
        book.edit("Login was slow\nagain")
        book.flush()
        XCTAssertEqual(book.selection, "Login was slow 2.md", "Two notes with one title keep both files")
        XCTAssertEqual(book.notes.map(\.name).first, "Login was slow 2.md", "The list puts the latest change first")
        XCTAssertEqual(book.ordered.pinned.map(\.name), ["Login was slow.md"])

        let reopened = makeBook()
        reopened.start()
        defer { reopened.stop() }
        XCTAssertEqual(reopened.selection, "Login was slow 2.md", "The tab opens the note it last showed")
        XCTAssertTrue(NotePins.isPinned("Login was slow.md", in: defaults))
        XCTAssertFalse(NotePins.key.contains("."))
        XCTAssertFalse(NoteFolder.key.contains("."))
        XCTAssertFalse(NoteBook.shownKey.contains("."))
    }

    func testAnEditFromAnotherAppIsNeverOverwrittenAndUnsavedEditsAreKept() throws {
        let book = makeBook()
        book.create()
        book.edit("Plan\nfirst")
        book.flush()
        let file = folder.appending(path: "Plan.md")
        try Data("Plan\nchanged elsewhere".utf8).write(to: file)
        book.edit("Plan\nmine")
        book.flush()
        XCTAssertEqual(book.conflict, .changed)
        XCTAssertEqual(book.text, "Plan\nmine", "The edit in Yardlet stays")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Plan\nchanged elsewhere", "The other app's edit stays")
        book.edit("Plan\nmine, more")
        book.flush()
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Plan\nchanged elsewhere", "Nothing saves until a choice")

        book.keepMine()
        XCTAssertNil(book.conflict)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Plan\nmine, more")

        try Data("Plan\nfrom the other app".utf8).write(to: file)
        book.edit("Plan\nmine again")
        book.check()
        XCTAssertEqual(book.conflict, .changed)
        book.reloadFromDisk()
        XCTAssertNil(book.conflict)
        XCTAssertEqual(book.text, "Plan\nfrom the other app")

        try Data("Plan\nquiet change".utf8).write(to: file)
        let loaded = book.loadID
        book.check()
        XCTAssertNil(book.conflict, "With nothing unsaved, a change elsewhere just shows")
        XCTAssertEqual(book.text, "Plan\nquiet change")
        XCTAssertNotEqual(book.loadID, loaded)

        book.togglePin("Plan.md")
        try FileManager.default.removeItem(at: file)
        book.edit("Plan B\nstill here")
        book.check()
        XCTAssertEqual(book.conflict, .missing)
        book.keepMine()
        XCTAssertNil(book.conflict)
        XCTAssertEqual(book.selection, "Plan B.md")
        XCTAssertEqual(try String(contentsOf: folder.appending(path: "Plan B.md"), encoding: .utf8), "Plan B\nstill here")
        XCTAssertEqual(NotePins.pinned(in: defaults), ["Plan B.md"], "The pin follows a note saved again under a new title")
    }

    func testConflictedEditsSurviveClickingAndSwitchingNotes() throws {
        let book = makeBook()
        book.create()
        book.edit("Other\nnote")
        book.flush()
        book.create()
        book.edit("Plan\nfirst")
        book.flush()
        let file = folder.appending(path: "Plan.md")
        try Data("Plan\nchanged elsewhere".utf8).write(to: file)
        book.edit("Plan\nmine")
        book.check()
        XCTAssertEqual(book.conflict, .changed)

        book.open("Plan.md")
        XCTAssertEqual(book.text, "Plan\nmine", "Clicking the open note keeps its edits")
        XCTAssertEqual(book.conflict, .changed)

        book.open("Other.md")
        XCTAssertEqual(book.text, "Other\nnote")
        XCTAssertNil(book.conflict)
        book.create()
        book.open("Plan.md")
        XCTAssertEqual(book.text, "Plan\nmine", "Coming back shows the unsaved edits again")
        XCTAssertEqual(book.conflict, .changed)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Plan\nchanged elsewhere")

        try FileManager.default.removeItem(at: file)
        book.open("Other.md")
        book.refresh()
        XCTAssertTrue(book.notes.contains { $0.name == "Plan.md" }, "A note deleted elsewhere stays listed while it holds edits")
        book.open("Plan.md")
        XCTAssertEqual(book.text, "Plan\nmine")
        book.keepMine()
        XCTAssertNil(book.conflict)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Plan\nmine")
        book.open("Other.md")
        book.open("Plan.md")
        XCTAssertNil(book.conflict, "A resolved note opens from its file")
    }

    func testANoteHoldingEditsKeepsItsNameAndPlaceUntilResolved() throws {
        let book = makeBook()
        book.create()
        book.edit("Plan\nfirst")
        book.flush()
        let file = folder.appending(path: "Plan.md")
        try FileManager.default.removeItem(at: file)
        book.edit("Plan\nmine")
        book.check()
        XCTAssertEqual(book.conflict, .missing)
        XCTAssertTrue(book.notes.contains { $0.name == "Plan.md" }, "The open note stays listed after its file is deleted")
        book.check()
        XCTAssertTrue(book.notes.contains { $0.name == "Plan.md" })

        book.create()
        XCTAssertNotEqual(book.selection, "Plan.md")
        book.edit("Plan\nanother")
        book.flush()
        XCTAssertEqual(book.selection, "Plan 2.md", "A new note does not take the name of one holding edits")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        book.open("Plan.md")
        XCTAssertEqual(book.text, "Plan\nmine")
        XCTAssertEqual(book.conflict, .missing)
        book.open("Plan 2.md")
        XCTAssertEqual(book.text, "Plan\nanother", "The new note keeps its own text")

        try Data("Plan\nrecreated".utf8).write(to: file)
        book.open("Plan.md")
        XCTAssertEqual(book.conflict, .changed, "A file made again elsewhere offers both versions")
        XCTAssertEqual(book.text, "Plan\nmine")
        book.open("Plan 2.md")
        try Data("Plan\nfirst".utf8).write(to: file)
        book.open("Plan.md")
        XCTAssertNil(book.conflict, "The same file as before needs no choice")
        book.flush()
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Plan\nmine")

        try FileManager.default.removeItem(at: file)
        book.edit("Plan\nmine, later")
        book.flush()
        XCTAssertEqual(book.conflict, .missing)
        XCTAssertTrue(book.notes.contains { $0.name == "Plan.md" }, "A save that finds the file gone keeps the note listed")
        book.togglePin("Plan.md")
        book.moveToTrash("Plan.md")
        XCTAssertNil(book.failure, "Deleting a note whose file is already gone just lets it go")
        XCTAssertNil(book.selection)
        XCTAssertFalse(book.notes.contains { $0.name == "Plan.md" })
        XCTAssertFalse(NotePins.isPinned("Plan.md", in: defaults))

        book.open("Plan 2.md")
        try FileManager.default.removeItem(at: folder.appending(path: "Plan 2.md"))
        book.edit("Plan\nanother, later")
        book.check()
        XCTAssertEqual(book.conflict, .missing)
        book.close()
        XCTAssertFalse(book.notes.contains { $0.name == "Plan 2.md" }, "Closing a deleted note leaves no row behind")
        XCTAssertNil(book.failure)
    }

    func testDeletingANoteMovesItToTheTrash() throws {
        let book = makeBook()
        book.create()
        book.edit("Trip\npassport")
        book.flush()
        book.togglePin("Trip.md")
        book.moveToTrash("Trip.md")
        XCTAssertEqual(book.moved?.from, "Trip.md")
        XCTAssertNil(book.moved?.to, "a tab showing a deleted note goes back to the notes")
        XCTAssertEqual(try names(), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashed.appending(path: "Trip.md").path(percentEncoded: false)))
        XCTAssertNil(book.selection)
        XCTAssertEqual(NotePins.pinned(in: defaults), [])
        XCTAssertTrue(book.notes.isEmpty)
    }

    func testTheLibraryKeepsToItsFolderAndSkipsLinks() throws {
        let library = NoteLibrary(folder: folder)
        let outside = folder.deletingLastPathComponent().appending(path: "secret.md")
        try Data("secret".utf8).write(to: outside)
        _ = try library.create("Inside\ntext")
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "Link.md"), withDestinationURL: outside)
        XCTAssertEqual(library.list().map(\.name), ["Inside.md"])
        for name in ["../secret.md", "Link.md", ".hidden.md", "Inside.txt", "a/b.md"] {
            XCTAssertThrowsError(try library.read(name), name)
        }
        XCTAssertThrowsError(try library.save("Link.md", text: "x", expectedDigest: ""))
        XCTAssertThrowsError(try library.moveToTrash("../secret.md"))
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "secret")
        XCTAssertNil(library.imageURL("../secret.png"))
        XCTAssertNil(library.imageURL("Images/../../secret.png"))
        try FileManager.default.createDirectory(at: folder.appending(path: "Images"), withIntermediateDirectories: true)
        let picture = folder.deletingLastPathComponent().appending(path: "outside.png")
        try Data([0]).write(to: picture)
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "Images/out.png"), withDestinationURL: picture)
        XCTAssertNil(library.imageURL("Images/out.png"))
        XCTAssertNil(library.imageURL("Images\\..\\..\\outside.png"))
        let added = try library.addImage(from: picture)
        XCTAssertEqual(added, "Images/outside.png")
        XCTAssertNotNil(library.imageURL(added))

        let elsewhere = folder.deletingLastPathComponent().appending(path: "Elsewhere", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try Data([0]).write(to: elsewhere.appending(path: "far.png"))
        try FileManager.default.removeItem(at: folder.appending(path: "Images"))
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "Images"), withDestinationURL: elsewhere)
        XCTAssertNil(library.imageURL("Images/far.png"))
        XCTAssertThrowsError(try library.addImage(from: picture), "An image folder that links elsewhere takes nothing")
        XCTAssertFalse(FileManager.default.fileExists(atPath: elsewhere.appending(path: "outside.png").path(percentEncoded: false)))

        let target = folder.deletingLastPathComponent().appending(path: "Target", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let pointing = folder.deletingLastPathComponent().appending(path: "Pointing", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(atPath: String(pointing.path(percentEncoded: false).dropLast()),
                                                   withDestinationPath: target.path(percentEncoded: false))
        XCTAssertThrowsError(try NoteLibrary(folder: pointing).addImage(from: picture))
        XCTAssertThrowsError(try NoteLibrary(folder: pointing).create("Plan"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path(percentEncoded: false)), [],
                       "Nothing is made inside the folder a link points to")

        let linked = folder.deletingLastPathComponent().appending(path: "Linked", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(atPath: String(linked.path(percentEncoded: false).dropLast()),
                                                   withDestinationPath: folder.path(percentEncoded: false))
        let through = NoteLibrary(folder: linked)
        XCTAssertTrue(through.list().isEmpty, "A notes folder that is a link is not read")
        XCTAssertThrowsError(try through.read("Inside.md"))
        XCTAssertNil(through.digest(of: "Inside.md"))
        XCTAssertThrowsError(try through.rename("Inside.md", toTitle: "Moved"))
        XCTAssertThrowsError(try through.moveToTrash("Inside.md"))
        XCTAssertThrowsError(try through.create("New"))
        XCTAssertEqual(try names(), ["Inside.md", "Link.md"])
        XCTAssertEqual(NoteFolder.candidate(in: folder.deletingLastPathComponent(), avoiding: []).lastPathComponent, "Notes")
        try FileManager.default.createSymbolicLink(at: folder.deletingLastPathComponent().appending(path: "Yardlet Notes"),
                                                   withDestinationURL: elsewhere)
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createSymbolicLink(atPath: String(folder.path(percentEncoded: false).dropLast()),
                                                   withDestinationPath: elsewhere.path(percentEncoded: false))
        XCTAssertEqual(NoteFolder.candidate(in: folder.deletingLastPathComponent(), avoiding: []).lastPathComponent, "Notes 2",
                       "Linked folders are never chosen")
    }

    func testTheNotesFolderStaysClearOfAProjectWithTheSameName() {
        let root = URL(filePath: "/Users/someone/Documents/Yardlet", directoryHint: .isDirectory)
        XCTAssertEqual(NoteFolder.candidate(in: root, avoiding: []).lastPathComponent, "Notes")
        XCTAssertEqual(NoteFolder.candidate(in: root, avoiding: [root.appending(path: "notes")]).lastPathComponent, "Yardlet Notes")
        XCTAssertEqual(NoteFolder.candidate(in: root, avoiding: [root.appending(path: "Notes/app"),
                                                                 root.appending(path: "Yardlet Notes")]).lastPathComponent,
                       "Notes 2")
        XCTAssertEqual(NoteFolder.candidate(in: root, avoiding: [root]).lastPathComponent, "Notes",
                       "A project at the Yardlet folder itself does not claim the name")
        let suite = testDefaultsSuite("NotesFolder-\(UUID().uuidString)")
        let defaults = UserDefaults(suiteName: suite)!
        let chosen = NoteFolder.resolve(in: defaults, projectRoots: [], root: root)
        XCTAssertNil(NoteFolder.chosen(in: defaults), "Listing alone remembers nothing")
        NoteFolder.remember(chosen, in: defaults)
        XCTAssertEqual(NoteFolder.resolve(in: defaults, projectRoots: [root.appending(path: "Notes")], root: root), chosen,
                       "Once used, the folder stays where it is")
    }

    func testTitlesMakeSafeFileNames() {
        XCTAssertEqual(NoteTitle.title(of: "\n\n## Plan: a/b\nbody"), "Plan: a/b")
        XCTAssertEqual(NoteTitle.excerpt(of: "Title\n\n- [ ] buy milk"), "buy milk")
        XCTAssertEqual(NoteTitle.fileStem(for: "Plan: a/b"), "Plan a b")
        XCTAssertEqual(NoteTitle.fileStem(for: "..hidden"), "hidden")
        XCTAssertEqual(NoteTitle.fileStem(for: "   "), NoteTitle.untitled)
        XCTAssertEqual(NoteTitle.fileName(for: "Plan", taken: ["plan.md", "Plan 2.md"]), "Plan 3.md")
        XCTAssertEqual(NoteTitle.fileName(for: "Plan", taken: ["Plan.md"], keeping: "Plan.md"), "Plan.md")
        XCTAssertEqual(NoteTitle.fileStem(for: ". .hidden"), "hidden")
        XCTAssertEqual(NoteTitle.fileStem(for: "foo. ."), "foo")
        XCTAssertTrue(NoteTitle.isNoteName(NoteTitle.fileName(for: ". .hidden", taken: [])))
        XCTAssertEqual(NoteTitle.fileStem(for: "CON"), "Note CON")
        XCTAssertEqual(NoteTitle.fileStem(for: "nul.txt"), "Note nul.txt")
        let hangul = String(repeating: "한글", count: 35).decomposedStringWithCanonicalMapping
        let emoji = String(repeating: "👩‍👩‍👧‍👦", count: 80)
        for title in [hangul, emoji] {
            let stem = NoteTitle.fileStem(for: title)
            XCTAssertLessThanOrEqual(NoteTitle.fileName(for: title, taken: [stem + ".md"]).utf8.count, 255)
            XCTAssertEqual(stem, stem.precomposedStringWithCanonicalMapping)
            XCTAssertFalse(stem.isEmpty)
        }
        let book = makeBook()
        book.create()
        book.edit(hangul + "\nbody")
        book.flush()
        XCTAssertEqual(book.status, .saved, "A long Korean title still saves")
    }

    func testAnAskedRevisionWaitsForAChoice() async throws {
        let book = makeBook()
        book.create()
        book.edit("Log\nSo now we changed it so that expired sessions are not read.\nDone.")
        let range = (book.text as NSString).range(of: "now we changed it so that expired sessions are not read.")
        book.revise(range, instruction: "") { passage, note, _ in
            XCTAssertTrue(note.contains(passage))
            return ("expired sessions are skipped.", "Shorter")
        }
        try await waitUntil { book.revision != nil }
        let revision = try XCTUnwrap(book.revision)
        XCTAssertEqual(revision.lead, "So ")
        XCTAssertEqual(revision.trail, "")
        XCTAssertEqual(book.text, "Log\nSo now we changed it so that expired sessions are not read.\nDone.", "Nothing changes yet")
        book.clearRevision()
        XCTAssertNil(book.revision)
        XCTAssertNil(book.pendingEdit)

        book.revise(range, instruction: "shorter") { _, _, instruction in
            XCTAssertEqual(instruction, "shorter")
            return ("expired sessions are skipped.", "")
        }
        try await waitUntil { book.revision != nil }
        book.acceptRevision()
        let edit = try XCTUnwrap(book.pendingEdit)
        XCTAssertEqual(edit.range, range)
        XCTAssertEqual(edit.replacement, "expired sessions are skipped.")
        XCTAssertNil(book.revision)

        book.revise(range, instruction: "") { _, _, _ in throw HarnessAdapterError.runtimeNotFound(nil) }
        try await waitUntil { if case .failed = book.asking { true } else { false } }
        XCTAssertNil(book.revision)

        let long = "Long\n" + String(repeating: "a", count: NoteRevisionPrompt.selectionLimit + 10)
        book.edit(long)
        var asked = false
        book.revise(NSRange(location: 5, length: NoteRevisionPrompt.selectionLimit + 10), instruction: "") { _, _, _ in
            asked = true
            return ("b", "")
        }
        guard case .failed = book.asking else { return XCTFail("A selection too long to send is refused") }
        XCTAssertFalse(asked)
        XCTAssertNil(book.revision)
        XCTAssertEqual(book.text, long)
    }

    func testMarkdownLinesAndFormatting() throws {
        let text = "Title\n## Part\n- item\n1. one\n- [ ] todo\n- [x] done\n```\ncode\n```\n![](Images/a.png)\n"
        let kinds = NoteMarkdown.lines(in: text).map(\.kind)
        XCTAssertEqual(kinds, [.text, .heading(2), .bullet, .numbered, .task(isDone: false), .task(isDone: true), .fence, .code,
                               .fence, .image("Images/a.png"), .blank])
        let todo = (text as NSString).range(of: "- [ ] todo")
        let toggle = try XCTUnwrap(NoteMarkdown.toggledTask(in: text, at: todo.location + 3))
        XCTAssertEqual((text as NSString).substring(with: toggle.range), "[ ]")
        XCTAssertEqual(toggle.replacement, "[x]")

        let list = try XCTUnwrap(NoteMarkdown.applying(.task, to: "a\nb", selection: NSRange(location: 0, length: 3)))
        XCTAssertEqual(list.replacement, "- [ ] a\n- [ ] b")
        let back = try XCTUnwrap(NoteMarkdown.applying(.task, to: list.replacement, selection: NSRange(location: 0, length: 15)))
        XCTAssertEqual(back.replacement, "a\nb")
        let code = try XCTUnwrap(NoteMarkdown.applying(.code, to: "x", selection: NSRange(location: 0, length: 0)))
        XCTAssertEqual(code.replacement, "```\nx\n```")
        XCTAssertEqual(NoteMarkdown.imageReference(to: "Images/my pic.png"), "![](<Images/my pic.png>)")
        XCTAssertEqual(NoteMarkdown.imageSource("![](<Images/my pic.png>)"), "Images/my pic.png")
    }

    func testReturnContinuesAListAndEndsAnEmptyItem() throws {
        let text = "- [x] done\n3. third\n- "
        let lines = NoteMarkdown.lines(in: text), caret = NSRange(location: 10, length: 0)
        let task = try XCTUnwrap(NoteMarkdown.continuation(of: lines[0], in: text, caret: caret))
        XCTAssertEqual(task.range, caret)
        XCTAssertEqual(task.replacement, "\n- [ ] ")
        XCTAssertEqual(NoteMarkdown.continuation(of: lines[1], in: text, caret: caret)?.replacement, "\n4. ")
        let empty = try XCTUnwrap(NoteMarkdown.continuation(of: lines[2], in: text, caret: caret))
        XCTAssertEqual(empty.range, lines[2].marker)
        XCTAssertEqual(empty.replacement, "")
        XCTAssertNil(NoteWords.status(.saved, isOpen: false))
        XCTAssertEqual(NoteWords.status(.idle, isOpen: true), L10n.string("Saved"))
    }

    func testThePaletteFindsNotesByTheirWords() {
        let note = NoteSummary(name: "Trip.md", title: "Trip", excerpt: "passport", modified: Date(),
                               searchText: "Trip\npassport\nadapter for the plug")
        let notes = CommandPaletteItem.notes([note], open: { _ in })
        XCTAssertEqual(CommandPaletteSelection.shown(commands: [], tasks: [], notes: notes, query: "adapter").map(\.id), ["note-Trip.md"])
        XCTAssertTrue(CommandPaletteSelection.shown(commands: [], tasks: [], query: "adapter").isEmpty)
        XCTAssertTrue(CommandPaletteSelection.shown(commands: [], tasks: [], notes: notes, query: "").isEmpty,
                      "An empty search lists commands and recent tasks only")
        XCTAssertEqual(notes[0].heading(after: nil), L10n.string("Notes"))
    }
}
