import Foundation
import XCTest
@testable import NativeHarnessClient

final class WorkspaceFilePreviewTests: XCTestCase {
    func testDelimitedRecordsWithQuotedNewlinesAndEscapes() {
        let csv = DelimitedFilePreview("\u{FEFF}Name,Notes,Empty\r\n한글,\"line one, \"\"quoted\"\"\r\nline two\",\r\nlast,\"\",ok",
                                       separator: 44)
        XCTAssertEqual(csv.headers, ["Name", "Notes", "Empty"])
        XCTAssertEqual(csv.rows, [["한글", "line one, \"quoted\"\r\nline two", ""], ["last", "", "ok"]])
        XCTAssertNil(csv.notice)

        let tsv = DelimitedFilePreview("Left\tRight\n\"v\tx\"\t\"double \"\"quote\"\"\ncontinued\"\n\t\n",
                                       separator: 9)
        XCTAssertEqual(tsv.headers, ["Left", "Right"])
        XCTAssertEqual(tsv.rows, [["v\tx", "double \"quote\"\ncontinued"], ["", ""]])
        XCTAssertNil(tsv.notice)
    }

    func testMalformedRecordsKeepOnlyCompleteRows() {
        for malformed in ["\"no end", "\"closed\"extra", "un\"quoted"] {
            let table = DelimitedFilePreview("name,number\na,2\nb," + malformed, separator: 44)
            XCTAssertEqual(table.rows, [["a", "2"]])
            XCTAssertEqual(table.notice, .malformed)
        }
    }

    func testRowByteColumnAndCellLimitsExcludeTheCutRecord() {
        let large = DelimitedFilePreview("name\n" + String(repeating: "value\n", count: 6_000), separator: 44)
        XCTAssertEqual(large.rows.count, 5_000)
        XCTAssertEqual(large.notice, .limited)
        XCTAssertNil(DelimitedFilePreview("name\n" + String(repeating: "value\r\n", count: 5_000), separator: 44).notice)

        let cut = DelimitedFilePreview("name\nx\n\"long\nvalue\"", separator: 44, limits: .init(bytes: 11))
        XCTAssertEqual(cut.rows, [["x"]])
        XCTAssertEqual(cut.notice, .limited)

        let columnLimit = DelimitedFilePreview("name,number\nx,1\ny,2,unexpected\n", separator: 44, limits: .init(columns: 2))
        let cellLimit = DelimitedFilePreview("name,number\nx,1\ny,2\n", separator: 44, limits: .init(cells: 5))
        let cellSize = DelimitedFilePreview("name,number\nx,1\ny,1234567\n", separator: 44, limits: .init(cellBytes: 6))
        for table in [columnLimit, cellLimit, cellSize] {
            XCTAssertEqual(table.rows, [["x", "1"]])
            XCTAssertEqual(table.notice, .limited)
        }
    }

    func testRaggedRowsAndStableSortKeepEveryCell() {
        let table = DelimitedFilePreview("Name\nBob,12\nAda,2\nCharlie,2\n", separator: 44)
        XCTAssertEqual(table.columnCount, 2)
        XCTAssertEqual(table.rowOrder(column: 1, ascending: true), [1, 2, 0])
        XCTAssertEqual(table.rowOrder(column: 1, ascending: false), [0, 1, 2])
    }

    func testPartialMarkdownUsesSourceAndPartialTableKeepsCompleteRecords() {
        let markdown = WorkspaceFileDocument(path: "readme.MDX", text: "# Heading", isPartial: true)
        let oversized = WorkspaceFileDocument(path: "big.md", text: String(repeating: "가", count: 50_000), isEditable: false)
        for document in [markdown, oversized] {
            guard case .sourceOnly = WorkspaceFilePreview.read(document, as: .markdown) else {
                return XCTFail("Large or partial Markdown must show source")
            }
        }
        let delimited = WorkspaceFileDocument(path: "report.CSV", text: "column\ncomplete\ncut", isPartial: true)
        guard case let .table(table) = WorkspaceFilePreview.read(delimited, as: .csv) else {
            return XCTFail("Expected a limited table")
        }
        XCTAssertEqual(table.rows, [["complete"]])
        XCTAssertEqual(table.notice, .limited)
    }

    @MainActor
    func testViewPreferenceIsPerFormatAndNeverReplacesDrafts() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "WorkspaceFilePreviewTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for file in ["first.MD", "second.mdown"] {
            try "# heading".write(to: root.appending(path: file), atomically: true, encoding: .utf8)
        }
        try "Name\noriginal".write(to: root.appending(path: "table.CSV"), atomically: true, encoding: .utf8)
        let original = WorkspaceFilesState(viewDefaults: defaults)
        original.open(.init(relativePath: "first.MD"), in: root)
        try await waitUntil { original.document?.path == "first.MD" }
        XCTAssertEqual(original.fileView, .preview)
        original.selectFileView(.source)
        original.edit("# draft")
        original.selectFileView(.preview)
        guard let document = original.document,
              case let .markdown(markdown) = WorkspaceFilePreview.read(document, as: .markdown),
              case let .heading(_, heading)? = markdown.blocks.first
        else { return XCTFail("Expected the draft heading") }
        XCTAssertEqual(heading.plainText, "draft")
        original.selectFileView(.source)
        XCTAssertTrue(original.isDirty)

        let reopened = WorkspaceFilesState(preferences: original.preferences, viewDefaults: defaults)
        reopened.restore(in: root)
        try await waitUntil { reopened.document?.path == "first.MD" }
        XCTAssertEqual(reopened.document?.text, "# draft")
        XCTAssertEqual(reopened.fileView, .source)
        reopened.open(.init(relativePath: "second.mdown"), in: root)
        try await waitUntil { reopened.document?.path == "second.mdown" }
        XCTAssertEqual(reopened.fileView, .source)
        reopened.open(.init(relativePath: "table.CSV"), in: root)
        try await waitUntil { reopened.document?.path == "table.CSV" }
        XCTAssertEqual(reopened.fileView, .preview)
        reopened.selectFileView(.source)
        reopened.edit("Name\nunsaved")
        reopened.selectFileView(.preview)
        guard let tableDocument = reopened.document,
              case let .table(table) = WorkspaceFilePreview.read(tableDocument, as: .csv)
        else { return XCTFail("Expected a table from the draft") }
        XCTAssertEqual(table.rows, [["unsaved"]])
        reopened.selectFileView(.source)
        XCTAssertTrue(reopened.isDirty)
        XCTAssertEqual(reopened.document?.text, "Name\nunsaved")
    }

    func testHostLinksResolveFromDocumentFolderWithoutLocalFiles() throws {
        let root = URL(filePath: "/host-only/task", directoryHint: .isDirectory)
        let folder = root.appending(path: "docs", directoryHint: .isDirectory)
        let link = try XCTUnwrap(URL(string: "../assets/example%20file.md#L10C3"))
        let target = try XCTUnwrap(WorkspaceMarkdownLinks.fileURL(link, relativeTo: folder))
        XCTAssertEqual(WorkspaceMarkdownLinks.hostLocation(target, in: root),
                       WorkspaceFileLocation(relativePath: "assets/example file.md", line: 10, column: 3))

        let image = try XCTUnwrap(TranscriptPictureTarget.linkURL("  ../assets/100% chart.png  "))
        let imageTarget = try XCTUnwrap(WorkspaceMarkdownLinks.fileURL(image, relativeTo: folder))
        XCTAssertEqual(WorkspaceMarkdownLinks.hostLocation(imageTarget, in: root).relativePath, "assets/100% chart.png")
    }
}
