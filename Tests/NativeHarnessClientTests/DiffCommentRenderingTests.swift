import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class DiffCommentRenderingTests: XCTestCase {
    private typealias Fixtures = DiffCommentTests

    private static func draft(comments: [DiffComment], text: String = "") -> TaskComposerDraft {
        let draft = TaskComposerDraft()
        draft.text = text
        draft.diffComments = comments
        return draft
    }

    private static let reviewComments: [DiffComment] = {
        let file = Fixtures.file
        let deleted = file.comment(from: Fixtures.lineID(.left, 41), to: Fixtures.lineID(.left, 41),
                                   workspaceRoot: "/work/app", body: "Why not keep the index check?")!
        return [Fixtures.comments[0], deleted, Fixtures.comments[1]]
    }()

    private func diff(_ draft: TaskComposerDraft, opening line: Int?) -> some View {
        DiffFileContent(
            file: Fixtures.file, width: 820, showsHeader: true, commentRoot: "/work/app",
            comments: Binding(get: { draft.diffComments }, set: { draft.diffComments = $0 }),
            newComment: line.map(DiffLineSelection.init(line:))
        )
    }

    func testTheDiffShowsItsCommentsUnderTheirLines() throws {
        let directory = try WindowlessRender.directory("diff-comments-qa")
        let size = NSSize(width: 820, height: 760)
        let newLine = Fixtures.lineID(.right, 43)
        let captures = try WindowlessRender.hostedInBothAppearances("diff-comments", in: directory, size: size) { appearance in
            diff(Self.draft(comments: Self.reviewComments), opening: newLine)
                .environment(\.colorScheme, appearance.colorScheme)
                .frame(width: size.width, height: size.height)
                .background(Color(nsColor: .textBackgroundColor))
        }
        for capture in captures { XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 6)) }

        let draft = Self.draft(comments: Self.reviewComments)
        let host = WindowlessRender.Host(diff(draft, opening: newLine).frame(width: size.width, height: size.height), size: size)
        defer { host.close() }
        host.settle()
        let texts = host.accessibilityElements().map(\.description).joined(separator: "\n")
        for drawn in [
            L10n.format("Local comment on lines %@ to %@", "R41", "R42"), "Return an error instead of nil.",
            L10n.format("Local comment on line %@", "L41"), "Why not keep the index check?",
            L10n.format("Local comment on lines %@ to %@", "L81", "R82"), "Use the logger.",
            L10n.format("Local comment on line %@", "R43"), L10n.string("Comment"), L10n.string("Cancel"),
            L10n.string("Delete"), L10n.string("You")
        ] {
            XCTAssertTrue(texts.contains(drawn), "\(drawn) is not drawn:\n\(texts)")
        }

        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Delete")), texts)
        host.settle()
        XCTAssertEqual(draft.diffComments, [Fixtures.comments[0], Fixtures.comments[1]])
        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Cancel")))
        host.settle()
        let after = host.accessibilityElements().map(\.description).joined(separator: "\n")
        XCTAssertFalse(after.contains(L10n.format("Local comment on line %@", "R43")), after)
        XCTAssertEqual(draft.diffComments.count, 2)
    }

    func testATurnsFileChangeDrawsItsDiffBox() throws {
        let change: JSONValue = .object([
            "path": .string("/work/app/Sources/App.swift"),
            "kind": .object(["type": .string("update"), "move_path": .null]),
            "diff": .string("@@ -1,3 +1,3 @@\n import SwiftUI\n-let size = 12\n+let size = 13\n \n@@ -40 +40,2 @@\n struct App {\n+    let name: String\n")
        ])
        let row = try XCTUnwrap(CodexFileChangeCardProjection.rows(
            for: CodexFileChangeItem(changes: [change], status: "completed"), isTurnFinished: true,
            workspaceURL: URL(filePath: "/work/app", directoryHint: .isDirectory)
        ).first)
        let size = NSSize(width: 480, height: 240)
        let captures = try WindowlessRender.hostedInBothAppearances(
            "file-change", in: WindowlessRender.directory("diff-comments-qa"), size: size
        ) { appearance in
            VStack(alignment: .leading, spacing: ParitySpace.s12) {
                CodexFileChangeRows(rows: [row], handoffs: [])
                CodexFileDiffBox(row: row) { Text(verbatim: row.displayPath) }
            }
            .padding(ParitySpace.s16)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(ParityTheme.canvas)
            .environment(\.colorScheme, appearance.colorScheme)
        }
        for capture in captures { XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 6)) }
    }

    func testAFileWithoutAFolderTakesNoComments() throws {
        let draft = Self.draft(comments: Self.reviewComments)
        let host = WindowlessRender.Host(
            DiffFileContent(file: Fixtures.file, width: 600, showsHeader: false, commentRoot: nil,
                            comments: Binding(get: { draft.diffComments }, set: { draft.diffComments = $0 }))
                .frame(width: 600, height: 400), size: NSSize(width: 600, height: 400))
        defer { host.close() }
        host.settle()
        let texts = host.accessibilityElements().map(\.description).joined(separator: "\n")
        XCTAssertFalse(texts.contains("Return an error instead of nil."), texts)
    }

    func testTheComposerCountsTheWaitingCommentsAndRemovesThem() throws {
        let directory = try WindowlessRender.directory("diff-comments-qa")
        let size = NSSize(width: 760, height: 170)
        let captures = try WindowlessRender.hostedInBothAppearances("composer-comments", in: directory, size: size) { appearance in
            PromptComposer(harness: .claudeCode,
                           composerDraft: Self.draft(comments: Self.reviewComments, text: "Please address these."),
                           isRunning: false)
                .environment(\.colorScheme, appearance.colorScheme)
                .frame(width: size.width, height: size.height, alignment: .bottom)
                .background(ParityTheme.canvas)
        }
        for capture in captures { XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 6)) }

        let draft = Self.draft(comments: Self.reviewComments, text: "Please address these.")
        let host = WindowlessRender.Host(
            PromptComposer(harness: .claudeCode, composerDraft: draft, isRunning: false)
                .frame(width: size.width, height: size.height, alignment: .bottom), size: size)
        defer { host.close() }
        host.settle()
        let texts = host.accessibilityElements().map(\.description).joined(separator: "\n")
        XCTAssertTrue(texts.contains(L10n.format("%lld attached comments", 3)), texts)
        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Remove comments attachment")), texts)
        host.settle()
        XCTAssertTrue(draft.diffComments.isEmpty)
        XCTAssertEqual(draft.text, "Please address these.")
        let after = host.accessibilityElements().map(\.description).joined(separator: "\n")
        XCTAssertFalse(after.contains(L10n.format("%lld attached comments", 3)), after)
    }

    func testAClaudeMessageSentWithCommentsShowsTheRequestAndTheChip() throws {
        let directory = try WindowlessRender.directory("diff-comments-qa")
        let sent = Fixtures.codexText.trimmingCharacters(in: .whitespacesAndNewlines)
        let entries = [TranscriptEntry(content: .user(text: sent)),
                       TranscriptEntry(content: .assistant(text: "Both fixed.", isStreaming: false))]
        let size = NSSize(width: 760, height: 300)
        let timeline = ConversationTimeline(source: .transcript(entries: entries, harness: .claudeCode, status: .ready,
                                                                latestTurnIsComplete: true))
        let captures = try WindowlessRender.hostedInBothAppearances("claude-sent-comments", in: directory, size: size) { appearance in
            timeline
                .environment(\.colorScheme, appearance.colorScheme)
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(ParityTheme.canvas)
        }
        for capture in captures { XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 6)) }
        let host = WindowlessRender.Host(timeline.frame(width: size.width, height: size.height, alignment: .top), size: size)
        defer { host.close() }
        host.settle(passes: 10)
        let texts = host.accessibilityElements().map(\.description).joined(separator: "\n")
        XCTAssertTrue(texts.contains("Please address these."), texts)
        XCTAssertTrue(texts.contains(L10n.format("%lld attached comments", 2)), texts)
        for hidden in ["Diff comments", "User Comment", "Diff hunk", "Return an error instead of nil.", "## My request"] {
            XCTAssertFalse(texts.contains(hidden), "\(hidden) is drawn:\n\(texts)")
        }
    }
}
