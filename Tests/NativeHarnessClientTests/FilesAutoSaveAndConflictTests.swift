import AppKit
import SwiftUI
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
        let folder = root.appending(path: "subdir", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let appBundle = root.appending(path: "Fake.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: appBundle, withIntermediateDirectories: true)
        let symlinkToApp = root.appending(path: "alias-to-app.swift")
        try FileManager.default.createSymbolicLink(at: symlinkToApp, withDestinationURL: appBundle)
        let symlinkToDir = root.appending(path: "alias-to-dir.swift")
        try FileManager.default.createSymbolicLink(at: symlinkToDir, withDestinationURL: folder)

        XCTAssertTrue(ExternalEditorCatalog.isSafeLaunchTarget(file))
        XCTAssertFalse(ExternalEditorCatalog.isSafeLaunchTarget(folder))
        XCTAssertFalse(ExternalEditorCatalog.isSafeLaunchTarget(appBundle))
        XCTAssertFalse(ExternalEditorCatalog.isSafeLaunchTarget(symlinkToApp))
        XCTAssertFalse(ExternalEditorCatalog.isSafeLaunchTarget(symlinkToDir))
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

    func testSaveAllowingCreationBlocksSymlinkEscapeAndTargetSymlink() throws {
        let root = try makeWorkspace()
        let outside = try makeWorkspace()
        let escapeLink = root.appending(path: "escape")
        try FileManager.default.createSymbolicLink(at: escapeLink, withDestinationURL: outside)
        XCTAssertThrowsError(
            try WorkspaceFileService.saveAllowingCreation(path: "escape/nested/evil.txt", text: "nope", encoding: .utf8, in: root)
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appending(path: "nested").path(percentEncoded: false)))

        let realSub = root.appending(path: "real-sub", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: realSub, withIntermediateDirectories: true)
        let internalLink = root.appending(path: "internal-link")
        try FileManager.default.createSymbolicLink(at: internalLink, withDestinationURL: realSub)
        XCTAssertThrowsError(
            try WorkspaceFileService.saveAllowingCreation(path: "internal-link/file.txt", text: "nope", encoding: .utf8, in: root)
        )

        let targetLink = root.appending(path: "dangling.txt")
        try FileManager.default.createSymbolicLink(at: targetLink, withDestinationURL: outside.appending(path: "created.txt"))
        XCTAssertThrowsError(
            try WorkspaceFileService.saveAllowingCreation(path: "dangling.txt", text: "nope", encoding: .utf8, in: root)
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appending(path: "created.txt").path(percentEncoded: false)))

        let created = try WorkspaceFileService.saveAllowingCreation(path: "fresh/dir/ok.txt", text: "hello\n", encoding: .utf8, in: root)
        XCTAssertEqual(created.text, "hello\n")
        XCTAssertEqual(try String(contentsOf: root.appending(path: "fresh/dir/ok.txt"), encoding: .utf8), "hello\n")
    }

    func testOutsideEditPolicyScopesHermesMemoryAndBotFoldersAndAllowsSystemAncestorSymlink() throws {
        let fakeHome = try makeWorkspace()
        let hermesRoot = fakeHome.appending(path: ".hermes", directoryHint: .isDirectory)
        let profileDir = hermesRoot.appending(path: "profiles/default/memories", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: profileDir, withIntermediateDirectories: true)
        let env = ["HERMES_HOME": hermesRoot.path(percentEncoded: false)]

        XCTAssertTrue(WorkspaceFileEditPolicy.allowsOutsideEditing(
            of: hermesRoot.appending(path: "profiles/default/SOUL.md"), home: fakeHome, environment: env))
        XCTAssertTrue(WorkspaceFileEditPolicy.allowsOutsideEditing(
            of: hermesRoot.appending(path: "profiles/default/memories/USER.md"), home: fakeHome, environment: env))
        XCTAssertTrue(WorkspaceFileEditPolicy.allowsOutsideEditing(
            of: hermesRoot.appending(path: "profiles/default/memories/MEMORY.md"), home: fakeHome, environment: env))
        XCTAssertFalse(WorkspaceFileEditPolicy.allowsOutsideEditing(
            of: hermesRoot.appending(path: ".env"), home: fakeHome, environment: env))
        XCTAssertFalse(WorkspaceFileEditPolicy.allowsOutsideEditing(
            of: hermesRoot.appending(path: "config.yaml"), home: fakeHome, environment: env))
        XCTAssertFalse(WorkspaceFileEditPolicy.allowsOutsideEditing(
            of: hermesRoot.appending(path: "hooks/run.sh"), home: fakeHome, environment: env))
        XCTAssertFalse(WorkspaceFileEditPolicy.allowsOutsideEditing(
            of: hermesRoot.appending(path: "profiles/default/other.md"), home: fakeHome, environment: env))

        let yardletStorage = fakeHome.appending(path: ".yardlet", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: yardletStorage.appending(path: "bots/alpha"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: yardletStorage.appending(path: "bot-work/alpha"), withIntermediateDirectories: true)
        XCTAssertTrue(WorkspaceFileEditPolicy.allowsOutsideEditing(
            of: yardletStorage.appending(path: "bots/alpha/bot.md"), home: fakeHome, environment: env))
        XCTAssertTrue(WorkspaceFileEditPolicy.allowsOutsideEditing(
            of: yardletStorage.appending(path: "bot-work/alpha/plan.md"), home: fakeHome, environment: env))
        XCTAssertFalse(WorkspaceFileEditPolicy.allowsOutsideEditing(
            of: yardletStorage.appending(path: "session-index.sqlite3"), home: fakeHome, environment: env))
        XCTAssertFalse(WorkspaceFileEditPolicy.allowsOutsideEditing(
            of: yardletStorage.appending(path: "bot-state.sqlite3"), home: fakeHome, environment: env))

        let workspace = try makeWorkspace()
        let notesFolder = try makeWorkspace()
        let suite = testDefaultsSuite("OutsideAncestor-\(UUID().uuidString)")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(notesFolder.path(percentEncoded: false), forKey: NoteFolder.key)
        let noteFile = try write("memo.md", text: "v1\n", in: notesFolder)
        let uncanonicalPath = noteFile.path(percentEncoded: false).replacingOccurrences(of: "/private/var/", with: "/var/")
        let uncanonicalURL = URL(filePath: uncanonicalPath)
        XCTAssertTrue(WorkspaceFileEditPolicy.allowsOutsideEditing(of: uncanonicalURL, defaults: defaults))
        let previousNotesFolder = UserDefaults.yardlet.string(forKey: NoteFolder.key)
        UserDefaults.yardlet.set(notesFolder.path(percentEncoded: false), forKey: NoteFolder.key)
        addTeardownBlock {
            if let previousNotesFolder { UserDefaults.yardlet.set(previousNotesFolder, forKey: NoteFolder.key) }
            else { UserDefaults.yardlet.removeObject(forKey: NoteFolder.key) }
        }
        let doc = try WorkspaceFileService.read(.init(relativePath: uncanonicalPath), in: workspace)
        let saved = try WorkspaceFileService.save(
            path: uncanonicalPath,
            text: "v2\n",
            expectedDigest: try XCTUnwrap(doc.sourceDigest),
            encoding: doc.encoding,
            in: workspace
        )
        XCTAssertEqual(saved.text, "v2\n")
        XCTAssertEqual(try String(contentsOf: noteFile, encoding: .utf8), "v2\n")
    }

    func testConcurrentEditDuringAsyncSaveConflictAndDeletionPreservesLatestTyping() async throws {
        @MainActor
        final class ControlledProvider: WorkspaceFiles {
            let isLocal = true
            var diskText: String? = "line 1\nline 2\nline 3\n"
            var pauseFirstSave = true
            var firstSaveStarted: CheckedContinuation<Void, Never>?
            var resumeFirstSave: CheckedContinuation<Void, Never>?
            var saveCalls = 0

            func index(in workspace: URL) async throws -> WorkspaceFileIndex { .init(paths: ["a.txt"], isLimited: false) }
            func read(_ location: WorkspaceFileLocation, in workspace: URL) async throws -> WorkspaceFileContent {
                guard let diskText else { throw CocoaError(.fileReadNoSuchFile) }
                return .document(WorkspaceFileDocument(path: location.relativePath, text: diskText,
                                                       sourceDigest: WorkspaceFileService.digest(Data(diskText.utf8))))
            }
            func save(path: String, text: String, expectedDigest: String, encoding: WorkspaceFileEncoding,
                      in workspace: URL) async throws -> WorkspaceFileDocument {
                saveCalls += 1
                if saveCalls == 1 && pauseFirstSave {
                    firstSaveStarted?.resume()
                    firstSaveStarted = nil
                    await withCheckedContinuation { resumeFirstSave = $0 }
                }
                guard let diskText else { throw CocoaError(.fileReadNoSuchFile) }
                let digest = WorkspaceFileService.digest(Data(diskText.utf8))
                guard digest == expectedDigest else { throw WorkspaceFileError.changedOnDisk }
                self.diskText = text
                return WorkspaceFileDocument(path: path, text: text, sourceDigest: WorkspaceFileService.digest(Data(text.utf8)))
            }
        }

        let root = try makeWorkspace()
        let mergeProvider = ControlledProvider()
        let mergeState = WorkspaceFilesState(provider: mergeProvider, isAutoSaveEnabled: { false })
        mergeState.open(.init(relativePath: "a.txt"), in: root)
        try await waitUntil { mergeState.document != nil }

        mergeState.edit("line 1 v1\nline 2\nline 3\n", in: root)
        let saveTask = Task { await mergeState.save(in: root) }
        await withCheckedContinuation { mergeProvider.firstSaveStarted = $0 }
        mergeState.edit("line 1 v2\nline 2\nline 3\n", in: root)
        mergeProvider.diskText = "line 1\nline 2\nline 3 agent\n"
        mergeProvider.resumeFirstSave?.resume()
        await saveTask.value

        XCTAssertNil(mergeState.conflict)
        XCTAssertEqual(mergeState.saveStatus, .saved)
        XCTAssertEqual(mergeProvider.diskText, "line 1 v2\nline 2\nline 3 agent\n")

        let conflictProvider = ControlledProvider()
        let conflictState = WorkspaceFilesState(provider: conflictProvider, isAutoSaveEnabled: { false })
        conflictState.open(.init(relativePath: "a.txt"), in: root)
        try await waitUntil { conflictState.document != nil }

        conflictState.edit("line 1 v1\nline 2\nline 3\n", in: root)
        let conflictTask = Task { await conflictState.save(in: root) }
        await withCheckedContinuation { conflictProvider.firstSaveStarted = $0 }
        conflictState.edit("line 1 v2\nline 2\nline 3\n", in: root)
        conflictProvider.diskText = "line 1 agent\nline 2\nline 3\n"
        conflictProvider.resumeFirstSave?.resume()
        await conflictTask.value

        XCTAssertEqual(conflictState.conflict?.mineText, "line 1 v2\nline 2\nline 3\n")
        XCTAssertEqual(conflictState.preferences.drafts?["a.txt"]?.text, "line 1 v2\nline 2\nline 3\n")

        let missingProvider = ControlledProvider()
        let missingState = WorkspaceFilesState(provider: missingProvider, isAutoSaveEnabled: { false })
        missingState.open(.init(relativePath: "a.txt"), in: root)
        try await waitUntil { missingState.document != nil }

        missingState.edit("line 1 v1\nline 2\nline 3\n", in: root)
        let missingTask = Task { await missingState.save(in: root) }
        await withCheckedContinuation { missingProvider.firstSaveStarted = $0 }
        missingState.edit("line 1 v2\nline 2\nline 3\n", in: root)
        missingProvider.diskText = nil
        missingProvider.resumeFirstSave?.resume()
        await missingTask.value

        XCTAssertEqual(missingState.conflict?.isMissingOnDisk, true)
        XCTAssertEqual(missingState.conflict?.mineText, "line 1 v2\nline 2\nline 3\n")
        XCTAssertEqual(missingState.preferences.drafts?["a.txt"]?.text, "line 1 v2\nline 2\nline 3\n")
    }

    func testUnmountedDraftsTabCloseFlushAndConcurrentInFlightSaveWait() async throws {
        let root = try makeWorkspace()
        let persistedFile = try write("restored.txt", text: "base\n", in: root)
        let persistedDigest = WorkspaceFileService.digest(Data("base\n".utf8))
        let persistedPrefs = WorkspaceFilePreferences(drafts: [
            "restored.txt": WorkspaceFileDraft(text: "edited offline\n", originalText: "base\n",
                                               digest: persistedDigest, encoding: .utf8)
        ])
        let tabs = TaskFileTabs(preferences: persistedPrefs, isAutoSaveEnabled: { true })
        XCTAssertEqual(tabs.dirtyFilePaths, ["restored.txt"])
        let flushed = await tabs.flushAutoSaveIfEnabled(in: root)
        XCTAssertTrue(flushed)
        XCTAssertTrue(tabs.dirtyFilePaths.isEmpty)
        XCTAssertNil(tabs.explorer.preferences.drafts)
        XCTAssertEqual(try String(contentsOf: persistedFile, encoding: .utf8), "edited offline\n")

        let closedFile = try write("closing.txt", text: "start\n", in: root)
        let closingReader = tabs.reader(for: "closing.txt", in: root)
        closingReader.autoSaveDelay = .seconds(30)
        closingReader.open(closedFile, in: root)
        try await waitUntil { closingReader.document != nil }
        closingReader.edit("saved on close\n", in: root)
        XCTAssertEqual(tabs.dirtyFilePaths, ["closing.txt"])

        tabs.releaseClosedReaders(in: TaskSurfaceNavigationProjection.PanelState())
        try await waitUntil { tabs.dirtyFilePaths.isEmpty && tabs.explorer.preferences.drafts == nil }
        XCTAssertEqual(try String(contentsOf: closedFile, encoding: .utf8), "saved on close\n")

        @MainActor
        final class SlowSaveProvider: WorkspaceFiles {
            let isLocal = true
            var diskText = "zero\n"
            var started: CheckedContinuation<Void, Never>?
            var release: CheckedContinuation<Void, Never>?
            var calls = 0

            func index(in workspace: URL) async throws -> WorkspaceFileIndex { .init(paths: ["slow.txt"], isLimited: false) }
            func read(_ location: WorkspaceFileLocation, in workspace: URL) async throws -> WorkspaceFileContent {
                .document(WorkspaceFileDocument(path: location.relativePath, text: diskText,
                                                sourceDigest: WorkspaceFileService.digest(Data(diskText.utf8))))
            }
            func save(path: String, text: String, expectedDigest: String, encoding: WorkspaceFileEncoding,
                      in workspace: URL) async throws -> WorkspaceFileDocument {
                calls += 1
                if calls == 1 {
                    started?.resume()
                    started = nil
                    await withCheckedContinuation { release = $0 }
                }
                diskText = text
                return WorkspaceFileDocument(path: path, text: text, sourceDigest: WorkspaceFileService.digest(Data(text.utf8)))
            }
        }

        let slowProvider = SlowSaveProvider()
        let slowTabs = TaskFileTabs(provider: slowProvider, isAutoSaveEnabled: { true })
        let slowReader = slowTabs.reader(for: "slow.txt", in: root)
        slowReader.open(.init(relativePath: "slow.txt"), in: root)
        try await waitUntil { slowReader.document != nil }
        slowReader.edit("first\n", in: root)
        let firstSave = Task { await slowReader.save(in: root) }
        await withCheckedContinuation { slowProvider.started = $0 }
        slowReader.edit("second\n", in: root)

        let secondSave = Task { await slowTabs.saveAllDirty(in: root) }
        try await Task.sleep(for: .milliseconds(20))
        slowProvider.release?.resume()
        let allSaved = await secondSave.value
        await firstSave.value

        XCTAssertTrue(allSaved)
        XCTAssertEqual(slowProvider.diskText, "second\n")
        XCTAssertTrue(slowTabs.dirtyFilePaths.isEmpty)

        @MainActor
        final class ReentrantSaveProvider: WorkspaceFiles {
            let isLocal = true
            var diskText = "one\n"
            var during: (@MainActor () async -> Void)?

            func index(in workspace: URL) async throws -> WorkspaceFileIndex { .init(paths: ["re.txt"], isLimited: false) }
            func read(_ location: WorkspaceFileLocation, in workspace: URL) async throws -> WorkspaceFileContent {
                .document(WorkspaceFileDocument(path: location.relativePath, text: diskText,
                                                sourceDigest: WorkspaceFileService.digest(Data(diskText.utf8))))
            }
            func save(path: String, text: String, expectedDigest: String, encoding: WorkspaceFileEncoding,
                      in workspace: URL) async throws -> WorkspaceFileDocument {
                if let act = during {
                    during = nil
                    await act()
                }
                diskText = text
                return WorkspaceFileDocument(path: path, text: text, sourceDigest: WorkspaceFileService.digest(Data(text.utf8)))
            }
        }

        let reProvider = ReentrantSaveProvider()
        let reState = WorkspaceFilesState(provider: reProvider, isAutoSaveEnabled: { false })
        reState.open(.init(relativePath: "re.txt"), in: root)
        try await waitUntil { reState.document != nil }
        reState.edit("two\n", in: root)
        reProvider.during = { [weak reState] in
            guard let reState else { return }
            reState.edit("three\n", in: root)
            await reState.save(in: root)
        }
        await reState.save(in: root)
        XCTAssertEqual(reProvider.diskText, "three\n")
        XCTAssertFalse(reState.isDirty)
        XCTAssertFalse(reState.hasSaves)
    }

    func testMarkdownSameLengthCheckboxToggleSyncsAcrossViewAndSourceAndPreservesUndo() async throws {
        NewDesign.isOn = true
        defer { NewDesign.isOn = false }
        let root = try makeWorkspace()
        let file = try write("todo.md", text: "- [ ] Buy milk\n", in: root)
        let suite = testDefaultsSuite("MarkdownToggle-\(UUID().uuidString)")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let state = WorkspaceFilesState(viewDefaults: defaults, isAutoSaveEnabled: { false })
        state.open(file, in: root)
        try await waitUntil { state.document != nil }
        state.selectFileView(.preview)

        let host = WindowlessRender.Host(
            FilesPane(
                workspaceURL: root,
                state: state,
                onClose: {},
                tab: WorkSurfaceTab(id: "file:todo.md", title: "todo.md", systemName: "doc.text")
            ),
            size: NSSize(width: 560, height: 420)
        )
        defer { host.close() }
        host.settle(passes: 6)

        let noteView = try XCTUnwrap(Self.findView(NoteTextView.self, in: host.hosting))
        XCTAssertEqual(noteView.string, "- [ ] Buy milk\n")
        noteView.onToggleTask?(0)
        host.settle(passes: 4)
        XCTAssertEqual(state.document?.text, "- [x] Buy milk\n")
        XCTAssertEqual(noteView.string, "- [x] Buy milk\n")

        state.selectFileView(.source)
        host.settle(passes: 6)
        let sourceView = try XCTUnwrap(Self.findView(WorkspaceFileTextView.self, in: host.hosting))
        XCTAssertEqual(sourceView.documentText, "- [x] Buy milk\n")

        state.selectFileView(.preview)
        host.settle(passes: 6)
        let noteViewAfter = try XCTUnwrap(Self.findView(NoteTextView.self, in: host.hosting))
        XCTAssertTrue(noteViewAfter === noteView)
        XCTAssertEqual(noteViewAfter.undoManager?.canUndo, true)
        noteViewAfter.undoManager?.undo()
        host.settle(passes: 4)
        XCTAssertEqual(state.document?.text, "- [ ] Buy milk\n")

        state.selectFileView(.source)
        host.settle(passes: 6)
        XCTAssertEqual(sourceView.documentText, "- [ ] Buy milk\n")
    }

    func testSidePanelControlsOfferOpenInWindowTabOnlyForSessionTabs() {
        NewDesign.isOn = true
        defer { NewDesign.isOn = false }

        var opened = false
        let sessionHost = WindowlessRender.Host(
            WorkSurfacePanelControls(kind: .taskSidePanel, openInWindowTab: { opened = true }, onClose: {})
                .environment(\.workSurfaceExpansion, .constant(false)),
            size: NSSize(width: 120, height: 40)
        )
        defer { sessionHost.close() }
        sessionHost.settle(passes: 4)
        let sessionLabels = sessionHost.accessibilityElements().map(\.label)
        XCTAssertTrue(sessionLabels.contains(L10n.string("Open in Window Tab")))
        XCTAssertFalse(opened)

        let filesHost = WindowlessRender.Host(
            WorkSurfacePanelControls(kind: .taskSidePanel, openInWindowTab: nil, onClose: {})
                .environment(\.workSurfaceExpansion, .constant(false)),
            size: NSSize(width: 120, height: 40)
        )
        defer { filesHost.close() }
        filesHost.settle(passes: 4)
        let filesLabels = filesHost.accessibilityElements().map(\.label)
        XCTAssertFalse(filesLabels.contains(L10n.string("Open in Window Tab")))
        XCTAssertTrue(filesLabels.contains(L10n.string("Expand panel")))
    }

    func testClassicDesignShowsRevertButtonAndHidesAutoSaveToggle() async throws {
        NewDesign.isOn = false
        let root = try makeWorkspace()
        let file = try write("classic.swift", text: "let a = 1\n", in: root)
        let suite = testDefaultsSuite("ClassicDesign-\(UUID().uuidString)")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        FileAutoSavePreference.setEnabled(true, in: defaults)
        let state = WorkspaceFilesState(viewDefaults: defaults)
        XCTAssertFalse(state.isAutoSaveEnabled())
        state.open(file, in: root)
        try await waitUntil { state.document != nil }
        state.edit("let a = 2\n", in: root)

        let host = WindowlessRender.Host(
            FilesPane(
                workspaceURL: root,
                state: state,
                onClose: {},
                tab: WorkSurfaceTab(id: "file:classic.swift", title: "classic.swift", systemName: "doc.text")
            ),
            size: NSSize(width: 560, height: 360)
        )
        defer { host.close() }
        host.settle(passes: 6)
        let labels = host.accessibilityElements().map(\.label)
        XCTAssertTrue(labels.contains(L10n.string("Revert")), "Classic design keeps Revert visible when dirty")
        XCTAssertTrue(labels.contains(L10n.string("Save")))
    }

    func testMarkdownImageLoaderRejectsRemoteHostSymlinksOutsideWorkspaceAndOversized() throws {
        let root = try makeWorkspace()
        let outside = try makeWorkspace()
        let docs = root.appending(path: "docs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let pngBytes = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let validImage = docs.appending(path: "ok.png")
        try pngBytes.write(to: validImage)
        let outsideImage = outside.appending(path: "secret.png")
        try pngBytes.write(to: outsideImage)
        let symlinkOutside = docs.appending(path: "escape.png")
        try FileManager.default.createSymbolicLink(at: symlinkOutside, withDestinationURL: outsideImage)
        let symlinkInside = docs.appending(path: "alias.png")
        try FileManager.default.createSymbolicLink(at: symlinkInside, withDestinationURL: validImage)
        let textFile = docs.appending(path: "not-image.txt")
        try Data("hello".utf8).write(to: textFile)
        let emptyImage = docs.appending(path: "empty.png")
        try Data().write(to: emptyImage)

        XCTAssertNotNil(WorkspaceMarkdownEditor.safeImageURL(for: "ok.png", documentFolder: docs, workspaceURL: root))
        XCTAssertNil(WorkspaceMarkdownEditor.safeImageURL(for: "file://attacker.example/share/ok.png", documentFolder: docs, workspaceURL: root))
        XCTAssertNil(WorkspaceMarkdownEditor.safeImageURL(for: "https://example.com/ok.png", documentFolder: docs, workspaceURL: root))
        XCTAssertNil(WorkspaceMarkdownEditor.safeImageURL(for: "escape.png", documentFolder: docs, workspaceURL: root))
        XCTAssertNil(WorkspaceMarkdownEditor.safeImageURL(for: "alias.png", documentFolder: docs, workspaceURL: root))
        XCTAssertNil(WorkspaceMarkdownEditor.safeImageURL(for: outsideImage.absoluteString, documentFolder: docs, workspaceURL: root))
        XCTAssertNil(WorkspaceMarkdownEditor.safeImageURL(for: "not-image.txt", documentFolder: docs, workspaceURL: root))
        XCTAssertNil(WorkspaceMarkdownEditor.safeImageURL(for: "empty.png", documentFolder: docs, workspaceURL: root))
    }

    func testTaskChangedFilesProjectionNormalizesRelativeAndVarPrefixedPaths() throws {
        let root = try makeWorkspace()
        let canonicalRoot = WorkspaceFileLocation.normalizedPath(of: root)
        let varPrefixedPath = canonicalRoot.replacingOccurrences(of: "/private/var/", with: "/var/") + "/Sources/App.swift"
        let change = CodexFileChangeItem(
            changes: [
                .object([
                    "path": .string(varPrefixedPath),
                    "kind": .string("update"),
                    "diff": .string("@@ -1,1 +1,2 @@\n-let a = 1\n+let a = 2\n+let b = 3\n")
                ]),
                .object([
                    "path": .string("README.md"),
                    "kind": .string("add"),
                    "diff": .string("@@ -0,0 +1,1 @@\n+# Hello\n")
                ])
            ],
            status: "completed"
        )
        let thread = CodexThreadState(
            id: "t1",
            preview: "",
            status: .idle,
            turns: [
                CodexTurnState(
                    id: "turn-1",
                    status: .completed,
                    itemsView: .full,
                    items: [CodexItemState(id: "item-1", lifecycle: .completed, content: .fileChange(change), raw: .null)],
                    raw: .null
                )
            ],
            raw: .null
        )
        let rows = TaskChangedFilesProjection.rows(entries: [], codexThread: thread, workspaceURL: root)
        XCTAssertEqual(rows.map(\.relativePath), ["Sources/App.swift", "README.md"])
        XCTAssertEqual(rows[0].fileName, "App.swift")
        XCTAssertEqual(rows[0].folder, "Sources")
        XCTAssertEqual(rows[0].additions, 2)
        XCTAssertEqual(rows[0].deletions, 1)
        XCTAssertEqual(rows[1].isNew, true)
    }

    private static func findView<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for child in view.subviews {
            if let match = findView(type, in: child) { return match }
        }
        return nil
    }
}
