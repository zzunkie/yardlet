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

        let multibyte = String(repeating: String(repeating: "가", count: 100) + "\n", count: 450)
        let table = "| Name | Count |\n| --- | --- |\n" + String(repeating: "| sample | 123 |\n", count: 220)
        for (name, source) in [("multibyte.md", multibyte), ("table.md", table)] {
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
            WorkspaceMarkdownPreview(markdown: TranscriptMarkdownDocument(source), source: source,
                                     documentFolder: nil, remoteImages: images),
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
