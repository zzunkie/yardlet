import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class FilesDesignRenderingTests: XCTestCase {
    override func tearDown() async throws {
        NewDesign.isOn = false
        ThemeResolution.invalidate()
    }

    private func outputDirectory() throws -> URL {
        if let custom = ProcessInfo.processInfo.environment["YARDLET_SHOTS_OUT"], !custom.isEmpty {
            let url = URL(filePath: custom, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        return try WindowlessRender.directory("windowless-render-qa/files-design")
    }

    private func makeSampleWorkspace() throws -> URL {
        let base = FileManager.default.temporaryDirectory.appending(path: "yardlet-files-shots-\(UUID().uuidString)")
        let root = base.appending(path: "yardlet", directoryHint: .isDirectory)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let files: [String: String] = [
            "README.md": "# Project\n\nOverview.\n",
            "AGENTS.md": "# Rules\n",
            "Package.swift": "// swift-tools-version: 6.2\n",
            "Sources/Session/SessionStore.swift": "struct SessionStore {}\n",
            "Sources/Session/SessionCache.swift": "struct SessionCache {}\n",
            "Sources/Views/LoginView.swift": "struct LoginView {}\n",
            "Tests/SessionStoreTests.swift": "final class SessionStoreTests {}\n",
            "docs/results.md": """
                # Sign-in Latency Measurements

                Time from app launch until sign-in finishes, measured ten times on the same Mac.

                ## Results

                | Metric | Before | After |
                | --- | --- | --- |
                | Median | 2.4s | 0.6s |
                | Slowest | 5.1s | 0.9s |

                ## Summary

                - Skipping expired sessions made launch four times faster.
                - Measure once more on Windows
                """
        ]
        for (path, content) in files {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
        }
        return root
    }

    private func sampleNavigation(activeID: String) -> WorkSurfaceNavigation {
        let tabs = [
            WorkSurfaceTab(id: "diff", title: L10n.string("Review"), systemName: "plus.rectangle"),
            WorkSurfaceTab(id: "files", title: L10n.string("Files"), systemName: "folder"),
            WorkSurfaceTab(id: "file:docs/results.md", title: "results.md", systemName: "doc.text"),
            WorkSurfaceTab(id: "browser:1", title: "Sign in · localhost", systemName: "globe")
        ]
        return WorkSurfaceNavigation(
            tabs: tabs,
            activeID: activeID,
            choices: [],
            select: { _ in },
            open: { _ in },
            closeTab: { _ in },
            closePanel: {},
            openInWindowTab: {}
        )
    }

    func testRenderFilesSidePanelViewsInLightAndDark() async throws {
        NewDesign.isOn = true
        ThemeResolution.invalidate()
        let out = try outputDirectory()
        let root = try makeSampleWorkspace()
        let panelSize = NSSize(width: 468, height: 760)

        let changed = [
            TaskChangedFileRow(relativePath: "Sources/Session/SessionStore.swift", fileName: "SessionStore.swift",
                               folder: "Sources/Session", additions: 14, deletions: 6, isNew: false),
            TaskChangedFileRow(relativePath: "Sources/Views/LoginView.swift", fileName: "LoginView.swift",
                               folder: "Sources/Views", additions: 3, deletions: 9, isNew: false),
            TaskChangedFileRow(relativePath: "docs/results.md", fileName: "results.md",
                               folder: "docs", additions: 0, deletions: 0, isNew: true)
        ]

        let explorerState = WorkspaceFilesState()
        await explorerState.loadIndex(in: root)
        let filesTab = WorkSurfaceTab(id: "files", title: L10n.string("Files"), systemName: "folder")
        let filesNav = sampleNavigation(activeID: "files")
        try WindowlessRender.hostedInBothAppearances("0-files", in: out, size: panelSize, passes: 8) { appearance in
            FilesPane(workspaceURL: root, state: explorerState, onClose: {}, tab: filesTab, changedFiles: changed)
                .environment(\.workSurfaceNavigation, filesNav)
                .environment(\.colorScheme, appearance.colorScheme)
                .environment(\._accessibilityReduceMotion, true)
                .frame(width: panelSize.width, height: panelSize.height)
        }

        let liveState = WorkspaceFilesState(isAutoSaveEnabled: { true })
        liveState.open(.init(relativePath: "docs/results.md"), in: root)
        try await waitUntil { liveState.document != nil }
        liveState.selectFileView(.preview)
        let docTab = WorkSurfaceTab(id: "file:docs/results.md", title: "results.md", systemName: "doc.text")
        let docNav = sampleNavigation(activeID: "file:docs/results.md")
        for appearance in WindowlessRender.Appearance.allCases {
            let host = WindowlessRender.Host(
                FilesPane(workspaceURL: root, state: liveState, onClose: {}, tab: docTab)
                    .environment(\.workSurfaceNavigation, docNav)
                    .environment(\.colorScheme, appearance.colorScheme)
                    .environment(\._accessibilityReduceMotion, true)
                    .frame(width: panelSize.width, height: panelSize.height),
                size: panelSize, appearance: appearance
            )
            defer { host.close() }
            host.settle(passes: 12)
            let capture = try host.capture()
            try WindowlessRender.writePNG(capture.bitmap, to: out.appending(path: "0-filewrite-\(appearance.suffix).png"))
        }

        let sourceState = WorkspaceFilesState(isAutoSaveEnabled: { true })
        sourceState.open(.init(relativePath: "docs/results.md"), in: root)
        try await waitUntil { sourceState.document != nil }
        sourceState.selectFileView(.source)
        try WindowlessRender.hostedInBothAppearances("markdown-source", in: out, size: panelSize, passes: 10) { appearance in
            FilesPane(workspaceURL: root, state: sourceState, onClose: {}, tab: docTab)
                .environment(\.workSurfaceNavigation, docNav)
                .environment(\.colorScheme, appearance.colorScheme)
                .environment(\._accessibilityReduceMotion, true)
                .frame(width: panelSize.width, height: panelSize.height)
        }

        let clashState = WorkspaceFilesState(isAutoSaveEnabled: { false })
        clashState.resolveConflictAuthor = { _ in ("Codex", .codex) }
        clashState.open(.init(relativePath: "docs/results.md"), in: root)
        try await waitUntil { clashState.document != nil }
        clashState.selectFileView(.preview)
        let baseText = try XCTUnwrap(clashState.document?.text)
        let mineText = baseText.replacingOccurrences(of: "- Measure once more on Windows", with: "- Measure once more on Windows 11")
        let diskText = baseText.replacingOccurrences(of: "- Measure once more on Windows",
                                                     with: "- On Windows it dropped from 3.8s to 1.1s.")
            .replacingOccurrences(of: "Median | 2.4s | 0.6s", with: "Median | 2.4s | 0.55s")
        clashState.edit(mineText, in: root)
        try Data(diskText.utf8).write(to: root.appending(path: "docs/results.md"))
        await clashState.save(in: root)
        XCTAssertNotNil(clashState.conflict)
        try WindowlessRender.hostedInBothAppearances("0-fileclash", in: out, size: panelSize, passes: 10) { appearance in
            FilesPane(workspaceURL: root, state: clashState, onClose: {}, tab: docTab, onOpenChanges: {})
                .environment(\.workSurfaceNavigation, docNav)
                .environment(\.colorScheme, appearance.colorScheme)
                .environment(\._accessibilityReduceMotion, true)
                .frame(width: panelSize.width, height: panelSize.height)
        }

        let bannerSize = NSSize(width: 640, height: 110)
        try WindowlessRender.hostedInBothAppearances("unsaved-banner", in: out, size: bannerSize, passes: 6) { appearance in
            VStack {
                UnsavedFilesComposerBanner(
                    filePaths: ["Sources/Session/SessionStore.swift", "docs/results.md"],
                    isSaving: false,
                    onSaveAndSend: {},
                    onSendAnyway: {},
                    onCancel: {}
                )
            }
            .padding(16)
            .frame(width: bannerSize.width, height: bannerSize.height)
            .background(ParityTheme.canvas)
            .environment(\.colorScheme, appearance.colorScheme)
        }

        let diffText = """
            diff --git a/Sources/Session/SessionStore.swift b/Sources/Session/SessionStore.swift
            --- a/Sources/Session/SessionStore.swift
            +++ b/Sources/Session/SessionStore.swift
            @@ -1,3 +1,4 @@
             struct SessionStore {
            -    let legacy = true
            +    let skipsExpired = true
            +    let warmCache = true
             }
            diff --git a/Sources/Views/LoginView.swift b/Sources/Views/LoginView.swift
            --- a/Sources/Views/LoginView.swift
            +++ b/Sources/Views/LoginView.swift
            @@ -1,2 +1,2 @@
            -struct LoginView {}
            +struct LoginView { var ready = true }
            """
        let diffSize = NSSize(width: 720, height: 420)
        let lastTurn = ReviewLastTurn.offered(CodexLastTurnDiff(turnID: "turn-1", text: diffText, isRunning: false))
        for appearance in WindowlessRender.Appearance.allCases {
            let host = WindowlessRender.Host(
                DiffPane(
                    workspaceURL: root,
                    review: .constant(DiffReviewPreferences(scope: .lastTurn)),
                    lastTurn: lastTurn,
                    onClose: {}
                )
                .environment(\.colorScheme, appearance.colorScheme)
                .environment(\._accessibilityReduceMotion, true)
                .frame(width: diffSize.width, height: diffSize.height),
                size: diffSize, appearance: appearance
            )
            defer { host.close() }
            await host.settle(until: { !host.frames(labelled: "Sources/Session/SessionStore.swift").isEmpty })
            host.settle(passes: 4)
            let capture = try host.capture()
            try WindowlessRender.writePNG(capture.bitmap, to: out.appending(path: "diff-filelist-\(appearance.suffix).png"))
        }

        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("NoteCheckboxShot-\(UUID().uuidString)")))
        let noteSample = """
            Release checklist

            - [ ] Verify empty checkbox contrast in light mode
            - [ ] Verify empty checkbox contrast in dark mode
            - [x] Ship 1.5pt strongSeparator border
            """
        let book = try NotesDesignRenderingTests.makeBook(defaults: defaults, notes: ["Release checklist.md": noteSample], in: self)
        book.open("Release checklist.md")
        let noteSize = NSSize(width: 520, height: 280)
        try WindowlessRender.hostedInBothAppearances("note-checkbox", in: out, size: noteSize, passes: 8) { appearance in
            NoteEditor(
                book: book,
                focus: NoteEditorFocus(),
                text: book.text,
                loadID: book.loadID,
                edit: nil,
                revision: nil,
                cardHeight: 0,
                minHeight: 220
            )
            .padding(24)
            .frame(width: noteSize.width, height: noteSize.height, alignment: .topLeading)
            .background(ParityTheme.canvas)
            .environment(\.colorScheme, appearance.colorScheme)
            .environment(\._accessibilityReduceMotion, true)
        }
    }
}
