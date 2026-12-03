import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WorkspaceStructuredFileRenderingTests: XCTestCase {
    func testMarkdownAndTablesInBothAppearances() async throws {
        let root = try fixtureDirectory()
        try """
            # Project status

            Changes reviewed for the next release.

            | Owner | Status |
            | --- | --- |
            | Ada | Ready |
            | Jin | In progress |

            ```swift
            let isReady = true
            ```

            - [x] Review the changes
            - [ ] Ship the release
            """.write(to: root.appending(path: "notes.md"), atomically: true, encoding: .utf8)
        for (ext, separator) in [("csv", ","), ("tsv", "\t")] {
            let header = ["Owner", "Status", "Milestone", "Notes", "Reference"]
            let rows = (1...200).map { ["Owner \($0)", "In progress", "Release", "Awaiting review", "Ref \($0)"] }
            let source = ([header] + rows).map { $0.joined(separator: separator) }.joined(separator: "\n")
            try source.write(to: root.appending(path: "report.\(ext)"), atomically: true, encoding: .utf8)
        }

        let output = try WindowlessRender.directory("structured-files-qa")
        let defaults = try temporaryDefaults()
        for appearance in WindowlessRender.Appearance.allCases {
            let state = WorkspaceFilesState(viewDefaults: defaults)
            let host = WindowlessRender.Host(FilesPane(workspaceURL: root, state: state, onClose: {})
                .environment(\.colorScheme, appearance.colorScheme),
                size: NSSize(width: 390, height: 390), appearance: appearance)
            defer { host.close() }

            state.open(.init(relativePath: "notes.md"), in: root)
            await host.settle(until: { host.accessibilityElements().contains { $0.description.contains("Ship the release") } })
            let markdown = try host.capture().bitmap
            XCTAssertTrue(WindowlessRender.drawsContent(markdown, step: 4))
            try WindowlessRender.writePNG(markdown, to: output.appending(path: "markdown-\(appearance.suffix).png"))

            for ext in ["csv", "tsv"] {
                state.open(.init(relativePath: "report.\(ext)"), in: root)
                await host.settle(until: { self.find(NSTableView.self, in: host.hosting)?.numberOfRows == 200 })
                let table = try XCTUnwrap(find(NSTableView.self, in: host.hosting))
                let scroll = try XCTUnwrap(table.enclosingScrollView)
                let header = try XCTUnwrap(table.headerView)
                XCTAssertEqual(table.tableColumns.map(\.title), ["Owner", "Status", "Milestone", "Notes", "Reference"])
                XCTAssertGreaterThan(table.bounds.width, scroll.contentSize.width)
                XCTAssertLessThan(table.rows(in: scroll.contentView.bounds).length, table.numberOfRows)
                let before = header.convert(header.bounds, to: host.hosting)
                try WindowlessRender.writePNG(host.capture().bitmap, to: output.appending(path: "\(ext)-\(appearance.suffix).png"))

                let clip = scroll.contentView
                table.scrollColumnToVisible(4)
                table.scrollRowToVisible(30)
                await host.settle(until: { clip.bounds.minX > 0 && clip.bounds.minY > 0 })
                XCTAssertGreaterThan(clip.bounds.minX, 0)
                XCTAssertGreaterThan(clip.bounds.minY, 0)
                let after = header.convert(header.bounds, to: host.hosting)
                XCTAssertEqual(after.minY, before.minY, accuracy: 0.5)
                XCTAssertEqual(after.minX, before.minX - clip.bounds.minX, accuracy: 0.5)
                try WindowlessRender.writePNG(host.capture().bitmap,
                    to: output.appending(path: "\(ext)-scrolled-\(appearance.suffix).png"))
            }
        }
    }

    func testKoreanPostReadsAsADocumentInBothAppearances() async throws {
        let root = try fixtureDirectory()
        let rows = (1...40).map { "| 도구 \($0) | \($0 * 3)ms | 정상 |" }.joined(separator: "\n")
        try """
            ---
            title: "MCP 도구를 부르는 두 가지 방법"
            slug: direct-tools-vs-code-mode
            date: 2026-12-01
            keywords: [MCP, 코드 모드, 에이전트]
            publication_metadata_reference: 2026-12 기술 블로그 연재 3편
            description: 에이전트가 도구를 부르는 방식에 따라 토큰과 지연이 어떻게 달라지는지 비교합니다.
            ---

            # MCP 도구를 부르는 두 가지 방법

            에이전트가 외부 도구를 쓰는 방식은 크게 **직접 도구 호출(Direct Tool Calling)**과 **코드 모드(Code Mode)**다. 둘은 같은 일을 하지만 **"결과를 어디서 거르는가"**가 다르다.

            ## 직접 도구 호출

            모델이 도구를 하나 부를 때마다 결과 전체가 대화에 들어온다. 결과가 커지면 **토큰의 90%**가 도구 결과로 채워진다.

            - 도구 정의가 모두 프롬프트에 실린다
            - 중간 결과도 모델이 직접 읽는다
            - 호출 수만큼 왕복이 생긴다

            > 작은 작업에서는 이 방식이 가장 단순하고 빠르다.

            ## 코드 모드

            모델은 도구를 부르는 코드를 쓰고, 실행 환경이 그 코드를 돌린다.

            ```ts
            const rows = await sheets.read({ id: "budget" });
            return rows.filter(row => row.total > 1000).length;
            ```

            ### 측정 결과

            | 방식 | 토큰 | 지연 |
            | --- | ---: | ---: |
            | 직접 호출 | 48,200 | 9.1초 |
            | 코드 모드 | 6,400 | 4.3초 |

            ---

            1. 도구가 적으면 직접 호출로 시작한다.
            2. 결과가 크면 코드 모드를 검토한다.

            ### 도구별 지연

            | 도구 | 지연 | 상태 |
            | --- | --- | --- |
            \(rows)
            """.write(to: root.appending(path: "post.md"), atomically: true, encoding: .utf8)

        let output = try WindowlessRender.directory("structured-files-qa")
        let defaults = try temporaryDefaults()
        for appearance in WindowlessRender.Appearance.allCases {
            for (width, height) in [(900, 1_300), (390, 700)] {
                let state = WorkspaceFilesState(viewDefaults: defaults)
                let host = WindowlessRender.Host(FilesPane(workspaceURL: root, state: state, onClose: {})
                    .environment(\.colorScheme, appearance.colorScheme),
                    size: NSSize(width: width, height: height), appearance: appearance)
                defer { host.close() }
                state.open(.init(relativePath: "post.md"), in: root)
                await host.settle(until: { host.accessibilityElements().contains { $0.description.contains("코드 모드(Code Mode)다.") } })
                let texts = host.accessibilityElements().map(\.description).joined(separator: "\n")
                XCTAssertTrue(texts.contains("direct-tools-vs-code-mode"), "The front matter is listed")
                XCTAssertTrue(texts.contains("MCP, 코드 모드, 에이전트"))
                XCTAssertFalse(texts.contains("**"), "Emphasis next to Korean words is read")
                XCTAssertFalse(texts.contains("\u{200B}") || texts.unicodeScalars.contains(TranscriptCJKEmphasis.mark))
                let bitmap = try host.capture().bitmap
                XCTAssertTrue(WindowlessRender.drawsContent(bitmap, step: 4))
                try WindowlessRender.writePNG(bitmap, to: output.appending(path: "post-\(width)-\(appearance.suffix).png"))
            }
        }
    }

    func testAnEmbeddedTablePassesTheWheelOnWhereItCannotScroll() throws {
        final class Document: NSView {
            var received = 0
            override func scrollWheel(with event: NSEvent) { received += 1 }
        }
        func wheel(_ deltaY: Int32) throws -> NSEvent {
            let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                              wheel1: deltaY, wheel2: 0, wheel3: 0))
            return try XCTUnwrap(NSEvent(cgEvent: event))
        }
        let outer = Document(frame: NSRect(x: 0, y: 0, width: 300, height: 400))
        let scroll = WorkspaceEmbeddedScrollView(frame: outer.bounds)
        outer.addSubview(scroll)
        let content = FlippedTestView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        scroll.documentView = content
        try scroll.scrollWheel(with: wheel(-20))
        try scroll.scrollWheel(with: wheel(20))
        XCTAssertEqual(outer.received, 2, "A short table scrolls the document both ways")

        content.frame.size.height = 2_000
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 500))
        try scroll.scrollWheel(with: wheel(-20))
        XCTAssertEqual(outer.received, 2, "A table in the middle of its rows scrolls itself")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
        try scroll.scrollWheel(with: wheel(20))
        XCTAssertEqual(outer.received, 3, "At its top, a turn upward scrolls the document")

        // Under a pinned header, the top is where the first row shows below it, not where it hides behind it.
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentView.contentInsets = NSEdgeInsets(top: 28, left: 0, bottom: 0, right: 0)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
        try scroll.scrollWheel(with: wheel(20))
        XCTAssertEqual(outer.received, 3, "The first row behind the header scrolls into view")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: -28))
        try scroll.scrollWheel(with: wheel(20))
        XCTAssertEqual(outer.received, 4, "With the first row in view, a turn upward scrolls the document")
    }

    func testSwitchingToPreviewKeepsNativeEditorAndUndo() async throws {
        let root = try fixtureDirectory()
        let defaults = try temporaryDefaults()
        try "Name\noriginal".write(to: root.appending(path: "report.csv"), atomically: true, encoding: .utf8)
        let state = WorkspaceFilesState(viewDefaults: defaults)
        let host = WindowlessRender.Host(FilesPane(workspaceURL: root, state: state, onClose: {}),
                                         size: NSSize(width: 390, height: 300))
        defer { host.close() }

        state.open(.init(relativePath: "report.csv"), in: root)
        await host.settle(until: { self.find(NSTableView.self, in: host.hosting)?.numberOfRows == 1 })
        state.selectFileView(.source)
        await host.settle(until: { self.find(WorkspaceFileTextView.self, in: host.hosting)?.isEditable == true })
        let reader = try XCTUnwrap(find(WorkspaceFileTextView.self, in: host.hosting))
        XCTAssertTrue(host.window.makeFirstResponder(reader))
        reader.insertText("draft", replacementRange: NSRange(location: 5, length: 8))
        XCTAssertTrue(state.isDirty)
        let undo = try XCTUnwrap(reader.undoManager)
        XCTAssertTrue(undo.canUndo)
        let output = try WindowlessRender.directory("structured-files-qa")
        try WindowlessRender.writePNG(host.capture().bitmap, to: output.appending(path: "source-with-draft.png"))

        state.selectFileView(.preview)
        await host.settle(until: {
            guard let table = self.find(NSTableView.self, in: host.hosting),
                  let cell = table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? NSTableCellView else { return false }
            return cell.textField?.stringValue == "draft"
        })
        XCTAssertTrue(reader.isHiddenOrHasHiddenAncestor)
        state.selectFileView(.source)
        await host.settle(until: { !reader.isHiddenOrHasHiddenAncestor && reader.isEditable })
        XCTAssertTrue(find(WorkspaceFileTextView.self, in: host.hosting) === reader)
        XCTAssertTrue(reader.usesFindBar)
        XCTAssertTrue(undo.canUndo)
        XCTAssertTrue(host.window.makeFirstResponder(reader))
        undo.undo()
        XCTAssertEqual(reader.documentText, "Name\noriginal")
        try await waitUntil { !state.isDirty }
        undo.redo()
        try await waitUntil { state.isDirty && state.document?.text == "Name\ndraft" }
    }

    func testMarkdownFallbackKeepsItsEditorFocusedWhileTyping() async throws {
        let root = try fixtureDirectory()
        let defaults = try temporaryDefaults()
        let state = WorkspaceFilesState(viewDefaults: defaults)
        let host = WindowlessRender.Host(FilesPane(workspaceURL: root, state: state, onClose: {}),
                                         size: NSSize(width: 390, height: 300))
        defer { host.close() }

        let multibyte = String(repeating: String(repeating: "가", count: 100) + "\n", count: 3_600)
        let paragraph = String(repeating: "word ", count: 24_000)
        for (name, source) in [("multibyte.md", multibyte), ("paragraph.md", paragraph)] {
            try source.write(to: root.appending(path: name), atomically: true, encoding: .utf8)
            state.open(.init(relativePath: name), in: root)
            await host.settle(until: {
                state.document?.path == name && self.find(WorkspaceFileTextView.self, in: host.hosting)?.isEditable == true
            })
            let reader = try XCTUnwrap(find(WorkspaceFileTextView.self, in: host.hosting))
            XCTAssertTrue(host.window.makeFirstResponder(reader))
            for letter in ["x", "y", "z"] {
                reader.insertText(letter, replacementRange: NSRange(location: 0, length: 0))
                host.settle(passes: 2)
                XCTAssertFalse(reader.isHiddenOrHasHiddenAncestor, name)
                XCTAssertTrue(host.window.firstResponder === reader, name)
                XCTAssertTrue(state.document?.text.hasPrefix(letter) == true, name)
            }
        }
        XCTAssertEqual(WorkspaceFilePreviewKind.markdown.preferredView(in: defaults), .preview)
    }

    func testPreviewReleasesTheSourceFindFieldEditor() async throws {
        let root = try fixtureDirectory()
        let defaults = try temporaryDefaults()
        defaults.set(WorkspaceFileView.source.rawValue, forKey: WorkspaceFilePreviewKind.markdown.preferenceKey)
        try "# Find me".write(to: root.appending(path: "notes.md"), atomically: true, encoding: .utf8)
        let state = WorkspaceFilesState(viewDefaults: defaults)
        let host = WindowlessRender.Host(FilesPane(workspaceURL: root, state: state, onClose: {}),
                                         size: NSSize(width: 390, height: 300))
        defer { host.close() }

        state.open(.init(relativePath: "notes.md"), in: root)
        await host.settle(until: { self.find(WorkspaceFileTextView.self, in: host.hosting)?.isEditable == true })
        let reader = try XCTUnwrap(find(WorkspaceFileTextView.self, in: host.hosting))
        XCTAssertTrue(host.window.makeFirstResponder(reader))
        XCTAssertTrue(TextFinderRouting.perform(.showFindInterface, in: host.window))
        await host.settle(until: { reader.enclosingScrollView?.findBarView != nil })
        let bar = try XCTUnwrap(reader.enclosingScrollView?.findBarView)
        let field = try XCTUnwrap(find(NSSearchField.self, in: bar))
        XCTAssertTrue(host.window.makeFirstResponder(field))
        let editor = try XCTUnwrap(host.window.firstResponder as? NSTextView)
        XCTAssertTrue(editor.isFieldEditor)
        XCTAssertTrue(TextFinderRouting.textWithFindBar(from: editor) === reader)

        state.selectFileView(.preview)
        await host.settle(until: { reader.isHiddenOrHasHiddenAncestor })
        XCTAssertFalse(host.window.firstResponder === editor)
        XCTAssertNil(TextFinderRouting.textWithFindBar(from: reader))
        XCTAssertNil(TextFinderRouting.textWithFindBar(from: field))
        XCTAssertFalse(TextFinderRouting.perform(.nextMatch, in: host.window))
    }

    func testMarkdownNestedCodeKeepsTheFullCodePayload() async throws {
        let root = try fixtureDirectory()
        let defaults = try temporaryDefaults()
        let lines = (1...50).map { "print(\($0))" }
        let cases = [
            ("list.md", "- Example:\n\n  ```swift\n" + lines.map { "  " + $0 }.joined(separator: "\n") + "\n  ```"),
            ("quote.md", "> Example:\n>\n> ```swift\n" + lines.map { "> " + $0 }.joined(separator: "\n") + "\n> ```")
        ]
        let state = WorkspaceFilesState(viewDefaults: defaults)
        let host = WindowlessRender.Host(FilesPane(workspaceURL: root, state: state, onClose: {}),
                                         size: NSSize(width: 390, height: 390))
        defer { host.close() }

        for (name, source) in cases {
            try source.write(to: root.appending(path: name), atomically: true, encoding: .utf8)
            state.open(.init(relativePath: name), in: root)
            await host.settle(until: {
                self.find(TranscriptProseContainerView.self, in: host.hosting)?.textView.string.contains("print(1)") == true
            })
            let container = try XCTUnwrap(find(TranscriptProseContainerView.self, in: host.hosting))
            let text = container.textView.string as NSString
            XCTAssertFalse(text.contains("print(50)"), "The visible code should be truncated")
            let frame = try XCTUnwrap(container.rect(of: text.range(of: "print(1)")))
            let payload = try XCTUnwrap(container.code(at: CGPoint(x: frame.midX, y: frame.midY)))
            XCTAssertEqual(payload.split(separator: "\n").map(String.init), lines, name)
            XCTAssertEqual(container.messageText, source)
        }
    }

    func testTablePreservesColumnSortAcrossInterfaceScaleChanges() async throws {
        let preview = DelimitedFilePreview("Name\nZoe\nAda", separator: 44)
        let view = WorkspaceTablePreview(preview: preview, revision: UUID())
        let host = WindowlessRender.Host(view.environment(\.yardletInterfaceScale, 1),
                                         size: NSSize(width: 390, height: 300))
        defer { host.close() }
        await host.settle(until: { self.find(NSTableView.self, in: host.hosting)?.numberOfRows == 2 })
        let table = try XCTUnwrap(find(NSTableView.self, in: host.hosting))
        func firstCell() -> String? {
            (table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? NSTableCellView)?.textField?.stringValue
        }
        table.sortDescriptors = [NSSortDescriptor(key: "0", ascending: true)]
        await host.settle(until: { firstCell() == "Ada" })

        host.hosting.rootView = view.environment(\.yardletInterfaceScale, 1.25)
        await host.settle(until: { table.rowHeight == 30 && firstCell() == "Ada" })
        XCTAssertEqual(table.sortDescriptors.first?.key, "0")
        XCTAssertTrue(find(NSTableView.self, in: host.hosting) === table)
    }

    func testUnloadedRemoteImageChipsFitInANarrowPanel() async throws {
        let workspace = URL(filePath: "/host-only/workspace")
        let folder = workspace.appending(path: "docs")
        let source = """
            ![Quarterly revenue by market and account category, from January to December](100%25%20chart.png) ![Prior year comparison by category](previous.png)

            Text below both images.
            """
        let images = RemoteMarkdownImages(state: WorkspaceFilesState(), workspace: workspace, folder: folder)
        let host = WindowlessRender.Host(
            WorkspaceMarkdownPreview(markdown: try XCTUnwrap(WorkspaceMarkdownFile(source)), source: source,
                                     revision: UUID(), documentFolder: nil, remoteImages: images),
            size: NSSize(width: 320, height: 210), appearance: .light)
        defer { host.close() }
        let label = L10n.string("Load image")
        await host.settle(until: { host.accessibilityElements().filter { $0.label == label }.count == 2 })
        let directory = try WindowlessRender.directory("structured-files-qa")
        try WindowlessRender.writePNG(host.capture().bitmap, to: directory.appending(path: "remote-images.png"))
    }

    private func fixtureDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func temporaryDefaults() throws -> UserDefaults {
        let suite = "WorkspaceStructuredFileRenderingTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        return view.subviews.lazy.compactMap { self.find(type, in: $0) }.first
    }
}

private final class FlippedTestView: NSView {
    override var isFlipped: Bool { true }
}
