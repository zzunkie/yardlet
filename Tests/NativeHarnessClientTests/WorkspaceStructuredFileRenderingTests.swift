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
