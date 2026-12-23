import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsFileEditorTests: XCTestCase {
    func testLineEndsComeBackAsTheyWere() throws {
        for source in ["one\r\ntwo\r\n", "one\ntwo\n", "one\ntwo", "\n", "", "가나\r\n다"] {
            let text = try XCTUnwrap(EditableFileText(source))
            XCTAssertFalse(text.shown.utf8.contains(10))
            XCTAssertEqual(Array(text.source(from: text.shown).utf8), Array(source.utf8))
        }
        let windows = try XCTUnwrap(EditableFileText("one\r\ntwo\r\n"))
        XCTAssertEqual(windows.shown, "one\rtwo\r")
        XCTAssertEqual(windows.lineCount, 3)
        XCTAssertEqual(Array(windows.source(from: "one\rand a half\ntwo\r\n").utf8), Array("one\r\nand a half\r\ntwo\r\n".utf8))
        let unix = try XCTUnwrap(EditableFileText("one\ntwo"))
        XCTAssertEqual(Array(unix.source(from: "one\r\rtwo").utf8), Array("one\n\ntwo".utf8))
    }

    func testASoftBreakOfTheBoxIsSavedAsALineEnd() throws {
        for (source, end) in [("one\r\ntwo", "\r\n"), ("one\ntwo", "\n")] {
            let text = try XCTUnwrap(EditableFileText(source))
            for soft in ["\u{0B}", "\u{0C}", "\u{2028}", "\u{2029}"] {
                let shown = text.shown(in: "one\(soft)a가\rtwo\(soft)\r")
                XCTAssertEqual(Array(shown.utf8), Array("one\ra가\rtwo\r".utf8))
                XCTAssertEqual(EditableFileText.lineCount(of: shown), 4)
                XCTAssertEqual(Array(text.source(from: shown).utf8), Array("one\(end)a가\(end)two\(end)".utf8))
            }
        }
        let pages = try XCTUnwrap(EditableFileText("one\n\u{0C}\ntwo"))
        let shown = pages.shown(in: "one\r\u{0C}\rtwo\u{0B}\r")
        XCTAssertEqual(Array(pages.source(from: shown).utf8), Array("one\n\u{0C}\ntwo\n".utf8))
    }

    func testMixedLineEndsAndLongFilesAreOnlyRead() {
        XCTAssertNil(EditableFileText("one\r\ntwo\n"))
        XCTAssertNil(EditableFileText("one\ntwo\r\n"))
        XCTAssertNil(EditableFileText("one\rtwo"))
        XCTAssertNil(EditableFileText("one\r"))
        let most = String(repeating: "\n", count: EditableFileText.lineLimit - 1)
        XCTAssertEqual(EditableFileText(most)?.lineCount, EditableFileText.lineLimit)
        XCTAssertNil(EditableFileText(most + "\n"))
        XCTAssertNil(EditableFileText(String(repeating: "a", count: EditableFileText.characterLimit + 1)))
    }

    func testLinesAreCountedAsTheBoxHasThem() {
        XCTAssertEqual(EditableFileText.lineCount(of: ""), 1)
        XCTAssertEqual(EditableFileText.lineCount(of: "a\rb\r"), 3)
    }

    @MainActor
    func testAnEditIsKeptAsADraftUntilItIsSaved() async throws {
        let folder = URL.temporaryDirectory.appending(path: "yardlet-edit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "notes.txt")
        try Data("one\r\ntwo\r\n".utf8).write(to: file)
        let state = WorkspaceFilesState()
        state.open(file, in: folder)
        for _ in 0..<1_500 where state.document == nil { try await Task.sleep(for: .milliseconds(20)) }
        let document = try XCTUnwrap(state.document), text = try XCTUnwrap(EditableFileText(document.text))
        state.edit(text.source(from: text.shown + "three\r"))
        XCTAssertTrue(state.isDirty)
        XCTAssertEqual(try Data(contentsOf: file), Data("one\r\ntwo\r\n".utf8))
        await state.save(in: folder)
        XCTAssertNil(state.saveError)
        XCTAssertFalse(state.isDirty)
        XCTAssertEqual(state.document?.id, document.id)
        XCTAssertEqual(try Data(contentsOf: file), Data("one\r\ntwo\r\nthree\r\n".utf8))
        state.edit("mine\r\n")
        try Data("theirs\r\n".utf8).write(to: file)
        await state.save(in: folder)
        XCTAssertNotNil(state.saveError)
        XCTAssertTrue(state.isDirty)
        XCTAssertEqual(try Data(contentsOf: file), Data("theirs\r\n".utf8))
    }
}
