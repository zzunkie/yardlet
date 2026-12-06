import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class MissingFolderContinuationTests: XCTestCase {
    func testContinueInOriginalRepositoryCarriesClaudeHistoryAndDraftAndArchiveLeavesTheChild() async throws {
        let fixture = try WorktreeFixture()
        defer { fixture.remove() }
        let repository = try fixture.makeRepository()
        let source = SessionRecord(harness: .claudeCode, workspaceURL: fixture.root.appending(path: "gone"),
            runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Investigate parser",
            providerSessionID: "saved-conversation", originWorkspacePath: repository.nativePath,
            worktreeName: "gone", branch: "removed")
        let adapter = FakeHarnessAdapter(kind: .claudeCode)
        let model = AppModel(
            store: SessionStore(sessions: [source], repository: InMemorySessionRepository(sessions: [source])),
            runtimeSelections: RuntimeSelectionStore(defaults: UserDefaults(suiteName: testDefaultsSuite("MissingFolder"))!,
                                                      discoversRuntimes: false, loadsPersistedSelections: false),
            registry: HarnessRegistry(factory: { _, _ in adapter }, startsHarnessesInTaskFolders: true),
            initialTranscripts: [source.id: [TranscriptEntry(content: .user(text: "Which format failed?")),
                TranscriptEntry(content: .assistant(text: "The old format failed.", isStreaming: false))]],
            transcriptRepository: FileTranscriptRepository(directoryURL: fixture.root.appending(path: "transcripts")), worktrees: fixture.service(),
            sessionTitleResolver: { _ in nil }, sessionTitleRetryCount: 0, restoresIndexOnLaunch: false)
        model.composerDrafts.tasks.draft(for: source.id).text = "Check the fix"
        await model.refreshTaskFolder(source.id)
        let missing = try XCTUnwrap(model.missingTaskFolders[source.id])
        // Keep the path in the review images stable across machines.
        var example = TaskFolderMissing(path: "~/Projects/parser-worktree", worktreeBranch: missing.worktreeBranch)
        example.canRecreateEmptyFolder = missing.canRecreateEmptyFolder
        example.availableOrigin = missing.availableOrigin
        let notice = TaskFolderMissingNotice.local(example, for: source, model: model, pickFolder: { nil })
        let captureFolder = try WindowlessRender.directory("task-folder-qa")
        for (width, appearance): (CGFloat, WindowlessRender.Appearance) in [(400, .light), (720, .dark), (720, .light)] {
            let size = NSSize(width: width, height: width == 400 ? 175 : 106)
            let host = WindowlessRender.Host(TaskFolderMissingBanner(notice: notice).padding(6)
                .frame(width: size.width, height: size.height).background(ParityTheme.canvas)
                .environment(\.colorScheme, appearance.colorScheme), size: size, appearance: appearance)
            host.settle()
            try WindowlessRender.writePNG(try host.capture().bitmap,
                to: captureFolder.appending(path: "recovery-\(Int(width))-\(appearance.suffix).png"))
            let buttons = host.accessibilityElements().map(\.label)
            for key in ["Recreate empty folder", "Continue in original repository", "Choose another folder…", "Archive this task"] {
                XCTAssertTrue(buttons.contains(L10n.string(key)), "\(key) at width \(width): \(buttons)")
            }
            if width == 720, appearance == .light {
                // Cancelling the system picker leaves the current task as it is.
                XCTAssertTrue(host.hosting.pressButton(labeled: L10n.string("Choose another folder…")))
                XCTAssertEqual(model.store.sessions.count, 1)
                XCTAssertTrue(host.hosting.pressButton(labeled: L10n.string("Continue in original repository")))
            }
            host.close()
        }
        try await waitUntil { model.store.selectedSession?.parentTaskID == source.id }
        let next = try XCTUnwrap(model.store.selectedSession)
        XCTAssertNil(next.providerSessionID)
        XCTAssertEqual(next.workspaceURL.standardizedFileURL.path, repository.standardizedFileURL.path)
        XCTAssertEqual(next.environmentScope, source.environmentScope)
        XCTAssertEqual(next.inheritedContext?.sourceSessionID, source.id)
        XCTAssertEqual(model.composerDrafts.tasks.draft(for: source.id).text, "Check the fix")
        XCTAssertEqual(model.composerDrafts.tasks.draft(for: next.id).text, "Check the fix")
        let beforeSend = await adapter.lastSentPrompt()
        XCTAssertNil(beforeSend)
        await model.sendDraft(of: next)?.value
        let sentPrompt = await adapter.lastSentPrompt()
        let prompt = try XCTUnwrap(sentPrompt)
        XCTAssertTrue(prompt.contains("The old format failed."))
        XCTAssertTrue(prompt.hasSuffix("Check the fix"))
        XCTAssertEqual(model.store.sessions.first { $0.id == source.id }?.providerSessionID, source.providerSessionID)
        let archive = try XCTUnwrap(notice.archiveTask)
        archive()
        try await waitUntil { !model.store.sessions.contains { $0.id == source.id } }
        try await model.store.loadArchivedSessions()
        XCTAssertEqual(model.store.archivedSessions?.map(\.id), [source.id])
        XCTAssertEqual(model.store.sessions.map(\.id), [next.id])
        XCTAssertTrue(fixture.exists(repository.appending(path: "README.md")))
        await model.shutdown()
    }
}
