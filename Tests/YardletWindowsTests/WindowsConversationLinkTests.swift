import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsConversationLinkTests: XCTestCase {
    private var workspace = URL(filePath: "/")

    override func setUp() async throws {
        workspace = FileManager.default.temporaryDirectory.appending(path: "links-\(UUID())", directoryHint: .isDirectory)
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

    func testAFileOnAnotherComputerOrADeviceIsNotLookedAt() {
        for written in ["`\\\\server\\share\\a.txt`", "`//server/share/a.txt`", "`\\\\.\\pipe\\a.b`", "`Sources/NUL.txt`", "`CON.`"] {
            XCTAssertEqual(links(written), [], written)
        }
        for path in ["//server/share/a.txt", "\\\\server\\share\\a.txt", "C:/work/NUL", "C:/work/com1.txt"] {
            XCTAssertFalse(WorkspaceFileLocation.names(aFileHere: path, from: workspace), path)
        }
        XCTAssertTrue(WorkspaceFileLocation.names(aFileHere: "//server/share/work/a.txt",
                                                  from: URL(filePath: "//server/share/work", directoryHint: .isDirectory)))
        XCTAssertThrowsError(try WorkspaceFileLocation.opening(URL(string: "file:////server/share/a.txt")!, in: workspace))
        XCTAssertThrowsError(try WorkspaceFileLocation.opening(URL(string: "file://server/share/a.txt")!, in: workspace))
    }

    func testAFileThatRunsIsNotOpenedInItsApp() {
        for name in ["a.exe", "a.bat", "a.cmd", "a.vbs", "a.msi"] {
            XCTAssertTrue(WindowsFileExplorer.runs(workspace.appending(path: name)), name)
        }
        for name in ["a.swift", "a.txt", "a.png", "a"] {
            XCTAssertFalse(WindowsFileExplorer.runs(workspace.appending(path: name)), name)
        }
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
}
