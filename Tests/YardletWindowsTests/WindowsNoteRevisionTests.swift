import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsNoteRevisionTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory
        .appending(path: "yardlet 노트 제안 \(UUID().uuidString)", directoryHint: .isDirectory)
    private let suite = "WindowsNoteRevisionTests-\(UUID().uuidString)"

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeBook(_ text: String) throws -> NoteBook {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        NoteFolder.remember(folder, in: defaults)
        let book = NoteBook(defaults: defaults)
        book.saveDelay = .seconds(60)
        book.create()
        book.edit(text)
        return book
    }

    private func waitUntil(_ isDone: @MainActor () -> Bool) async throws {
        for _ in 0..<500 where !isDone() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(isDone())
    }

    func testTheAnswerWaitsForAChoiceAndGoesWithItsParagraph() async throws {
        let book = try makeBook("기록\rfirst words\rlast")
        XCTAssertEqual(book.text, "기록\nfirst words\nlast")
        let range = (book.text as NSString).range(of: "first words")
        book.revise(range, instruction: "shorter") { passage, note, instruction in
            XCTAssertEqual(passage, "first words")
            XCTAssertEqual(note, "기록\nfirst words\nlast")
            XCTAssertEqual(instruction, "shorter")
            return ("one\r\ntwo", "Shorter")
        }
        try await waitUntil { book.revision != nil }
        XCTAssertEqual(book.text, "기록\nfirst words\nlast")
        book.edit("기록\nfirst words\nlast, and more")
        XCTAssertNotNil(book.revision)
        book.acceptRevision()
        let edit = try XCTUnwrap(book.pendingEdit)
        XCTAssertEqual(edit.range, range)
        XCTAssertEqual(Array(edit.replacement.utf8), Array("one\ntwo".utf8))
        XCTAssertNil(book.revision)
        book.finish(edit)
        XCTAssertNil(book.pendingEdit)
    }

    func testAChangedParagraphRefusesTheAnswer() async throws {
        let book = try makeBook("Log\nfirst words\nlast"), range = NSRange(location: 4, length: 11)
        book.revise(range, instruction: "") { _, _, _ in ("short", "") }
        try await waitUntil { book.revision != nil }
        book.edit("Log\nfirst few words\nlast")
        XCTAssertNil(book.revision)
        XCTAssertNil(book.pendingEdit)

        book.edit("Log\nfirst words\nlast")
        book.revise(range, instruction: "") { [weak book] _, _, _ in
            book?.edit("Log\nother words\nlast")
            return ("short", "")
        }
        let refused = NoteBook.Asking.failed(L10n.string("The text changed before the suggestion arrived."))
        try await waitUntil { book.asking == refused }
        XCTAssertNil(book.revision)
        XCTAssertEqual(book.text, "Log\nother words\nlast")
    }

    func testWhatTheAgentGets() throws {
        let prompt = NoteRevisionPrompt.prompt(selection: "passage", note: String(repeating: "n", count: 5_000), instruction: " ")
        XCTAssertTrue(prompt.contains("Make it clearer and shorter"))
        XCTAssertTrue(prompt.contains(String(repeating: "n", count: NoteRevisionPrompt.contextLimit)))
        XCTAssertFalse(prompt.contains(String(repeating: "n", count: NoteRevisionPrompt.contextLimit + 1)))
        XCTAssertEqual(NoteRevisionPrompt.parse("Here: {\"replacement\": \"b\", \"summary\": \" s \"}")?.summary, "s")
        XCTAssertNil(NoteRevisionPrompt.parse("{\"replacement\": \"\"}"))
        let book = try makeBook("Plan\nbody")
        let words = book.handoff("Do it")
        XCTAssertEqual(book.selection, "Plan.md")
        XCTAssertTrue(words.contains(folder.appending(path: "Plan.md").nativePath), words)
        XCTAssertTrue(words.hasSuffix("```markdown\nPlan\nbody\n```"))
    }
}
