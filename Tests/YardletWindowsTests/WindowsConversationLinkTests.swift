import Foundation
import XCTest
@testable import NativeHarnessClient
import WinSDK
@testable import YardletRemote

@MainActor
final class WindowsConversationLinkTests: XCTestCase {
    private var workspace = URL(filePath: "/")

    override func setUp() async throws {
        workspace = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "links-\(Foundation.UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace.appending(path: "Sources"), withIntermediateDirectories: true)
        try Data("one\ntwo\nthree\n".utf8).write(to: workspace.appending(path: "Sources/a.swift"))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: workspace)
    }

    private func links(_ markdown: String) -> [URL] {
        TranscriptInlineContent(line: markdown).resolved(relativeTo: workspace).runs.compactMap(\.link)
    }

    private func location(_ markdown: String) throws -> WorkspaceFileLocation {
        try WorkspaceFileLocation.opening(XCTUnwrap(links(markdown).first, markdown), in: workspace)
    }

    func testOnlyAParagraphWithoutStylesOrLinksIsLaidOutAsPlainText() {
        func plain(_ markdown: String) -> String? {
            MarkdownView.plainText(ConversationLinks().words(TranscriptInlineContent(line: markdown)), links: ConversationLinks())
        }
        XCTAssertEqual(plain("그래서 먼저 확인합니다."), "그래서 먼저 확인합니다.")
        for styled in ["그래서 **먼저** 확인합니다.", "**모두 굵게**", "`code`", "[page](https://example.com)", "~~gone~~", ""] {
            XCTAssertNil(plain(styled), styled)
        }
    }

    func testAMailLinkOpensWithWordsInItsSubjectAndLinesInItsBody() throws {
        for address in ["mailto:dana@example.com", "mailto:dana@example.com?subject=Two%20words",
                        "mailto:dana@example.com?Subject=Two%20words&body=One%0D%0ATwo%20three",
                        "mailto:?subject=%EC%95%88%EB%85%95%20Dana"] {
            let url = try XCTUnwrap(URL(string: address), address)
            XCTAssertEqual(ConversationLinkPolicy.externalURL(url), url, address)
        }
        for address in ["mailto:", "mailto:?", "mailto:a%0Ab@example.com", "mailto:a%20b@example.com?subject=a",
                        "mailto:dana@example.com?subject=a%0D%0ABcc:other@example.com", "mailto:dana@example.com?cc=a%0Ab",
                        "mailto:dana@example.com?sub%0Aject=a", "mailto:dana@example.com?body=a%00b",
                        "mailto:dana@example.com?subject=a%E2%80%A8b", "mailto:dana@example.com?subject=%22a%22"] {
            let url = try XCTUnwrap(URL(string: address), address)
            XCTAssertNil(ConversationLinkPolicy.externalURL(url), address)
        }
    }

    func testAFileNamedInAnAnswerIsALink() throws {
        let drive = PathRules.current.nativePath(of: workspace).replacingOccurrences(of: "\\", with: "/")
        for written in ["`Sources/a.swift:2`", "`Sources\\a.swift:2`", "`\(drive)/Sources/a.swift:2`", "[a](Sources/a.swift#L2)",
                        "[a](\(drive)/Sources/a.swift#L2)", "[a](\(drive)/Sources/a.swift:2)", "[a](/\(drive)/Sources/a.swift#L2)"] {
            let place = try location(written)
            XCTAssertEqual(place.relativePath, "Sources/a.swift", written)
            XCTAssertEqual(place.line, 2, written)
        }
        XCTAssertEqual(links("`Sources`").count, 0)
        XCTAssertEqual(links("`Sources/`").count, 1)
        XCTAssertEqual(links("`Sources/missing.swift` and `word`"), [])
    }

    func testAFileWithItsLineIsALinkHoweverItIsWritten() throws {
        for name in ["README.md", "a.swift", "읽어 보기.md", "my_notes.txt"] {
            try Data("one\ntwo\nthree\n".utf8).write(to: workspace.appending(path: name))
        }
        let whole = PathRules.current.nativePath(of: workspace).replacingOccurrences(of: "\\", with: "/")
        let bash = "/" + whole.prefix(1).lowercased() + whole.dropFirst(2)
        for (written, name) in [
            ("[a](a.swift:2)", "a.swift"), ("[a](README.md:2)", "README.md"), ("[a](./README.md:2)", "README.md"),
            ("[a](<읽어 보기.md:2>)", "읽어 보기.md"), ("[a](my_notes.txt:2)", "my_notes.txt"),
            ("[a](file:///\(whole)/a.swift:2)", "a.swift"), ("`\(bash)/a.swift:2`", "a.swift"), ("[a](\(bash)/a.swift:2)", "a.swift"),
            ("[a](\(bash)/a.swift#L2)", "a.swift"), ("[a](file://\(bash)/a.swift:2)", "a.swift")
        ] {
            let place = try location(written)
            XCTAssertEqual(place.relativePath, name, written)
            XCTAssertEqual(place.line, 2, written)
        }
        XCTAssertEqual(try location("[a](a.swift:2:7)").column, 7)
        XCTAssertEqual(links("`\(bash)/gone.swift:2`"), [])
        let link = try XCTUnwrap(links("[a](\(bash)/a.swift:2)").first)
        XCTAssertEqual(ConversationLinkMenu.copiedPath(link), workspace.appending(path: "a.swift").nativePath)
    }

    func testAnAddressIsNotAFileWithALine() {
        for address in ["mailto:x", "tel:5", "localhost:3000", "C:12", "a:b", "example.com:8080"] {
            XCTAssertNil(TranscriptFileReference.named(URL(string: address)!, in: workspace), address)
        }
        for address in ["http://localhost:3000", "https://example.test:8080/a.swift:2", "mailto:a@example.test"] {
            XCTAssertEqual(links("[a](\(address))").map(\.absoluteString), [address])
        }
    }

    func testAProgramWithALineBehindItStillRuns() {
        for name in ["tool.exe:12", "tool.cmd:12:3", "tool.py:1"] {
            let file = workspace.appending(path: name)
            XCTAssertTrue(WindowsFileExplorer.runs(TranscriptFileReference.placed(file, in: workspace)), name)
        }
        XCTAssertFalse(WindowsFileExplorer.runs(TranscriptFileReference.placed(workspace.appending(path: "a.txt:12"), in: workspace)))
    }

    func testAPathOfAPairedComputerKeepsItsForm() throws {
        let link = try XCTUnwrap(URL(string: "/c/work/a.swift:2"))
        let place = try XCTUnwrap(RemoteFileReference.location(link))
        XCTAssertEqual(place.relativePath, "/c/work/a.swift")
        XCTAssertEqual(place.line, 2)
        XCTAssertEqual(ConversationLinks(workspace: workspace, openFile: { _ in }, filesAreOnHost: true).target(link), link)
    }

    func testAMissingFileBelongsToItsFolderHoweverTheFolderIsNamed() throws {
        var buffer = [WCHAR](repeating: 0, count: 1_024)
        let count = workspace.nativePath.withCString(encodedAs: UTF16.self) { GetShortPathNameW($0, &buffer, 1_024) }
        let name = String(decoding: buffer.prefix(Int(min(count, 1_024))), as: UTF16.self)
        guard name.contains("~") else { throw XCTSkip("This drive keeps no short names.") }
        let short = URL(filePath: name, directoryHint: .isDirectory)
        for (folder, other) in [(short, short), (short, workspace), (workspace, short)] {
            for path in ["Sources/a.swift", "Sources/gone.swift", "Gone/deeper/b.swift"] {
                let place = try WorkspaceFileLocation.opening(folder.appending(path: path), in: other)
                XCTAssertEqual(place.relativePath, path)
            }
            let beside = folder.deletingLastPathComponent().appending(path: "gone.swift")
            XCTAssertTrue(try WorkspaceFileLocation.opening(beside, in: other).isOutsideWorkspace)
        }
    }

    func testAMissingFileWhoseFolderIsMissingTooKeepsItsPath() throws {
        let drive = try XCTUnwrap(DiskLook.root(of: workspace.nativePath))
        let gone = "\(drive)\\yardlet-gone-\(Foundation.UUID())"
        for path in [gone + "\\deeper\\a.txt", gone + "\\a.txt", gone + ".txt"] {
            let place = try WorkspaceFileLocation.opening(URL(filePath: path), in: workspace)
            XCTAssertEqual(place.relativePath, path)
        }
    }

    func testAFileOnAnotherComputerOrADeviceIsNotLookedAt() {
        for written in ["`\\\\server\\share\\a.txt`", "`//server/share/a.txt`", "`\\\\.\\pipe\\a.b`", "`Sources/NUL.txt`", "`CON.`"] {
            XCTAssertEqual(links(written), [], written)
        }
        for path in ["//server/share/a.txt", "\\\\server\\share\\a.txt", "C:/work/NUL", "C:/work/com1.txt"] {
            XCTAssertFalse(WorkspaceFileLocation.names(aFileHere: path, from: workspace), path)
        }
        XCTAssertTrue(WorkspaceFileLocation.names(aFileHere: "//server/share/work/a.txt",
                                                  from: URL(filePath: "//server/share/work", directoryHint: .isDirectory)))
        for path in ["//server/share/a.txt", "\\\\server\\share", "\\\\?\\UNC\\server\\share", "\\??\\UNC\\server\\share"] {
            XCTAssertTrue(PathRules.current.isNetworkOrDevice(path), path)
        }
        for path in ["/", "/work/a.txt", "C:\\work", "a\\\\b", ""] {
            XCTAssertFalse(PathRules.current.isNetworkOrDevice(path), path)
        }
        XCTAssertThrowsError(try WorkspaceFileLocation.opening(URL(string: "file:////server/share/a.txt")!, in: workspace))
        XCTAssertThrowsError(try WorkspaceFileLocation.opening(URL(string: "file://server/share/a.txt")!, in: workspace))
    }

    func testAFileOnAnotherComputerIsNeitherOpenedNorShown() throws {
        func menu(_ url: URL, in workspace: URL) -> [[ConversationLinkMenu.Item]] {
            ConversationLinkMenu.items(for: url, opensLocalFiles: true, places: ConversationLinkPlaces(), workspace: workspace,
                                       runs: { _ in false })
        }
        for written in ["file:////server/share/a.txt", "file://server/share/a.txt", "file:////%3F/UNC/server/share/a.txt",
                        "file:///%3F%3F/UNC/server/share/a.txt", "//server/share/a.txt"] {
            XCTAssertEqual(menu(try XCTUnwrap(URL(string: written)), in: workspace), [[.copyPath]], written)
        }
        XCTAssertEqual(menu(URL(filePath: "\\\\server\\share\\a.txt"), in: workspace), [[.copyPath]])
        let whole: [[ConversationLinkMenu.Item]] = [[.open, .openInItsApp, .revealInFinder], [.copyPath]]
        XCTAssertEqual(menu(workspace.appending(path: "Sources/a.swift"), in: workspace), whole)
        let share = URL(filePath: "//server/share/work", directoryHint: .isDirectory)
        XCTAssertEqual(menu(share.appending(path: "a.swift"), in: share), whole)
    }

    func testAnOutputOnAnotherComputerIsNotListed() {
        func outputs(_ path: String, in workspace: URL) -> [URL] {
            let file = SessionRailContent.Output(url: URL(filePath: path), writtenAt: nil)
            return SessionRailContent.outputs(entries: [], codexChanges: [], generatedFiles: [file], workspaceURL: workspace)
                .map(\.url)
        }
        let share = URL(filePath: "//server/share/work", directoryHint: .isDirectory)
        XCTAssertEqual(outputs("\\\\server\\share\\a.pdf", in: workspace), [])
        XCTAssertEqual(outputs("C:\\work\\a.pdf", in: workspace).count, 1)
        XCTAssertEqual(outputs("//server/share/work/a.pdf", in: share).count, 1)
    }

    func testAnAgentsPageOnAnotherComputerIsAskedFor() throws {
        for (address, path) in [
            "file://server/share/a.html": "//server/share/a.html", "file:////server/share/a.html": "//server/share/a.html",
            "file:\\\\server\\share\\a.html": "//server/share/a.html",
            "file:///%5C%5Cserver/share/a.html": "/\\\\server/share/a.html"
        ] {
            let found = try XCTUnwrap(BrowserAgentWorkspaceFile.realPath(ofFileAddress: address, lookingIn: [workspace]), address)
            XCTAssertEqual(found, path, address)
            XCTAssertFalse(BrowserAgentWorkspaceFile.isInside(found, roots: [workspace]), address)
        }
        let file = workspace.appending(path: "Sources/a.swift")
        for address in [file.absoluteString, file.absoluteString.replacingOccurrences(of: "file:///", with: "file://"),
                        file.absoluteString.replacingOccurrences(of: "file:///", with: "file://localhost/")] {
            let found = try XCTUnwrap(BrowserAgentWorkspaceFile.realPath(ofFileAddress: address, lookingIn: [workspace]), address)
            XCTAssertTrue(BrowserAgentWorkspaceFile.isInside(found, roots: [workspace]), address)
        }
        XCTAssertThrowsError(try BrowserAgentWorkspaceFile.resolve("\\\\server\\share\\a.txt", roots: [workspace], mode: .open))
        XCTAssertThrowsError(try GmailAttachmentFiles.resolve("\\\\server\\share\\a.txt", roots: [workspace]))
        XCTAssertEqual(GmailAttachmentFiles.describe(["\\\\server\\share\\a.txt"]).map(\.size), [nil])
    }

    func testAFileThatRunsIsNotOpenedInItsApp() {
        for name in ["a.exe", "a.bat", "a.cmd", "a.vbs", "a.msi", "a.py", "a.pyw", "a.sh", "a.jar", "a.docm", "a.xll", "a.application",
                     "a.diagcab", "a.exe.", "a.exe ", "a.txt.", "a.unknown", "a"] {
            XCTAssertTrue(WindowsFileExplorer.runs(workspace.appending(path: name)), name)
        }
        for name in ["a.swift", "a.txt", "a.PNG", "a.pdf", "a.docx", "a.json", "a.mp4"] {
            XCTAssertFalse(WindowsFileExplorer.runs(workspace.appending(path: name)), name)
        }
        XCTAssertFalse(WindowsFileExplorer.runs(workspace), "A folder is shown, whatever its name")
        XCTAssertTrue(PathRules.windows.isAbsolute(WindowsFileExplorer.program), WindowsFileExplorer.program)
        XCTAssertTrue(FileManager.default.fileExists(atPath: WindowsFileExplorer.program), WindowsFileExplorer.program)
    }

    func testAFileWithoutAnAppGetsAChoiceUnlessItRuns() {
        for runs in [false, true] {
            XCTAssertEqual(WindowsFileExplorer.answer(to: DWORD(ERROR_SUCCESS), runs: runs), .opened)
            XCTAssertEqual(WindowsFileExplorer.answer(to: DWORD(ERROR_CANCELLED), runs: runs), .opened)
            XCTAssertEqual(WindowsFileExplorer.answer(to: DWORD(ERROR_FILE_NOT_FOUND), runs: runs), .refused)
            XCTAssertEqual(WindowsFileExplorer.answer(to: DWORD(ERROR_ACCESS_DENIED), runs: runs), .refused)
        }
        XCTAssertEqual(WindowsFileExplorer.answer(to: DWORD(ERROR_NO_ASSOCIATION), runs: false), .needsProgram)
        XCTAssertEqual(WindowsFileExplorer.answer(to: DWORD(ERROR_NO_ASSOCIATION), runs: true), .refused)
    }

    func testAQuoteMarkInALinkNeverReachesExplorer() throws {
        XCTAssertEqual(WindowsFileExplorer.selection(of: URL(filePath: "C:/work/a b.txt")), #"/select,"C:\work\a b.txt""#)
        for address in ["file:///C:/work/a%22%20/root,C:/b.txt", "file:///C:/work/a%22%CC%81.txt"] {
            XCTAssertNil(WindowsFileExplorer.selection(of: try XCTUnwrap(URL(string: address))), address)
        }
    }

    func testAFileThatIsGoneShowsItsFolder() {
        let file = URL(filePath: "C:/work/out/a b.txt", directoryHint: .notDirectory)
        let folder = URL(filePath: "C:/work/out", directoryHint: .isDirectory)
        XCTAssertEqual(WindowsFileExplorer.place(toReveal: file) { _ in true }, .item)
        XCTAssertEqual(WindowsFileExplorer.place(toReveal: file) { $0.nativePath == folder.nativePath }, .folder(folder))
        XCTAssertEqual(WindowsFileExplorer.place(toReveal: file) { _ in false }, .nothing)
        for path in ["//server/share/a.txt", "//wsl.localhost/Ubuntu/home/a.txt"] {
            let shared = URL(filePath: path, directoryHint: .notDirectory)
            XCTAssertEqual(WindowsFileExplorer.place(toReveal: shared) { _ in
                XCTFail("\(path) was asked for")
                return false
            }, .item)
        }
    }

    func testAFileThatCannotBeOpenedSaysWhetherItIsGone() {
        let file = URL(filePath: "C:/work/out/a b.txt", directoryHint: .notDirectory)
        XCTAssertEqual(WindowsFileExplorer.refusal(toOpen: file) { _ in true }, .notOpened)
        XCTAssertEqual(WindowsFileExplorer.refusal(toOpen: file) { _ in false }, .gone)
        for refusal in [WindowsFileExplorer.Refusal.gone, .notShown, .notOpened] {
            XCTAssertTrue(refusal.words("a b.txt").contains("a b.txt"))
        }
    }

    @MainActor
    func testARefusalIsToldInTheWindowItCameFrom() {
        let refusals = LocalRefusals()
        XCTAssertNil(refusals.words(in: 1))
        refusals.tell("Gone", in: 1)
        XCTAssertEqual(refusals.words(in: 1), "Gone")
        XCTAssertNil(refusals.words(in: 2))
        XCTAssertNil(refusals.words(in: nil), "A window that isn't open yet shows no other window's words")
        refusals.tell("Copied nothing", in: nil)
        XCTAssertEqual(refusals.words(in: 2), "Copied nothing")
        refusals.clear()
        XCTAssertNil(refusals.words(in: 1))
    }

    func testOnlyASuccessOfTheSameKindTakesARefusalAway() {
        let refusals = LocalRefusals()
        refusals.tell("Not stopped", about: .stopping, in: 1)
        refusals.clear(.copying)
        refusals.clear(.opening)
        XCTAssertEqual(refusals.words(in: 1), "Not stopped")
        XCTAssertEqual(refusals.words(about: .stopping), "Not stopped")
        XCTAssertNil(refusals.words(about: .copying))
        refusals.clear(.stopping)
        XCTAssertNil(refusals.words(in: 1))
        refusals.tell("Not copied", about: .copying, in: 1)
        refusals.tell("Gone", about: .opening, in: 1)
        refusals.clear(.copying)
        XCTAssertEqual(refusals.words(in: 1), "Gone")
    }

    func testTheNewerOfTwoRefusalsIsShown() {
        let here = LocalRefusals(), host = HostRefusals()
        XCTAssertNil(here.newest(beside: host, in: 1))
        here.tell("Gone", in: 1)
        XCTAssertEqual(here.newest(beside: host, in: 1), "Gone")
        host.tell(RemoteError(.notFound, "No such task"), host: "Studio") { true }
        XCTAssertEqual(here.newest(beside: host, in: 1), host.notice)
        XCTAssertNotNil(host.notice)
        here.tell("Gone again", in: 1)
        XCTAssertEqual(here.newest(beside: host, in: 1), "Gone again")
        XCTAssertEqual(here.newest(beside: host, in: 2), host.notice)
        here.clear()
        XCTAssertEqual(here.newest(beside: host, in: 1), host.notice)
    }

    func testOpeningANameNeverMeansTheProgramBesideIt() throws {
        func opened(_ name: String) -> String? {
            guard let item = WindowsFileExplorer.item(at: workspace.appending(path: name)) else { return nil }
            defer { ILFree(item) }
            var path = [WCHAR](repeating: 0, count: Int(MAX_PATH))
            guard SHGetPathFromIDListW(item, &path) else { return nil }
            return URL(filePath: String(decoding: path.prefix { $0 != 0 }, as: UTF16.self)).lastPathComponent
        }
        try FileManager.default.createDirectory(at: workspace.appending(path: "tool"), withIntermediateDirectories: true)
        for name in ["tool.exe", "notes", "notes.cmd", "gone.exe"] { try Data().write(to: workspace.appending(path: name)) }
        XCTAssertEqual(opened("tool"), "tool")
        XCTAssertEqual(opened("notes"), "notes")
        XCTAssertNil(opened("gone"))
    }

    func testAChangedFileOpensAtItsFirstChangedLine() throws {
        let diff = HarnessActivityDiff(path: "Sources/a.swift", unified: "@@ -1,3 +1,3 @@\n one\n-two\n+2\n three\n")
        let row = ConversationFileChangeProjection.row(for: diff, phase: .completed, workspaceURL: workspace)
        let place = try WorkspaceFileLocation.opening(XCTUnwrap(row.location()), in: workspace)
        XCTAssertEqual(place.relativePath, "Sources/a.swift")
        XCTAssertEqual(place.line, 2)
        XCTAssertNotNil(ConversationLinks(openFile: { _ in }).target(try XCTUnwrap(row.location())))
        XCTAssertNil(ConversationFileChangeProjection.row(for: diff, phase: .completed, workspaceURL: nil).location())
    }

    @MainActor
    func testACodexReviewCommentOpensItsFileAtTheLine() throws {
        func comment(_ file: String, end: String) throws -> CodexReviewComment {
            try XCTUnwrap(CodexReviewComment(attributes: ["title": "[P1] Check the end", "body": "It can be empty.",
                                                          "file": file, "start": "12", "end": end]))
        }
        let local = ConversationLinks(workspace: workspace, openFile: { _ in })
        let written = try comment("Sources/a.swift", end: "14")
        XCTAssertEqual([written.priority, written.title], ["P1", "Check the end"])
        let link = try XCTUnwrap(CodexAnswerCards.link(to: written, links: local).flatMap(local.target))
        let place = try WorkspaceFileLocation.opening(link, in: workspace)
        XCTAssertEqual([place.relativePath, place.line.map(String.init)], ["Sources/a.swift", "12"])
        let whole = workspace.appending(path: "Sources/b c.swift").nativePath
        let absolute = try XCTUnwrap(CodexAnswerCards.link(to: comment(whole, end: "12"), links: local).flatMap(local.target))
        XCTAssertEqual(try WorkspaceFileLocation.opening(absolute, in: workspace).relativePath, "Sources/b c.swift")

        let host = ConversationLinks(openFile: { _ in }, filesAreOnHost: true)
        for file in ["Sources/b c.swift", "/Users/dana/work/b c.swift", "C:\\work\\b c.swift"] {
            let link = try XCTUnwrap(CodexAnswerCards.link(to: comment(file, end: "12"), links: host), file)
            let target = try XCTUnwrap(RemoteFileReference.location(link), file)
            XCTAssertEqual([target.relativePath, target.line.map(String.init)],
                           [file.replacingOccurrences(of: "\\", with: "/"), "12"])
        }
    }

    func testAFileChipOfASentMessageOpensItsFileAtTheLine() throws {
        let file = workspace.appending(path: "Sources/a.swift").nativePath
        let gone = workspace.appending(path: "Sources/b c.png").nativePath
        var carried = CodexPromptAttachments()
        carried.files = [.init(label: "a.swift 2-3", path: file, startLine: 2, endLine: 3),
                         .init(label: "b c.png", path: gone, isImage: true)]
        carried.comments = [.init(path: "a.swift", lines: "7", body: "Rename this")]
        carried.uploads = ["notes.txt"]
        let chips = carried.chips(imagePaths: [])
        XCTAssertEqual(chips.map(\.kind), [.file, .image, .file, .comments])

        let links = ConversationLinks(workspace: workspace, openFile: { _ in })
        let targets = chips.map { $0.link.flatMap(links.target) }
        XCTAssertEqual(targets.map { $0 != nil }, [true, true, false, false])
        let places = try targets.compactMap { $0 }.map { try WorkspaceFileLocation.opening($0, in: workspace) }
        XCTAssertEqual(places.map(\.relativePath), ["Sources/a.swift", "Sources/b c.png"])
        XCTAssertEqual(places.map(\.line), [2, nil])
        XCTAssertEqual(chips.compactMap { $0.link.flatMap(ConversationLinks(workspace: workspace).target) }, [])
    }

    func testWhatALinksMenuOffers() {
        var links = ConversationLinks(workspace: workspace)
        let file = workspace.appending(path: "Sources/a.swift"), task = TaskLink.url(UUID())
        XCTAssertNil(links.target(file))
        XCTAssertNil(links.target(task))
        links.openFile = { _ in }
        links.openTask = { _, _ in }
        XCTAssertEqual(links.target(file), file)
        XCTAssertEqual(links.target(task), task)
        XCTAssertNil(links.target(URL(string: "javascript:alert(1)")!))
        XCTAssertNil(links.target(URL(string: "#heading")!))
        XCTAssertEqual(ConversationLinkMenu.title(.revealInFinder, for: file), L10n.string("Show in File Explorer"))
        XCTAssertEqual(ConversationLinkMenu.copiedPath(file), PathRules.current.nativePath(of: file))
        XCTAssertFalse(ConversationLinkMenu.copiedPath(file).contains("/"))
    }

    func testOnlyALinkToACodexTaskHasAnAppOutside() throws {
        let codex = try XCTUnwrap(TaskLink(XCTUnwrap(URL(string: "codex://threads/019a-b_c"))))
        XCTAssertEqual(codex.outsideURL?.absoluteString, "codex://threads/019a-b_c")
        for link in [TaskLink.task(UUID()), .conversation(UUID()), .claudeDesktopSession("local_1")] {
            XCTAssertNil(link.outsideURL)
        }
    }
}
