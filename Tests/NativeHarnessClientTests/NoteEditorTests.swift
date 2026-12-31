import AppKit
import XCTest
@testable import NativeHarnessClient

@MainActor
final class NoteEditorTests: XCTestCase {
    private func makeEditor(_ text: String) throws -> (NoteBook, NoteEditor.Coordinator, NoteTextView) {
        let (_, defaults) = try NotesDesignRenderingTests.makeModel(in: self)
        let book = try NotesDesignRenderingTests.makeBook(defaults: defaults, notes: ["Note.md": text], in: self)
        book.open("Note.md")
        let coordinator = NoteEditor.Coordinator(book: book, focus: NoteEditorFocus())
        let view = NoteTextView.make()
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        coordinator.attach(view)
        coordinator.isApplying = true
        view.string = text
        coordinator.isApplying = false
        view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        coordinator.focus.selection = view.selectedRange()
        return (book, coordinator, view)
    }

    func testComposingHangulWaitsUntilTheSyllableIsDone() throws {
        let (book, coordinator, view) = try makeEditor("- [ ] ")
        view.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        view.setMarkedText("하", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(view.hasMarkedText())
        XCTAssertEqual(book.text, "- [ ] ", "A syllable being composed is not saved")
        XCTAssertEqual(book.status, .idle)
        XCTAssertFalse(coordinator.textView(view, doCommandBy: #selector(NSResponder.insertNewline(_:))),
                       "Return while composing belongs to the input method")
        view.insertText("한", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(book.text, "- [ ] 한")

        view.setMarkedText("ㄱ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        view.unmarkText()
        XCTAssertEqual(book.text, "- [ ] 한ㄱ")
        view.setMarkedText("ㄹ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        view.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(book.text, view.string)
        view.setMarkedText("ㅁ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        _ = view.resignFirstResponder()
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(book.text, view.string)
    }

    func testEditsFromOutsideTheKeyboardEndTheComposition() throws {
        let (book, coordinator, view) = try makeEditor("- [ ] ")
        view.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        coordinator.toggleTask(at: 0)
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(view.string, "- [x] 한")
        XCTAssertEqual(book.text, "- [x] 한")

        view.setMarkedText("글", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        book.apply(NSRange(location: 0, length: 0), replacement: "# ")
        coordinator.apply(try XCTUnwrap(book.pendingEdit), in: view)
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(view.string, "# - [x] 한글")
        XCTAssertEqual(book.text, view.string)
    }

    func testActionsDuringCompositionKeepTheLastSyllable() throws {
        let marked = NSRange(location: NSNotFound, length: 0)
        let (book, coordinator, view) = try makeEditor("회의")
        view.setMarkedText("록", selectedRange: NSRange(location: 1, length: 0), replacementRange: marked)
        XCTAssertEqual(book.text, "회의")
        let picture = book.library.folder.deletingLastPathComponent().appending(path: "picture.png")
        try Data([0]).write(to: picture)
        book.insertImage(from: picture, at: NSRange(location: 3, length: 0))
        XCTAssertNil(book.failure)
        XCTAssertEqual(book.pendingEdit?.range, NSRange(location: 2, length: 0), "A selection past the text is kept inside it")
        book.commitTyping()
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(book.text, "회의록")
        XCTAssertEqual(coordinator.focus.selection, NSRange(location: 3, length: 0))
        let change = try XCTUnwrap(NoteMarkdown.applying(.heading1, to: book.text, selection: coordinator.focus.selection))
        book.apply(change.range, replacement: change.replacement, selecting: change.selection)
        coordinator.apply(try XCTUnwrap(book.pendingEdit), in: view)
        XCTAssertEqual(view.string, "# 회의록")
        XCTAssertEqual(book.text, "# 회의록")

        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.setMarkedText("끝", selectedRange: NSRange(location: 1, length: 0), replacementRange: marked)
        book.flush()
        XCTAssertEqual(try String(contentsOf: book.library.folder.appending(path: try XCTUnwrap(book.selection)), encoding: .utf8),
                       "# 회의록끝")
        view.setMarkedText("요", selectedRange: NSRange(location: 1, length: 0), replacementRange: marked)
        XCTAssertTrue(book.handoff("Summarize").contains("# 회의록끝요"))
        view.setMarkedText("약", selectedRange: NSRange(location: 1, length: 0), replacementRange: marked)
        let shown = try XCTUnwrap(book.selection)
        book.create()
        book.open(shown)
        XCTAssertEqual(book.text, "# 회의록끝요약", "Leaving the note keeps the syllable being composed")

        view.setMarkedText("ㅂ", selectedRange: NSRange(location: 1, length: 0), replacementRange: marked)
        view.viewWillMove(toWindow: nil)
        XCTAssertFalse(view.hasMarkedText())
    }

    func testChoicesDuringCompositionKeepTheLastSyllable() async throws {
        let marked = NSRange(location: NSNotFound, length: 0)
        let (book, _, view) = try makeEditor("Plan\nmine")
        view.insertText("!", replacementRange: marked)
        try Data("Plan\nelsewhere".utf8).write(to: book.library.folder.appending(path: "Note.md"))
        view.setMarkedText("끝", selectedRange: NSRange(location: 1, length: 0), replacementRange: marked)
        book.check()
        XCTAssertEqual(book.conflict, .changed)
        book.keepMine()
        let saved = book.library.folder.appending(path: try XCTUnwrap(book.selection))
        XCTAssertEqual(try String(contentsOf: saved, encoding: .utf8), "Plan\nmine!끝")

        let (other, coordinator, editor) = try makeEditor("Log\nSo now it reads every session.")
        let range = (other.text as NSString).range(of: "now it reads every session.")
        other.revise(range, instruction: "") { _, _, _ in ("it skips them.", "") }
        try await waitUntil { other.revision != nil }
        coordinator.revision = other.revision
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.setMarkedText("새", selectedRange: NSRange(location: 1, length: 0), replacementRange: marked)
        other.acceptRevision()
        XCTAssertNil(other.pendingEdit, "A suggestion whose place moved is not applied at the old range")
        XCTAssertEqual(other.text, "새Log\nSo now it reads every session.")
    }

    func testRangesFromTheInputMethodOutsideTheTextAreIgnored() throws {
        let (_, _, view) = try makeEditor("hello")
        let ranges = [NSRange(location: 5, length: Int.max), NSRange(location: 100, length: 0), NSRange(location: -1, length: 0),
                      NSRange(location: Int.min, length: Int.min), NSRange(location: NSNotFound, length: -1)]
        for range in ranges {
            view.setMarkedText("ㅁ", selectedRange: NSRange(location: 5, length: 9), replacementRange: range)
            view.unmarkText()
            view.insertText("x", replacementRange: range)
        }
        XCTAssertTrue(view.string.hasPrefix("hello"))
    }

    func testTheEditorMakesRoomForAnImageOrSuggestionAtTheEnd() throws {
        let text = "Title\n![](Images/a.png)"
        let (book, coordinator, view) = try makeEditor(text)
        let images = book.library.folder.appending(path: "Images", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        let image = NSImage(size: NSSize(width: 400, height: 300), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: images.appending(path: "a.png"))
        coordinator.restyle(view)
        let line = (text as NSString).range(of: "![](Images/a.png)")
        let row = try XCTUnwrap(view.rect(of: line))
        XCTAssertGreaterThanOrEqual(view.contentHeight, row.maxY + 6 + 300, "The image at the end is not clipped")

        view.string = "Title\nlast line"
        let range = ("Title\nlast line" as NSString).range(of: "last line")
        coordinator.revision = NoteRevision(range: range, replacement: "end", summary: "", in: view.string)
        coordinator.cardHeight = 400
        coordinator.restyle(view)
        let paragraph = try XCTUnwrap(view.rect(of: try XCTUnwrap(coordinator.revision).paragraph))
        XCTAssertGreaterThanOrEqual(view.contentHeight, paragraph.minY - NoteTextView.cardOffset + 400,
                                    "A suggestion at the end is not clipped")
    }

    func testTaskTextStartsAsFarFromItsBoxAsListTextFromItsDot() throws {
        let text = "Title\n\n- Bullet\n- [ ] Open\n- [x] Done\n"
        let (_, coordinator, view) = try makeEditor(text)
        coordinator.restyle(view)
        let layout = try XCTUnwrap(view.layoutManager)
        func start(_ word: String) -> CGFloat {
            layout.location(forGlyphAt: layout.glyphIndexForCharacter(at: (text as NSString).range(of: word).location)).x
        }
        XCTAssertEqual(start("Done"), start("Open"), accuracy: 0.5)
        XCTAssertEqual(start("Open") - NoteStyler.boxEnd, start("Bullet") - NoteStyler.bulletEnd, accuracy: 0.5)
    }
}
