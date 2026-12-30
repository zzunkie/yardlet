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

    func testCodexDirectivesAreFoundBetweenWindowsLineEnds() {
        for isStreaming in [false, true] {
            XCTAssertEqual(CodexDirectiveMarkup.displayText("Done.\r\n::git-commit{cwd=\"C:/a\"}\r\n", isStreaming: isStreaming), "Done.")
            let kept = "```\r\n::git-commit{cwd=\"C:/a\"}\r\n```\r\nDone."
            XCTAssertEqual(CodexDirectiveMarkup.displayText(kept, isStreaming: isStreaming), kept)
        }
        let task = "Next:\r\n:::task-stub{title=\"Tidy up\"}\r\nRemove it\r\n:::\r\n::codex-inline-vis{file=\"a.html\"}\r\nvisualize{\"path\":\"b.html\"}\r\n"
        let blocks = CodexMessageDirectives.locatedBlocks(task)
        XCTAssertEqual(blocks.map(\.line), [0, 2, 4, 5])
        XCTAssertEqual(blocks.dropFirst().map(\.block), [
            .suggestedTask(CodexSuggestedTask(title: "Tidy up", prompt: "Remove it\r")),
            .visualization(CodexVisualization(title: "a", file: "a.html")),
            .visualization(CodexVisualization(title: "b", file: "b.html"))
        ])
        XCTAssertFalse(CodexMessageDirectives.copyText(task).contains("visualize"))
    }

    func testAnHTMLBlockEndsAtAnEmptyLineWithAWindowsLineEnd() {
        for end in ["\n", "\r\n"] {
            let text = ["<div>", "[one](one.pdf)", "</div>", "", "[two](two.pdf)", ""].joined(separator: end)
            XCTAssertEqual(PersonalAgentPresentedReferences.references(text),
                           PersonalAgentPresentedReferences.references("[two](two.pdf)"))
            XCTAssertEqual(PersonalAgentPresentedReferences.references(text).count, 1)
        }
    }

    func testCommandsAndEventStreamsAreReadLineByLine() throws {
        XCTAssertEqual(TerminalCodeBlockCommand.command(language: "console", code: "$ git status\r\nclean\r\n$ git log\r\n"),
                       "git status\ngit log")
        let stream = "event: message\r\ndata: {\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"ok\":true}}\r\n\r\n"
        let reply = try MCPHTTPClient.reply(to: 3, in: Data(stream.utf8), contentType: "text/event-stream")
        XCTAssertEqual(reply["result"]?["ok"], .bool(true))
    }
}
