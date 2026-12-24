import XCTest
@testable import NativeHarnessClient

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

    func testAHostsFileHasAPathToCopyInTheHostsWriting() {
        let pc = URL(filePath: "/C:/work/app"), mac = URL(filePath: "/Users/dana/app")
        XCTAssertEqual(RemoteFileReference.hostPath("Sources/A.swift", in: pc), #"C:\work\app\Sources\A.swift"#)
        XCTAssertEqual(RemoteFileReference.hostPath("Sources/A.swift", in: mac), "/Users/dana/app/Sources/A.swift")
        XCTAssertEqual(RemoteFileReference.hostPath(#"D:\notes.md"#, in: mac), #"D:\notes.md"#)
        XCTAssertEqual(RemoteFileReference.hostPath("/Users/dana/notes.md", in: nil), "/Users/dana/notes.md")
        XCTAssertNil(RemoteFileReference.hostPath("Sources/A.swift", in: nil))
    }

    func testADriveLinkOfAHostBecomesAFileLink() {
        let answer = TranscriptInlineContent("See [A](C:/work/app/A.swift#L3) and [the page](https://example.com).")
        let links = RemoteFileReference.links(in: answer.attributed).runs.compactMap(\.link)
        XCTAssertEqual(links.first.flatMap(RemoteFileReference.location), .init(relativePath: #"C:\work\app\A.swift"#, line: 3))
        XCTAssertEqual(links.last?.absoluteString, "https://example.com")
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
