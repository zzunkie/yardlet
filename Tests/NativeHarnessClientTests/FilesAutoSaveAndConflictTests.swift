import XCTest
@testable import NativeHarnessClient

@MainActor
final class FilesAutoSaveAndConflictTests: XCTestCase {
    private func makeWorkspace() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "yardlet-files-v1-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func write(_ path: String, text: String, in root: URL) throws -> URL {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func mtime(of url: URL) throws -> Date {
        let values = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        return try XCTUnwrap(values[.modificationDate] as? Date)
    }

    func testAutoSaveSavesAfterPauseAndSkipsUnchangedReadOnlyOrIdenticalContent() async throws {
        let root = try makeWorkspace()
        let file = try write("notes.txt", text: "original\n", in: root)
        let oldTime = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: oldTime], ofItemAtPath: file.path(percentEncoded: false))

        let state = WorkspaceFilesState(isAutoSaveEnabled: { true })
        state.autoSaveDelay = .milliseconds(25)
        state.open(file, in: root)
        try await waitUntil { state.document != nil }
        XCTAssertEqual(try mtime(of: file), oldTime, "Opening a file for reading never touches disk")

        state.edit("original\n", in: root)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(try mtime(of: file), oldTime, "Identical edit never writes to disk")

        state.edit("updated\n", in: root)
        try await waitUntil { state.saveStatus == .saved && !state.isDirty }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "updated\n")

        let afterSaveTime = Date(timeIntervalSince1970: 1_700_000_100)
        try FileManager.default.setAttributes([.modificationDate: afterSaveTime], ofItemAtPath: file.path(percentEncoded: false))
        state.edit("temporary\n", in: root)
        state.edit("updated\n", in: root)
        await state.flushAutoSaveIfEnabled(in: root)
        XCTAssertEqual(try mtime(of: file), afterSaveTime, "Reverting back to identical bytes skips writing to disk")
    }

    func testRapidSequentialAgentWritesDuringHumanTypingAutoMergeNonOverlappingChanges() async throws {
        let root = try makeWorkspace()
        let file = try write("doc.md", text: "line 1\nline 2\nline 3\nline 4\nline 5\n", in: root)
        let state = WorkspaceFilesState(isAutoSaveEnabled: { false })
        state.open(file, in: root)
        try await waitUntil { state.document != nil }

        state.edit("line 1 human\nline 2\nline 3\nline 4\nline 5\n", in: root)
        _ = try write("doc.md", text: "line 1\nline 2\nline 3\nline 4 agent-1\nline 5\n", in: root)
        _ = try write("doc.md", text: "line 1\nline 2\nline 3\nline 4 agent-1\nline 5 agent-2\n", in: root)

        await state.save(in: root)
        XCTAssertNil(state.conflict)
        XCTAssertEqual(state.saveStatus, .saved)
        XCTAssertEqual(
            try String(contentsOf: file, encoding: .utf8),
            "line 1 human\nline 2\nline 3\nline 4 agent-1\nline 5 agent-2\n"
        )
    }

    func testOverlappingConflictPersistsDraftAndResolvesWithAllThreeChoices() async throws {
        let root = try makeWorkspace()
        let file = try write("report.md", text: "# Summary\n\nbase line\n", in: root)
        let state = WorkspaceFilesState(isAutoSaveEnabled: { false })
        state.resolveConflictAuthor = { _ in ("Codex", .codex) }
        state.open(file, in: root)
        try await waitUntil { state.document != nil }

        state.edit("# Summary\n\nmy line\n", in: root)
        _ = try write("report.md", text: "# Summary\n\ncodex line\n", in: root)

        await state.save(in: root)
        let conflict = try XCTUnwrap(state.conflict)
        XCTAssertEqual(state.saveStatus, .paused)
        XCTAssertEqual(conflict.authorName, "Codex")
        XCTAssertEqual(conflict.authorHarness, .codex)
        XCTAssertNotNil(state.preferences.drafts?["report.md"], "Draft is persisted for restart survival")

        let encoded = try JSONEncoder().encode(state.preferences)
        let decoded = try JSONDecoder().decode(WorkspaceFilePreferences.self, from: encoded)
        XCTAssertEqual(decoded.drafts?["report.md"]?.text, "# Summary\n\nmy line\n")

        _ = try write("report.md", text: "# Summary\n\ncodex line v2\n", in: root)
        await state.save(in: root)
        XCTAssertEqual(state.conflict?.diskText, "# Summary\n\ncodex line v2\n", "Repeated disk changes update the same single conflict")

        state.setConflictChoice(.both, for: 0)
        await state.resolveConflict(in: root)
        XCTAssertNil(state.conflict)
        XCTAssertEqual(state.saveStatus, .saved)
        XCTAssertEqual(
            try String(contentsOf: file, encoding: .utf8),
            "# Summary\n\nmy line\ncodex line v2\n"
        )
    }

    func testGitBranchSwitchAndExternalDeletePreserveDraftWithoutDataLoss() async throws {
        let root = try makeWorkspace()
        let file = try write("feature.swift", text: "let a = 1\nlet b = 2\n", in: root)
        let state = WorkspaceFilesState(isAutoSaveEnabled: { false })
        state.open(file, in: root)
        try await waitUntil { state.document != nil }

        state.edit("let a = 100\nlet b = 2\n", in: root)
        _ = try write("feature.swift", text: "let a = 999\nlet branch = \"other\"\n", in: root)
        await state.save(in: root)
        XCTAssertNotNil(state.conflict)
        XCTAssertEqual(state.document?.text, "let a = 100\nlet b = 2\n")

        try FileManager.default.removeItem(at: file)
        await state.save(in: root)
        XCTAssertEqual(state.conflict?.isMissingOnDisk, true)
        XCTAssertEqual(state.saveStatus, .paused)

        state.setConflictChoice(.mine, for: 0)
        await state.resolveConflict(in: root)
        XCTAssertNil(state.conflict)
        XCTAssertEqual(state.saveStatus, .saved)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "let a = 100\nlet b = 2\n")
    }

    func testWriteErrorPreservesDraftAndPausesSave() async throws {
        struct DiskFullProvider: WorkspaceFiles {
            let isLocal = true
            let content: String
            func index(in workspace: URL) async throws -> WorkspaceFileIndex { .init(paths: ["a.txt"], isLimited: false) }
            func read(_ location: WorkspaceFileLocation, in workspace: URL) async throws -> WorkspaceFileContent {
                .document(WorkspaceFileDocument(path: location.relativePath, text: content,
                                                sourceDigest: WorkspaceFileService.digest(Data(content.utf8))))
            }
            func save(path: String, text: String, expectedDigest: String, encoding: WorkspaceFileEncoding,
                      in workspace: URL) async throws -> WorkspaceFileDocument {
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }

        let root = try makeWorkspace()
        let state = WorkspaceFilesState(provider: DiskFullProvider(content: "base\n"), isAutoSaveEnabled: { false })
        state.open(.init(relativePath: "a.txt"), in: root)
        try await waitUntil { state.document != nil }
        state.edit("important work\n", in: root)
        await state.save(in: root)
        XCTAssertEqual(state.saveStatus, .paused)
        XCTAssertNotNil(state.saveError)
        XCTAssertTrue(state.isDirty)
        XCTAssertEqual(state.preferences.drafts?["a.txt"]?.text, "important work\n")
    }

    func testAutoSaveToggleOffDoesNotAffectNotesAndTriggersDirtyFileCheck() async throws {
        let suite = testDefaultsSuite("AutoSaveToggle-\(UUID().uuidString)")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertTrue(FileAutoSavePreference.isEnabled(in: defaults))
        FileAutoSavePreference.setEnabled(false, in: defaults)
        XCTAssertFalse(FileAutoSavePreference.isEnabled(in: defaults))

        let root = try makeWorkspace()
        let file = try write("app.swift", text: "let x = 1\n", in: root)
        let tabs = TaskFileTabs()
        let reader = tabs.reader(for: "app.swift", in: root)
        reader.isAutoSaveEnabled = { FileAutoSavePreference.isEnabled(in: defaults) }
        reader.autoSaveDelay = .milliseconds(15)
        reader.open(file, in: root)
        try await waitUntil { reader.document != nil }

        reader.edit("let x = 2\n", in: root)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(reader.isDirty, "Auto-save OFF does not save automatically")
        XCTAssertEqual(tabs.dirtyFilePaths, ["app.swift"])
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "let x = 1\n")

        let saved = await tabs.saveAllDirty(in: root)
        XCTAssertTrue(saved)
        XCTAssertTrue(tabs.dirtyFilePaths.isEmpty)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "let x = 2\n")

        let book = try NotesDesignRenderingTests.makeBook(defaults: defaults, notes: ["Memo.md": "Title\nBody"], in: self)
        book.saveDelay = .milliseconds(15)
        book.open("Memo.md")
        book.edit("Title\nBody edited")
        try await waitUntil { book.status == .saved }
        let savedName = try XCTUnwrap(book.selection)
        XCTAssertEqual(try String(contentsOf: book.library.folder.appending(path: savedName), encoding: .utf8), "Title\nBody edited")
    }

    func testMarkdownOneHundredFilesSingleLineEditPreservesUntouchedLinesByteForByte() throws {
        let root = try makeWorkspace()
        for index in 0..<100 {
            let lineEnding = index.isMultiple(of: 2) ? "\n" : "\r\n"
            let lines = [
                "# Document \(index)",
                "",
                "Paragraph with **bold**, `code`, and trailing spaces   ",
                "",
                "| Col A | Col B |",
                "| :---: | ---: |",
                "| 1 | 2 |",
                "",
                "- [ ] Task one",
                "- [x] Task two",
                "",
                "$$E = mc^2$$",
                "",
                "```mermaid",
                "graph TD",
                "  A --> B",
                "```",
                "",
                "<div>Raw HTML block</div>",
                "",
                "Target line \(index)",
                "Final untouched line with unicode 한글 🚀"
            ]
            let original = lines.joined(separator: lineEnding) + lineEnding
            let name = "doc-\(index).md"
            let file = try write(name, text: original, in: root)
            let doc = try WorkspaceFileService.read(.init(relativePath: name), in: root)

            let view = NoteTextView.make()
            view.frame = NSRect(x: 0, y: 0, width: 600, height: 800)
            view.string = doc.text
            let parsedLines = NoteMarkdown.lines(in: view.string)
            let richBlocks = MarkdownRichBlocks.blocks(in: view.string)
            XCTAssertEqual(richBlocks.count, 4)
            NoteStyler.style(
                try XCTUnwrap(view.textStorage),
                lines: parsedLines,
                palette: NotePalette(),
                caret: NSRange(location: 0, length: 0),
                hidden: nil,
                reservations: [],
                hiddenRanges: richBlocks.map(\.range)
            )

            let target = "Target line \(index)"
            let replacement = "Target line \(index) edited"
            let ns = view.string as NSString
            let range = ns.range(of: target)
            XCTAssertNotEqual(range.location, NSNotFound)
            view.textStorage?.replaceCharacters(in: range, with: replacement)

            let edited = view.string
            let saved = try WorkspaceFileService.save(
                path: name,
                text: edited,
                expectedDigest: try XCTUnwrap(doc.sourceDigest),
                encoding: doc.encoding,
                in: root
            )
            let onDisk = try Data(contentsOf: file)
            let expected = original.replacingOccurrences(of: target, with: replacement)
            XCTAssertEqual(onDisk, Data(expected.utf8), "File \(index) changed bytes outside the edited line")
            XCTAssertEqual(saved.text, expected)
        }
    }

    func testMarkdownOverOneMegabyteFallsBackToSourceOnly() {
        let large = String(repeating: "# Heading\nBody line\n", count: (WorkspaceFilePreview.markdownBytes / 20) + 50)
        XCTAssertGreaterThan(large.utf8.count, WorkspaceFilePreview.markdownBytes)
        let doc = WorkspaceFileDocument(path: "huge.md", text: large)
        let preview = WorkspaceFilePreview.read(doc, as: .markdown)
        if case .sourceOnly = preview {
        } else {
            XCTFail("Markdown over 1 MB must fall back to sourceOnly")
        }
    }

    func testExternalEditorMRUOrderingAndSafeLaunchTargetValidation() throws {
        let root = try makeWorkspace()
        let file = try write("main.swift", text: "print(1)\n", in: root)
        let appBundle = root.appending(path: "Fake.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: appBundle, withIntermediateDirectories: true)

        XCTAssertTrue(ExternalEditorCatalog.isSafeLaunchTarget(file))
        XCTAssertFalse(ExternalEditorCatalog.isSafeLaunchTarget(appBundle))
        XCTAssertFalse(ExternalEditorCatalog.isSafeLaunchTarget(root.appending(path: "missing.swift")))
        XCTAssertFalse(ExternalEditorCatalog.isSafeLaunchTarget(URL(string: "https://example.com/a.swift")!))

        let vscode = ExternalEditor(id: "com.microsoft.VSCode", name: "Visual Studio Code", appURL: URL(filePath: "/Applications/VSCode.app"))
        let cursor = ExternalEditor(id: "com.todesktop.230313mzl4w4u92", name: "Cursor", appURL: URL(filePath: "/Applications/Cursor.app"))
        let zed = ExternalEditor(id: "dev.zed.Zed", name: "Zed", appURL: URL(filePath: "/Applications/Zed.app"))

        let recent1 = ExternalEditorCatalog.recording(zed.id, recentIDs: [])
        XCTAssertEqual(ExternalEditorCatalog.ordered([vscode, cursor, zed], recentIDs: recent1).map(\.id), [zed.id, vscode.id, cursor.id])

        let recent2 = ExternalEditorCatalog.recording(cursor.id, recentIDs: recent1)
        XCTAssertEqual(ExternalEditorCatalog.ordered([vscode, cursor, zed], recentIDs: recent2).map(\.id), [cursor.id, zed.id, vscode.id])
    }

    func testRemoteFileKeepsDraftWhenDisconnectedAndMergesOnReconnect() async throws {
        final class FakeRemoteProvider: WorkspaceFiles {
            let isLocal = false
            var connected = false
            var diskText = "line 1\nline 2\nline 3\n"
            func index(in workspace: URL) async throws -> WorkspaceFileIndex { .init(paths: ["remote.txt"], isLimited: false) }
            func read(_ location: WorkspaceFileLocation, in workspace: URL) async throws -> WorkspaceFileContent {
                guard connected else { throw WorkspaceFileError.unreached }
                return .document(WorkspaceFileDocument(path: location.relativePath, text: diskText,
                                                       sourceDigest: WorkspaceFileService.digest(Data(diskText.utf8))))
            }
            func save(path: String, text: String, expectedDigest: String, encoding: WorkspaceFileEncoding,
                      in workspace: URL) async throws -> WorkspaceFileDocument {
                guard connected else { throw WorkspaceFileError.unreached }
                let currentDigest = WorkspaceFileService.digest(Data(diskText.utf8))
                guard currentDigest == expectedDigest else { throw WorkspaceFileError.changedOnDisk }
                diskText = text
                return WorkspaceFileDocument(path: path, text: text, sourceDigest: WorkspaceFileService.digest(Data(text.utf8)))
            }
        }

        let root = try makeWorkspace()
        let provider = FakeRemoteProvider()
        provider.connected = true
        let state = WorkspaceFilesState(provider: provider, isAutoSaveEnabled: { true })
        state.autoSaveDelay = .milliseconds(20)
        state.open(.init(relativePath: "remote.txt"), in: root)
        try await waitUntil { state.document != nil }

        provider.connected = false
        state.edit("line 1 local\nline 2\nline 3\n", in: root)
        await state.save(in: root)
        XCTAssertEqual(state.saveStatus, .paused)
        XCTAssertTrue(state.isDirty)

        provider.diskText = "line 1\nline 2\nline 3 remote\n"
        provider.connected = true
        await state.flushOnReconnect(in: root)
        XCTAssertEqual(state.saveStatus, .saved)
        XCTAssertFalse(state.isDirty)
        XCTAssertEqual(provider.diskText, "line 1 local\nline 2\nline 3 remote\n")
    }

    func testSaveAfterLostAnswerClearsDraftWithoutSpuriousConflict() async throws {
        final class LostAnswerProvider: WorkspaceFiles {
            let isLocal = false
            var losesAnswer = false
            var diskText = "one"
            func index(in workspace: URL) async throws -> WorkspaceFileIndex { .init(paths: ["a.txt"], isLimited: false) }
            func read(_ location: WorkspaceFileLocation, in workspace: URL) async throws -> WorkspaceFileContent {
                .document(WorkspaceFileDocument(path: location.relativePath, text: diskText,
                                                sourceDigest: WorkspaceFileService.digest(Data(diskText.utf8))))
            }
            func save(path: String, text: String, expectedDigest: String, encoding: WorkspaceFileEncoding,
                      in workspace: URL) async throws -> WorkspaceFileDocument {
                let current = WorkspaceFileService.digest(Data(diskText.utf8))
                guard current == expectedDigest else { throw WorkspaceFileError.changedOnDisk }
                diskText = text
                if losesAnswer { throw WorkspaceFileError.unreached }
                return WorkspaceFileDocument(path: path, text: text, sourceDigest: WorkspaceFileService.digest(Data(text.utf8)))
            }
        }

        let root = try makeWorkspace()
        let provider = LostAnswerProvider()
        let state = WorkspaceFilesState(provider: provider, isAutoSaveEnabled: { false })
        state.open(.init(relativePath: "a.txt"), in: root)
        try await waitUntil { state.document != nil }

        state.edit("one two", in: root)
        provider.losesAnswer = true
        await state.save(in: root)
        provider.losesAnswer = false
        await state.save(in: root)

        XCTAssertNil(state.saveError)
        XCTAssertNil(state.conflict)
        XCTAssertFalse(state.isDirty)
        XCTAssertEqual(state.saveStatus, .saved)
        XCTAssertEqual(provider.diskText, "one two")
    }
}
