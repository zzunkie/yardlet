import XCTest
@testable import NativeHarnessClient
import YardletRemote

final class WindowsHostLinkTests: XCTestCase {
    private func location(_ link: String) throws -> WorkspaceFileLocation? {
        RemoteFileReference.location(try XCTUnwrap(URL(string: link)))
    }

    func testAHostsFileLinksKeepThePathTheHostWrote() throws {
        XCTAssertEqual(try location("yardlet-remote-file:/Sources/A%20file.swift"), .init(relativePath: "Sources/A file.swift"))
        XCTAssertEqual(try location("Sources/A.swift#L12"), .init(relativePath: "Sources/A.swift", line: 12))
        XCTAssertEqual(try location("./Sources/A.swift:12:3"), .init(relativePath: "Sources/A.swift", line: 12, column: 3))
        XCTAssertEqual(try location("/Users/dana/app/A.swift#L4C2"),
                       .init(relativePath: "/Users/dana/app/A.swift", line: 4, column: 2))
        XCTAssertEqual(try location("file:///Users/dana/app/A.swift"), .init(relativePath: "/Users/dana/app/A.swift"))
        XCTAssertEqual(try location("file:///C:/work/app/A.swift#L7"), .init(relativePath: #"C:\work\app\A.swift"#, line: 7))
        XCTAssertEqual(try location("C:/work/app/A.swift:7"), .init(relativePath: #"C:\work\app\A.swift"#, line: 7))
        XCTAssertNil(try location("file://other/share/A.swift"))
        XCTAssertNil(try location("mailto:dana@example.com"))
    }

    func testAFileInTheTasksFolderIsNamedFromThere() {
        XCTAssertEqual(RemoteFileReference.path(#"C:\work\app\Sources\A.swift"#, in: URL(filePath: "/C:/work/app")), "Sources/A.swift")
        XCTAssertEqual(RemoteFileReference.path("/Users/dana/app/A.swift", in: URL(filePath: "/Users/dana/app")), "A.swift")
        XCTAssertEqual(RemoteFileReference.path("/Users/dana/notes.md", in: URL(filePath: "/Users/dana/app")), "/Users/dana/notes.md")
        XCTAssertEqual(RemoteFileReference.path("Sources/A.swift", in: URL(filePath: "/C:/work/app")), "Sources/A.swift")
        XCTAssertEqual(RemoteFileReference.path("/Users/dana/app/A.swift", in: nil), "/Users/dana/app/A.swift")
    }

    func testAFolderOfAHostIsFoundInTheListOfItsFiles() {
        let mac = URL(filePath: "/Users/dana/app"), pc = URL(filePath: "/C:/work/app")
        let index = WorkspaceFileIndex(paths: ["README.md", "docs/api/a.md", "docs/guide.md", "문서 모음/노트.md"], isLimited: false)
        func folder(_ path: String, in workspace: URL?) -> String? {
            RemoteFileReference.listedFolder(path, in: index, of: workspace)
        }
        for path in ["docs/api", "docs/api/", "./docs/api", "/Users/dana/app/docs/api/", "docs/guide/../api"] {
            XCTAssertEqual(folder(path, in: mac), "docs/api/", path)
        }
        XCTAssertEqual(folder(#"C:\work\app\docs"#, in: pc), "docs/")
        XCTAssertEqual(folder("docs", in: nil), "docs/")
        XCTAssertEqual(folder("문서 모음".decomposedStringWithCanonicalMapping, in: mac), "문서 모음/")
        XCTAssertEqual(folder("/Users/dana/app/", in: mac), "")
        for path in ["README.md", "docs/guide.md", "doc", "dist", "/Users/dana/docs", "~/docs", "/"] {
            XCTAssertNil(folder(path, in: mac), path)
        }
        XCTAssertNil(RemoteFileReference.listedFolder("/Users/dana/app", in: .init(paths: [], isLimited: false), of: mac))
    }

    func testAHostsFileHasAPathToCopyInTheHostsWriting() {
        let pc = URL(filePath: "/C:/work/app"), mac = URL(filePath: "/Users/dana/app")
        XCTAssertEqual(RemoteFileReference.hostPath("Sources/A.swift", in: pc), #"C:\work\app\Sources\A.swift"#)
        XCTAssertEqual(RemoteFileReference.hostPath("Sources/A.swift", in: mac), "/Users/dana/app/Sources/A.swift")
        XCTAssertEqual(RemoteFileReference.hostPath(#"D:\notes.md"#, in: mac), #"D:\notes.md"#)
        XCTAssertEqual(RemoteFileReference.hostPath("/Users/dana/notes.md", in: nil), "/Users/dana/notes.md")
        XCTAssertNil(RemoteFileReference.hostPath("Sources/A.swift", in: nil))
    }

    func testAPageOfAHostHasTheAddressItsBrowserOpens() throws {
        func page(_ link: String, in folder: String? = nil) throws -> String? {
            let path = RemoteFileReference.pagePath(try XCTUnwrap(URL(string: link)))
            return path.flatMap { RemoteFileReference.page($0, in: folder.map { URL(filePath: $0) }) }?.absoluteString
        }
        XCTAssertEqual(try page("/Users/dana/app/site/index.html"), "file:///Users/dana/app/site/index.html")
        XCTAssertEqual(try page("file:///Users/dana/My%20site/A%23B.HTM"), "file:///Users/dana/My%20site/A%23B.HTM")
        XCTAssertEqual(try page("yardlet-remote-file:/site/index.html", in: "/Users/dana/app"), "file:///Users/dana/app/site/index.html")
        XCTAssertEqual(try page("./site/index.html", in: "/C:/work/app"), "file:///C:/work/app/site/index.html")
        XCTAssertEqual(try page("C:/work/app/index.html"), "file:///C:/work/app/index.html")
        XCTAssertNil(try page("site/index.html"), "nobody knows the folder yet")
        XCTAssertNil(try page("/Users/dana/app/index.html#L12"), "a line is shown in the code")
        XCTAssertNil(try page("/Users/dana/app/index.html:12"))
        XCTAssertNil(try page("/Users/dana/app/notes.md"))
        XCTAssertNil(try page("~/site/index.html"))
    }

    func testOnlyAHostsPagesOfferItsBrowser() throws {
        var places = ConversationLinkPlaces(fileElsewhere: { _ in }, pageElsewhere: { _ in })
        func items(_ link: String) throws -> [[ConversationLinkMenu.Item]] {
            ConversationLinkMenu.items(for: try XCTUnwrap(URL(string: link)), opensLocalFiles: false, places: places) { _ in false }
        }
        XCTAssertEqual(try items("/Users/dana/app/index.html"), [[.open, .openInBrowserPanel], [.copyPath]])
        XCTAssertEqual(try items("yardlet-remote-file:/site/index.html"), [[.open, .openInBrowserPanel], [.copyPath]])
        XCTAssertEqual(try items("/Users/dana/app/A.swift"), [[.open], [.copyPath]])
        places.pageElsewhere = nil
        XCTAssertEqual(try items("/Users/dana/app/index.html"), [[.open], [.copyPath]])
    }

    func testAHostsFileLinkOffersItsCopy() throws {
        let places = ConversationLinkPlaces(fileElsewhere: { _ in }, copyElsewhere: { _, _ in })
        func items(_ link: String) throws -> [[ConversationLinkMenu.Item]] {
            ConversationLinkMenu.items(for: try XCTUnwrap(URL(string: link)), opensLocalFiles: false, places: places,
                                       runs: WindowsFileExplorer.runs)
        }
        XCTAssertEqual(try items("/Users/dana/app/report.docx"), [[.open, .openInItsApp, .revealInFinder], [.copyPath]])
        XCTAssertEqual(try items("setup.exe"), [[.open, .revealInFinder], [.copyPath]])
        XCTAssertEqual(try items("manual/"), [[.open], [.copyPath]])
    }

    @MainActor
    func testTheMenusCopyOfAHostsFileIsFetchedNotOpenedHere() throws {
        var asked: [String] = []
        let links = ConversationLinks.onHost(RemoteMarkdownDocument(path: "a.md", workspace: nil), open: { _ in },
                                             copy: { asked.append("\($1) \($0)") }, picture: { _ in nil })
        let link = try XCTUnwrap(URL(string: "docs/report.docx"))
        links.openCopy?(link, .itsApp)
        links.openCopy?(link, .folder)
        XCTAssertEqual(asked, ["itsApp docs/report.docx", "folder docs/report.docx"])
    }

    @MainActor
    func testAPageOfAHostOpensAsAPageAndALineOfItAsCode() throws {
        var opened: [String] = []
        var links = ConversationLinks(openFile: { opened.append("file " + $0.absoluteString) }, filesAreOnHost: true)
        links.open(try XCTUnwrap(URL(string: "/app/index.html")))
        links.openHostPage = { opened.append("page " + $0.absoluteString) }
        for link in ["/app/index.html", "/app/index.html#L3", "/app/A.swift"] { links.open(try XCTUnwrap(URL(string: link))) }
        XCTAssertEqual(opened, ["file /app/index.html", "page /app/index.html", "file /app/index.html#L3", "file /app/A.swift"])
    }

    func testAHostsChangesAreReadInTwoSteps() async throws {
        actor Asked {
            var log: [String] = [], alone: [String] = []
            func pass(_ name: String) async {
                log.append(name)
                let pair = (log.count + 1) / 2 * 2
                for _ in 0..<300 where log.count < pair { try? await Task.sleep(for: .milliseconds(10)) }
                if log.count < pair { alone.append(name) }
            }
        }
        let asked = Asked()
        let reader = RemoteGitDiffReading(taskID: "task") { request in
            guard case let .readReview(_, query) = request else { return .failure("", RemoteError(.badRequest)) }
            await asked.pass("\(query.operation)")
            var response = RemoteResponse(re: "read"), review = RemoteReviewResult()
            switch query.operation {
            case .context: (review.workspace, review.additionalRoots) = ("/work/app", ["/work/more"])
            case .repositories: review.repositories = ["/work/app"]
            case .diff: review.text = "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-one\n+two\n"
            default: review.root = "/work/app"
            }
            response.review = review
            return response
        }
        let folders = try await reader.folders()
        XCTAssertEqual(folders.repositories.count, 1)
        let first = await asked.log
        XCTAssertEqual(Set(first), ["context", "repositories"])
        let read = try await DiffReviewReading.read(DiffReviewPreferences(), in: folders.workspace, using: reader)
        XCTAssertEqual(read.snapshot.files.map(\.path), ["a.txt"])
        XCTAssertNotNil(read.root)
        let all = await asked.log
        XCTAssertEqual(all.count, 4)
        XCTAssertEqual(Set(all.suffix(2)), ["diff", "root"])
        let alone = await asked.alone
        XCTAssertEqual(alone, [], "each pair is under way together")
    }

    func testAHostsFolderInAnotherCaseStillFindsItsRepository() async throws {
        func target(workspace: String, root: String, path: String) async throws -> RemoteReviewFileTarget? {
            let reader = RemoteGitDiffReading(taskID: "task") { request in
                var response = RemoteResponse(re: "read"), review = RemoteReviewResult()
                if case let .readReview(_, query) = request {
                    if query.operation == .context { review.workspace = workspace } else { review.root = root }
                }
                response.review = review
                return response
            }
            return try await RemoteReviewFileTarget.read(path: path, reader: reader)
        }
        let found = try await target(workspace: "c:/work/app/Sources", root: "C:/Work/App", path: "A.swift")
        XCTAssertEqual(found?.path, "Sources/A.swift")
        XCTAssertEqual(found.map { PathRules.windows.key($0.repository) }, PathRules.windows.key("C:/Work/App"))
        let sibling = try await target(workspace: "C:/work/application", root: "C:/work/app", path: "A.swift")
        XCTAssertNil(sibling)
    }

    @MainActor
    func testOnlyFilesInTheTasksFolderAreSavable() {
        XCTAssertTrue(RemoteWorkspaceFiles.isSavable("Sources/A.swift"))
        for path in [#"D:\notes.txt"#, "D:/notes.txt", "D:notes.txt", #"..\notes.txt"#, #"\\host\share\notes.txt"#,
                     "/Users/dana/notes.txt", "~/notes.txt", "../notes.txt"] {
            XCTAssertFalse(RemoteWorkspaceFiles.isSavable(path), path)
        }
    }

    func testADriveLinkOfAHostBecomesAFileLink() {
        let answer = TranscriptInlineContent("See [A](C:/work/app/A.swift#L3) and [the page](https://example.com).")
        let links = RemoteFileReference.links(in: answer.attributed).runs.compactMap(\.link)
        XCTAssertEqual(links.first.flatMap(RemoteFileReference.location), .init(relativePath: #"C:\work\app\A.swift"#, line: 3))
        XCTAssertEqual(links.last?.absoluteString, "https://example.com")
    }

    func testLinksOfAHostsMarkdownFileStartAtItsFolder() throws {
        func place(_ link: String, in document: RemoteMarkdownDocument) throws -> WorkspaceFileLocation? {
            document.link(try XCTUnwrap(URL(string: link))).flatMap(RemoteFileReference.location)
        }
        let guide = RemoteMarkdownDocument(path: "docs/guide.md", workspace: URL(filePath: "/Users/dana/app"))
        XCTAssertEqual(try place("setup.md", in: guide), .init(relativePath: "docs/setup.md"))
        XCTAssertEqual(try place("../README.md#L4C2", in: guide), .init(relativePath: "README.md", line: 4, column: 2))
        XCTAssertEqual(try place("./img/a%20b.png", in: guide), .init(relativePath: "docs/img/a b.png"))
        XCTAssertEqual(try place("../../other/x.md", in: guide), .init(relativePath: "/Users/dana/other/x.md"))
        XCTAssertEqual(try place("../../app/Sources/A.swift", in: guide), .init(relativePath: "Sources/A.swift"))
        XCTAssertEqual(try place("/Users/dana/app/A.swift:7", in: guide), .init(relativePath: "A.swift", line: 7))
        let page = try XCTUnwrap(URL(string: "https://example.com/a"))
        XCTAssertEqual(guide.link(page), page)

        let unplaced = RemoteMarkdownDocument(path: "docs/guide.md", workspace: nil)
        XCTAssertEqual(try place("../README.md", in: unplaced), .init(relativePath: "README.md"))
        XCTAssertNil(try place("../../other/x.md", in: unplaced))
        let notes = RemoteMarkdownDocument(path: #"C:\work\notes\a.md"#, workspace: nil)
        XCTAssertEqual(try place("../img/b.png", in: notes), .init(relativePath: #"C:\work\img\b.png"#))
    }

    @MainActor
    func testPicturesOfAHostsMarkdownFileAreReadOnceEach() async throws {
        var asked: [String] = []
        let document = RemoteMarkdownDocument(path: "docs/guide.md", workspace: URL(filePath: "/Users/dana/app"))
        let links = ConversationLinks.onHost(document, open: { _ in }, picture: {
            asked.append($0)
            return URL(filePath: "/copies/" + $0)
        })
        guard case let .file(link) = AnswerPictures.shown("img/a.png", links: links) else { return XCTFail("no picture") }
        XCTAssertTrue(HostPictures.isPicture(link))
        XCTAssertFalse(HostPictures.isPicture(try XCTUnwrap(URL(string: "docs/film.mp4"))))
        let pictures = try XCTUnwrap(links.hostPictures)
        let first = await pictures.copy(of: link), second = await pictures.copy(of: link)
        XCTAssertEqual(first, URL(filePath: "/copies/docs/img/a.png"))
        XCTAssertEqual(second, first)
        XCTAssertEqual(asked, ["docs/img/a.png"])
    }

    func testAHostsFilesAreNeverLookedForOnThisPC() throws {
        var links = ConversationLinks()
        links.filesAreOnHost = true
        let file = try XCTUnwrap(URL(string: "Sources/A.swift"))
        XCTAssertNil(links.target(file))
        links.openFile = { _ in }
        XCTAssertEqual(links.target(file), file)
        XCTAssertEqual(links.words("`Package.swift` stays plain").runs.compactMap(\.link), [])
    }
}
