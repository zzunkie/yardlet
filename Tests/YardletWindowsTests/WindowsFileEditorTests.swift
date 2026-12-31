import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsFileEditorTests: XCTestCase {
    func testThePortionOfColorsFollowsTheTimeTheLastOneTook() {
        XCTAssertEqual(FileEditorPaint.portion(after: 200, in: .milliseconds(20)), 500)
        XCTAssertEqual(FileEditorPaint.portion(after: 800, in: .milliseconds(200)), 200)
        XCTAssertEqual(FileEditorPaint.portion(after: 200, in: .microseconds(1)), 800)
        XCTAssertEqual(FileEditorPaint.portion(after: 200, in: .seconds(3)), 100)
    }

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
        let line = String(repeating: "a", count: EditableFileText.lineLengthLimit)
        XCTAssertNotNil(EditableFileText("\(line)\n\(line)"))
        XCTAssertNil(EditableFileText("one\n\(line)a\ntwo"))
        let many = EditableFileText.characterLimit / EditableFileText.lineLengthLimit
        XCTAssertNotNil(EditableFileText(String(repeating: "\(line)\n", count: many - 1)))
        XCTAssertNil(EditableFileText(String(repeating: "\(line)\n", count: many)))
    }

    func testALinksColumnIsAPlaceInItsLine() {
        let starts = [0, 4, 5], places = [(1, 1, 0), (1, 3, 2), (1, 90, 3), (2, 2, 4), (3, 3, 7), (3, 90, 8), (9, 0, 5), (0, -1, 0)]
        for (line, column, place) in places {
            XCTAssertEqual(EditableFileText.place(line: line, column: column, in: starts, length: 8), place, "\(line):\(column)")
        }
    }

    func testAFileNamedInCodeKeepsItsColumn() throws {
        let folder = URL.temporaryDirectory.appending(path: "yardlet-column-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "one\ntwo\n".write(to: folder.appending(path: "a.swift"), atomically: true, encoding: .utf8)
        let named: [(String, Int?, Int?)] = [("a.swift", nil, nil), ("a.swift:2", 2, nil), ("a.swift:2:3", 2, 3), ("a.swift#L2", 2, nil),
                                            ("a.swift#L2C3", 2, 3), ("a.swift#L1-L2", 1, nil)]
        for (code, line, column) in named {
            let url = try XCTUnwrap(TranscriptFileReference.url(for: code, in: folder), code)
            let place = try WorkspaceFileLocation.opening(url, in: folder)
            XCTAssertEqual(place.relativePath, "a.swift", code)
            XCTAssertEqual(place.line, line, code)
            XCTAssertEqual(place.column, column, code)
        }
    }

    func testWordsTypedInTwoWindowsAtOnceAreBothKept() {
        let base = "one\rtwo\rthree"
        func joined(_ own: String, _ other: String) -> String { EditableFileText.joined(own, other, from: base) }
        XCTAssertEqual(joined("one\rtwo\rthree!", "zero\rone\rtwo\rthree"), "zero\rone\rtwo\rthree!")
        XCTAssertEqual(joined("zero\rone\rtwo\rthree", "one\rtwo\rthree!"), "zero\rone\rtwo\rthree!")
        XCTAssertEqual(joined("one\rtwo A\rthree", "one\rtwo B\rthree"), "one\rtwo B A\rthree")
        XCTAssertEqual(joined("one\rtXo\rthree", "one\rtYo\rthree"), "one\rtYXo\rthree")
        XCTAssertEqual(joined("one\rthree", "one\rtwo\rthree four"), "one\rthree four")
        XCTAssertEqual(joined(base, "one"), "one")
        XCTAssertEqual(joined("one", base), "one")
    }

    func testASyllableBeingComposedIsNeitherLostNorDoubled() {
        XCTAssertEqual(EditableFileText.joined("one!", "one!", from: "one"), "one!")
        for (theirs, expected) in [(("zero\rab", ""), "zero\rab각\r"), (("ab", " end"), "ab각 end\r")] {
            var box = "ab\r", model = "ab\r"
            for (step, syllable) in ["ㄱ", "가", "각"].enumerated() {
                let next = "ab\(syllable)\r"
                model = EditableFileText.joined(next, model, from: box)
                box = next
                if step == 0 { model = "\(theirs.0)ㄱ\(theirs.1)\r" }
            }
            XCTAssertEqual(model, expected)
            XCTAssertEqual(EditableFileText.joined(box, model, from: box), expected)
            let change = EditableFileText.change(from: box, to: model)
            var units = Array(box.utf16)
            units.replaceSubrange(change.range, with: Array(change.words.utf16))
            XCTAssertEqual(String(decoding: units, as: UTF16.self), expected)
        }
    }

    func testTheCaretStaysAtItsWordsWhenTheFileIsReadAgain() {
        let places: [(old: String, new: String, selected: Range<Int>, moved: Range<Int>)] = [
            ("one\rtwo\r", "zero\rone\rtwo\r", 5..<5, 10..<10), ("one\rtwo\rthree", "two\rthree", 5..<6, 1..<2),
            ("one\rtwo", "one\rtwo\rthree", 7..<7, 7..<7), ("one\rtwo\rsix", "one\rsix", 5..<5, 4..<4),
            ("one\rtwo", "one\rtwo", 2..<6, 2..<6), ("one\rtwo", "", 3..<7, 0..<0), ("", "one", 0..<0, 0..<0)
        ]
        for (old, new, selected, moved) in places {
            XCTAssertEqual(EditableFileText.moved(selected, from: old, to: new), moved, new)
        }
    }

    func testAnotherWindowsEditIsTakenWhereItWasMade() {
        let edits: [(old: String, new: String, range: Range<Int>, words: String)] = [
            ("one\rtwo\r", "one\rtoo\r", 5..<6, "o"), ("aa", "aaa", 2..<2, "a"), ("one\rtwo", "one", 3..<7, ""),
            ("", "\r가", 0..<0, "\r가"), ("a😀b", "a😁b", 1..<3, "😁"), ("😀", "\u{1FA00}", 0..<2, "\u{1FA00}"),
            ("a😀", "a😀😀", 3..<3, "😀"), ("same", "same", 4..<4, "")
        ]
        for (old, new, range, words) in edits {
            let change = EditableFileText.change(from: old, to: new)
            XCTAssertEqual(change.range, range, new)
            XCTAssertEqual(change.words, words, new)
            var units = Array(old.utf16)
            units.replaceSubrange(change.range, with: Array(change.words.utf16))
            XCTAssertEqual(units, Array(new.utf16), new)
        }
        for source in ["one\r\ntwo\r\n", "one\n\ntwo", "가"] {
            XCTAssertEqual(EditableFileText.shown(source), EditableFileText(source)?.shown)
        }
    }

    func testAMarkdownFileWithoutAPreviewCanStillBeEdited() {
        let inner = (1...140).map { "  - \($0)\n" }.joined()
        let items = (1...12).map { "- \($0)\n\(inner)" }.joined()
        let document = WorkspaceFileDocument(path: "notes.md", text: items)
        guard case .sourceOnly = WorkspaceFilePreview.read(document, as: .markdown) else { return XCTFail("a preview was made") }
        XCTAssertNotNil(EditableFileText(document.text))
    }

    func testLinesAreCountedAsTheBoxHasThem() {
        XCTAssertEqual(EditableFileText.lineCount(of: ""), 1)
        XCTAssertEqual(EditableFileText.lineCount(of: "a\rb\r"), 3)
    }

    private func tokens(_ text: String) -> [FileColors.Token] { TranscriptCodeSyntax.tokens(in: text, language: "swift") }

    private func painted(_ steps: [(text: String, caret: Int)]) -> [TranscriptCodeSyntax.Kind?] {
        var colors = FileColors(count: 0), kinds: [TranscriptCodeSyntax.Kind?] = [], shown: [UInt16] = []
        for step in steps {
            let next = Array(step.text.utf16), added = next.count - shown.count
            colors.edited(from: shown, to: next, caret: step.caret)
            if added >= 0 {
                let place = step.caret - added
                kinds.insert(contentsOf: Array(repeating: place > 0 ? kinds[place - 1] : nil, count: added), at: place)
            } else {
                kinds.removeSubrange(step.caret..<(step.caret - added))
            }
            shown = next
            guard let change = colors.change(to: tokens(step.text), count: next.count) else { continue }
            for index in change.range.location..<NSMaxRange(change.range) { kinds[index] = nil }
            for token in change.tokens {
                for index in token.range.location..<NSMaxRange(token.range) { kinds[index] = token.kind }
            }
        }
        return kinds
    }

    private func expected(_ text: String) -> [TranscriptCodeSyntax.Kind?] {
        var kinds: [TranscriptCodeSyntax.Kind?] = Array(repeating: nil, count: text.utf16.count)
        for token in tokens(text) {
            for index in token.range.location..<NSMaxRange(token.range) { kinds[index] = token.kind }
        }
        return kinds
    }

    func testAnEditColorsWhatItChanged() {
        let line = "  let a = \"s\"\r"
        for steps in [[("let", 3), ("let foo", 7)], [("foo(\"s\")", 8), ("foo(\"s\"))", 8)],
                      [(line + "1", 15), (line + line + "1", 28)],
                      [("a\rlet b\r1", 9), ("/*a\rlet b\r1", 2), ("a\rlet b\r1", 0)], [("let가 1", 6), ("let 1", 3)],
                      [("\"a\" 2", 5), ("", 0), ("return", 6)]] as [[(text: String, caret: Int)]] {
            XCTAssertEqual(painted(steps), expected(steps.last?.text ?? ""), steps.last?.text ?? "")
        }
    }

    func testOnlyWhatAnEditTouchedIsColoredAgain() throws {
        let start = (1...50).map { "let a\($0) = \($0)\r" }.joined()
        let next = start.replacingOccurrences(of: "a25 = 25", with: "a25 = 257")
        var colors = FileColors(count: start.utf16.count)
        let first = try XCTUnwrap(colors.change(to: tokens(start), count: start.utf16.count))
        XCTAssertEqual(first.range, NSRange(location: 0, length: start.utf16.count))
        XCTAssertNil(colors.change(to: tokens(start), count: start.utf16.count))
        let caret = (next as NSString).range(of: "257").upperBound
        colors.edited(from: Array(start.utf16), to: Array(next.utf16), caret: caret)
        let change = try XCTUnwrap(colors.change(to: tokens(next), count: next.utf16.count))
        XCTAssertEqual(change.tokens.map { (next as NSString).substring(with: $0.range) }, ["257"])
        colors.forget()
        XCTAssertEqual(colors.change(to: tokens(next), count: next.utf16.count)?.tokens.count, 100)
    }

    func testAStepBackKeepsTheColorsItBroughtBack() {
        let start = "let a = 1\rlet b = 2\r", next = start + "let c = 3\r"
        var colors = FileColors(count: start.utf16.count)
        _ = colors.change(to: tokens(start), count: start.utf16.count)
        colors.edited(from: Array(start.utf16), to: Array(next.utf16), caret: next.utf16.count)
        _ = colors.change(to: tokens(next), count: next.utf16.count)
        colors.restored()
        XCTAssertNil(colors.change(to: tokens(start), count: start.utf16.count))
        colors.edited(from: Array(start.utf16), to: Array(next.utf16), caret: next.utf16.count)
        let change = colors.change(to: tokens(next), count: next.utf16.count)
        XCTAssertEqual(change?.tokens.map { (next as NSString).substring(with: $0.range) }, ["let", "3"])
        colors.restored()
        colors.edited(from: Array(next.utf16), to: Array(start.utf16), caret: start.utf16.count)
        XCTAssertEqual(colors.change(to: tokens(start), count: start.utf16.count)?.tokens.count, 4)
    }

    func testTypingRightAfterAStepBackColorsOnlyWhatWasTyped() {
        let start = (1...50).map { "let a\($0) = \($0)\r" }.joined(), next = start + "let c = 3\r"
        var colors = FileColors(count: start.utf16.count)
        colors.restored(to: .init(tokens: tokens(start), count: start.utf16.count))
        XCTAssertNil(colors.change(to: tokens(start), count: start.utf16.count))
        colors.restored(to: .init(tokens: tokens(start), count: start.utf16.count))
        colors.edited(from: Array(start.utf16), to: Array(next.utf16), caret: next.utf16.count)
        let change = colors.change(to: tokens(next), count: next.utf16.count)
        XCTAssertEqual(change?.tokens.map { (next as NSString).substring(with: $0.range) }, ["let", "3"])
    }

    func testAWholeFileIsColoredInParts() {
        let text = (1...50).map { "let a\($0) = \($0)\r" }.joined(), count = text.utf16.count, all = tokens(text)
        var colors = FileColors(count: count), ranges: [NSRange] = [], found: [FileColors.Token] = []
        while let change = colors.change(to: all, count: count, most: { _ in 30 }) {
            XCTAssertEqual(change.range.location, ranges.last.map(NSMaxRange) ?? 0)
            ranges.append(change.range)
            found += change.tokens
            XCTAssertEqual(colors.isPartlyColored, ranges.count < 4)
        }
        XCTAssertEqual(ranges.count, 4)
        XCTAssertEqual(ranges.last.map(NSMaxRange), count)
        XCTAssertEqual(found, all)
        colors.forget()
        let first = colors.change(to: all, count: count, most: { _ in 30 })
        let next = text + "let z = 1\r"
        colors.edited(from: Array(text.utf16), to: Array(next.utf16), caret: next.utf16.count)
        let rest = colors.change(to: tokens(next), count: next.utf16.count)
        XCTAssertEqual(rest?.range.location, first.map { NSMaxRange($0.range) })
        XCTAssertEqual(rest?.tokens.count, 72)
    }

    func testNewColorsAlsoReachThePartsPaintedBefore() {
        let text = (1...50).map { "let a\($0) = \($0)\r" }.joined(), count = text.utf16.count, all = tokens(text)
        for painted in 1...4 {
            var colors = FileColors(count: count)
            for _ in 0..<painted { _ = colors.change(to: all, count: count, most: { _ in 30 }) }
            colors.forget()
            var end = 0, found: [FileColors.Token] = []
            while let change = colors.change(to: all, count: count, most: { _ in 30 }) {
                XCTAssertEqual(change.range.location, end)
                end = NSMaxRange(change.range)
                found += change.tokens
            }
            XCTAssertEqual(end, count)
            XCTAssertEqual(found, all)
        }
    }

    func testPlainTextStaysAsItIs() {
        var colors = FileColors(count: 5)
        XCTAssertNil(colors.change(to: [], count: 5))
        colors.edited(from: Array("notes".utf16), to: Array("notes!".utf16), caret: 6)
        XCTAssertNil(colors.change(to: [], count: 6))
    }

    func testColorsFindTheirPlaceBetweenWindowsLineEnds() {
        let source = "let a\r\nlet b // c\r\nlet d"
        let document = WorkspaceFileDocument(path: "a.swift", text: source)
        let shown = (source.replacingOccurrences(of: "\r\n", with: "\r")) as NSString
        let words = FileColors.shown(document).map { shown.substring(with: $0.range).trimmingCharacters(in: .newlines) }
        XCTAssertEqual(words, ["let", "let", "// c", "let"])
    }

    func testAnEditedDocumentAwaitsItsHighlight() {
        let opened = WorkspaceFileDocument(path: "a.swift", text: "let a = 1\n")
        let edited = WorkspaceFileDocument(path: "a.swift", text: "let b = 1\n", highlight: .later(keeping: opened.highlightID))
        XCTAssertFalse(opened.awaitsHighlight)
        XCTAssertTrue(edited.awaitsHighlight)
        XCTAssertFalse(edited.highlighted([]).awaitsHighlight)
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

    @MainActor
    private final class FilesDuringASave: WorkspaceFiles {
        struct Lost: LocalizedError { var errorDescription: String? { "lost" } }

        let files = LocalWorkspaceFiles()
        let isLocal: Bool
        var during: @MainActor () async throws -> Void = {}
        var losesAnswers = false
        var older: WorkspaceFileDocument?

        init(isLocal: Bool = true) { self.isLocal = isLocal }

        func index(in workspace: URL) async throws -> WorkspaceFileIndex { try await files.index(in: workspace) }

        func read(_ location: WorkspaceFileLocation, in workspace: URL) async throws -> WorkspaceFileContent {
            if let older { return .document(older) }
            return try await files.read(location, in: workspace)
        }

        func save(path: String, text: String, expectedDigest: String, encoding: WorkspaceFileEncoding,
                  in workspace: URL) async throws -> WorkspaceFileDocument {
            let act = during
            during = {}
            try await act()
            let saved = try await files.save(path: path, text: text, expectedDigest: expectedDigest, encoding: encoding,
                                             in: workspace)
            if losesAnswers { throw Lost() }
            return saved
        }

        func discard(_ copy: WorkspaceFileMedia) { files.discard(copy) }
    }

    @MainActor
    private func inAFolder(_ act: (URL) async throws -> Void) async throws {
        let folder = URL.temporaryDirectory.appending(path: "yardlet-typed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await act(folder)
    }

    @MainActor
    private func open(_ name: String, _ state: WorkspaceFilesState, in folder: URL) async throws {
        state.open(.init(relativePath: name), in: folder)
        for _ in 0..<1_500 where state.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(state.document?.path, name)
    }

    private func words(of name: String, in folder: URL) throws -> String {
        String(decoding: try Data(contentsOf: folder.appending(path: name)), as: UTF8.self)
    }

    @MainActor
    func testWhatIsTypedDuringASaveStaysToBeSaved() async throws {
        try await inAFolder { folder in
            for (typed, isLeft) in [("one two three", true), ("one", true), ("one two", false)] {
                try Data("one".utf8).write(to: folder.appending(path: "a.txt"))
                let files = FilesDuringASave(), state = WorkspaceFilesState(provider: files)
                try await open("a.txt", state, in: folder)
                state.edit("one two")
                files.during = { [weak state] in state?.edit(typed) }
                await state.save(in: folder)
                XCTAssertNil(state.saveError)
                XCTAssertEqual(try words(of: "a.txt", in: folder), "one two")
                XCTAssertEqual(state.isDirty, isLeft, typed)
                XCTAssertEqual(state.document?.text, typed)
                guard isLeft else { continue }
                await state.save(in: folder)
                XCTAssertNil(state.saveError)
                XCTAssertFalse(state.isDirty)
                XCTAssertEqual(try words(of: "a.txt", in: folder), typed)
            }
        }
    }

    @MainActor
    func testASaveAskedForDuringASaveIsMadeAfterItAlsoWhenAnotherFileIsOpenedMeanwhile() async throws {
        try await inAFolder { folder in
            for name in ["a.txt", "b.txt"] { try Data("one".utf8).write(to: folder.appending(path: name)) }
            let files = FilesDuringASave(), state = WorkspaceFilesState(provider: files)
            try await open("a.txt", state, in: folder)
            for (typed, goes) in [("three", false), ("one", false), ("four", true)] {
                state.edit("two")
                files.during = { [weak state] in
                    guard let state else { return }
                    state.edit(typed)
                    XCTAssertTrue(state.isDirty)
                    await state.save(in: folder)
                    if goes { try await self.open("b.txt", state, in: folder) }
                }
                await state.save(in: folder)
                XCTAssertFalse(state.hasSaves)
                XCTAssertNil(state.preferences.drafts)
                XCTAssertEqual(try words(of: "a.txt", in: folder), typed)
                XCTAssertEqual(state.document?.text, goes ? "one" : typed)
            }
        }
    }

    @MainActor
    func testAnUndoDuringASaveStaysWhenAnotherFileIsOpenedMeanwhile() async throws {
        try await inAFolder { folder in
            for name in ["a.txt", "b.txt"] { try Data("one".utf8).write(to: folder.appending(path: name)) }
            let files = FilesDuringASave(), state = WorkspaceFilesState(provider: files)
            try await open("a.txt", state, in: folder)
            state.edit("two")
            files.during = { [weak state] in
                guard let state else { return }
                state.edit("one")
                try await self.open("b.txt", state, in: folder)
            }
            await state.save(in: folder)
            XCTAssertEqual(try words(of: "a.txt", in: folder), "two")
            try await open("a.txt", state, in: folder)
            XCTAssertEqual(state.document?.text, "one")
            XCTAssertTrue(state.isDirty)
            XCTAssertNil(state.saveError)
            await state.save(in: folder)
            XCTAssertEqual(try words(of: "a.txt", in: folder), "one")
            XCTAssertFalse(state.isDirty)
        }
    }

    @MainActor
    func testTheFileOfASaveWhoseAnswerWasLostTakesWhatWasTypedSince() async throws {
        try await inAFolder { folder in
            for (typed, opensAnew) in [("one two three", false), ("one two three", true), ("one", false), ("one", true)] {
                try Data("one".utf8).write(to: folder.appending(path: "a.txt"))
                let files = FilesDuringASave(isLocal: false)
                var state = WorkspaceFilesState(provider: files)
                try await open("a.txt", state, in: folder)
                state.edit("one two")
                files.losesAnswers = true
                await state.save(in: folder)
                files.losesAnswers = false
                XCTAssertEqual(state.saveError, "lost")
                state.edit(typed)
                XCTAssertTrue(state.isDirty)
                if opensAnew {
                    let kept = try JSONDecoder().decode(WorkspaceFilePreferences.self, from: JSONEncoder().encode(state.preferences))
                    state = WorkspaceFilesState(preferences: kept, provider: files)
                    try await open("a.txt", state, in: folder)
                } else {
                    state.readAgain(in: folder)
                    for _ in 0..<1_500 where state.isLoading { try await Task.sleep(for: .milliseconds(20)) }
                }
                XCTAssertNil(state.saveError)
                XCTAssertTrue(state.isDirty)
                XCTAssertEqual(state.document?.text, typed)
                await state.save(in: folder)
                XCTAssertNil(state.saveError)
                XCTAssertFalse(state.isDirty)
                XCTAssertEqual(try words(of: "a.txt", in: folder), typed)
            }
        }
    }

    @MainActor
    func testASaveAfterALostAnswerKnowsItsOwnFileBeforeItIsReadAgain() async throws {
        try await inAFolder { folder in
            for typed in ["one two", "one two three", "one"] {
                try Data("one".utf8).write(to: folder.appending(path: "a.txt"))
                let files = FilesDuringASave(isLocal: false), state = WorkspaceFilesState(provider: files)
                try await open("a.txt", state, in: folder)
                state.edit("one two")
                files.losesAnswers = true
                await state.save(in: folder)
                files.losesAnswers = false
                if typed != "one two" { state.edit(typed) }
                await state.save(in: folder)
                XCTAssertNil(state.saveError, typed)
                XCTAssertFalse(state.isDirty, typed)
                XCTAssertEqual(state.document?.text, typed)
                XCTAssertEqual(try words(of: "a.txt", in: folder), typed)
                state.edit("four")
                await state.save(in: folder)
                XCTAssertNil(state.saveError, typed)
                XCTAssertEqual(try words(of: "a.txt", in: folder), "four")
            }
        }
    }

    @MainActor
    func testAFileChangedByAnotherAfterALostAnswerIsLeftAlone() async throws {
        try await inAFolder { folder in
            try Data("one".utf8).write(to: folder.appending(path: "a.txt"))
            let files = FilesDuringASave(isLocal: false), state = WorkspaceFilesState(provider: files)
            try await open("a.txt", state, in: folder)
            state.edit("one two")
            files.losesAnswers = true
            await state.save(in: folder)
            files.losesAnswers = false
            try Data("theirs".utf8).write(to: folder.appending(path: "a.txt"))
            for typed in ["one two", "one two three"] {
                state.edit(typed)
                await state.save(in: folder)
                XCTAssertEqual(state.saveError, WorkspaceFileError.changedOnDisk.localizedDescription)
                XCTAssertTrue(state.isDirty)
                XCTAssertEqual(state.document?.text, typed)
                XCTAssertEqual(try words(of: "a.txt", in: folder), "theirs")
            }
        }
    }

    @MainActor
    func testAnOldCopyReadAfterALostAnswerForgetsNothing() async throws {
        try await inAFolder { folder in
            try Data("one".utf8).write(to: folder.appending(path: "a.txt"))
            let files = FilesDuringASave(isLocal: false), state = WorkspaceFilesState(provider: files)
            try await open("a.txt", state, in: folder)
            let before = try XCTUnwrap(state.document)
            state.edit("one two")
            files.losesAnswers = true
            await state.save(in: folder)
            files.losesAnswers = false
            for older in [before, nil] {
                files.older = older
                state.readAgain(in: folder)
                for _ in 0..<1_500 where state.isLoading { try await Task.sleep(for: .milliseconds(20)) }
            }
            XCTAssertNil(state.saveError)
            state.edit("one two three")
            await state.save(in: folder)
            XCTAssertNil(state.saveError)
            XCTAssertEqual(try words(of: "a.txt", in: folder), "one two three")
        }
    }

    @MainActor
    func testTheWordsOfARefusedSaveStayWhileTypingGoesOn() async throws {
        try await inAFolder { folder in
            try Data("one".utf8).write(to: folder.appending(path: "a.txt"))
            let files = FilesDuringASave(), state = WorkspaceFilesState(provider: files)
            try await open("a.txt", state, in: folder)
            @MainActor func refuse(typing typed: String) async {
                state.edit("two")
                files.during = { [weak state] in
                    state?.edit(typed)
                    throw WorkspaceFileError.notWritable
                }
                await state.save(in: folder)
                XCTAssertEqual(state.saveError, WorkspaceFileError.notWritable.localizedDescription)
            }
            await refuse(typing: "two three")
            state.edit("two three four")
            XCTAssertNotNil(state.saveError)
            state.edit("one")
            XCTAssertFalse(state.isDirty)
            XCTAssertNil(state.saveError, "nothing is left to save")
            await refuse(typing: "two")
            state.edit("two three")
            XCTAssertNil(state.saveError)
            state.edit("one")
            XCTAssertFalse(state.isDirty, "nothing was written, so the text is the file's again")
        }
    }

    @MainActor
    func testALineAskedForInTheOpenFileIsANewPlaceInTheSameDocument() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-line-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "notes.txt")
        try Data("one\ntwo\nthree\n".utf8).write(to: file)
        let state = WorkspaceFilesState()
        state.open(file, in: folder)
        for _ in 0..<1_500 where state.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        let document = try XCTUnwrap(state.document), first = state.navigationID
        state.didNavigate(first)
        state.open(WorkspaceFileLocation(relativePath: document.path, line: 3), in: folder)
        XCTAssertFalse(state.isLoading)
        XCTAssertEqual(state.document?.id, document.id)
        XCTAssertNotEqual(state.navigationID, first)
        XCTAssertEqual(state.requestedLocation?.line, 3)
    }

    @MainActor
    func testANewTaskLeavesAHiddenProjectAndKeepsItsWords() {
        let shown = Project(name: "Shown", primaryRoot: URL(filePath: "C:/Shown"))
        let hidden = Project(name: "Hidden", primaryRoot: URL(filePath: "C:/Hidden"), isHidden: true)
        let draft = NewTaskDraft()
        draft.choose(hidden)
        draft.text = "Typed"
        draft.dropUnavailableProject(visible: [shown])
        XCTAssertEqual(draft.projectID, shown.id)
        XCTAssertEqual(draft.text, "Typed")
        XCTAssertEqual(draft.notice, NewTaskDraft.projectIsGone(now: "Shown"))
        draft.choose(shown)
        XCTAssertNil(draft.notice)
        draft.notice = "Something else"
        draft.dropUnavailableProject(visible: [shown])
        draft.chooseChat()
        XCTAssertEqual(draft.notice, "Something else")
        draft.choose(shown)
        draft.dropUnavailableProject(visible: [])
        XCTAssertNil(draft.workspaceURL)
        XCTAssertNil(draft.projectID)
        XCTAssertEqual(draft.text, "Typed")
    }
}
