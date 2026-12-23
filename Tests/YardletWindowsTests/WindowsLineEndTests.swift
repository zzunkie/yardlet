import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsLineEndTests: XCTestCase {
    private let diff = "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1,2 +1,2 @@\n 가\r\n-나\r\n+다\r\n"

    func testADiffOfAFileWithWindowsLineEndsHasItsLines() {
        let result = UnifiedDiffParser().parse(diff)
        XCTAssertEqual(result.lines.map(\.kind),
                       [.fileHeader, .fileHeader, .fileHeader, .hunkHeader, .context, .deletion, .addition])
        XCTAssertEqual(result.additionCount, 1)
        XCTAssertEqual(result.deletionCount, 1)
        XCTAssertEqual(result.lines.last?.text.withoutTrailingReturn, "+다")
        XCTAssertEqual(result.text + "\n", diff)
    }

    func testACutDiffEndsAtItsLastWholeLine() {
        let cut = UnifiedDiffParser().parse(diff, byteLimit: diff.utf8.count - 3)
        XCTAssertTrue(cut.isTruncated)
        XCTAssertEqual(cut.lines.last?.text, "-나\r")
    }

    func testAFileCodexWroteWithWindowsLineEndsIsShownLineByLine() throws {
        let folder = URL(filePath: "C:\\work", directoryHint: .isDirectory)
        let change = JSONValue.object(["path": .string("C:\\work\\a.txt"), "kind": .object(["type": .string("add")]),
                                       "diff": .string("하나\r\n둘\r\n")])
        let text = try XCTUnwrap(CodexFileChangeDiff.unifiedDiff(for: change, workspaceURL: folder))
        XCTAssertEqual(UnifiedDiffParser().parse(text).additionCount, 2)
        XCTAssertEqual(CodexFileChangeDiff.lineCounts(for: change).additions, 2)
    }

    func testCommandsAndEventStreamsAreReadLineByLine() throws {
        XCTAssertEqual(TerminalCodeBlockCommand.command(language: "console", code: "$ git status\r\nclean\r\n$ git log\r\n"),
                       "git status\ngit log")
        let stream = "event: message\r\ndata: {\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"ok\":true}}\r\n\r\n"
        let reply = try MCPHTTPClient.reply(to: 3, in: Data(stream.utf8), contentType: "text/event-stream")
        XCTAssertEqual(reply["result"]?["ok"], .bool(true))
    }
}
