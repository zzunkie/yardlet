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
        let oversized = WorkspaceFileDocument(path: "big.md", text: String(repeating: "가", count: 360_000), isEditable: false)
        let paragraph = WorkspaceFileDocument(path: "line.md", text: String(repeating: "word ", count: 24_000))
        for document in [markdown, oversized, paragraph] {
            guard case .sourceOnly = WorkspaceFilePreview.read(document, as: .markdown) else {
                return XCTFail("Partial, oversized or extreme Markdown must show source: \(document.path)")
            }
        }
        let delimited = WorkspaceFileDocument(path: "report.CSV", text: "column\ncomplete\ncut", isPartial: true)
        guard case let .table(table) = WorkspaceFilePreview.read(delimited, as: .csv) else {
            return XCTFail("Expected a limited table")
        }
        XCTAssertEqual(table.rows, [["complete"]])
        XCTAssertEqual(table.notice, .limited)
    }

    func testLongDocumentsPreviewAsEntriesLaidOutOnScreen() throws {
        let list = (1...100).map { "\($0). Item **\($0)** with a [link](notes.md)" }.joined(separator: "\n")
        let table = "| Name | Count |\n| --- | ---: |\n" + (1...100).map { "| **row \($0)** | \($0) |" }.joined(separator: "\n")
        let section = "## Section\n\nA paragraph of ordinary length that explains the section in a sentence or two.\n\n"
            + "- first point\n- second point\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\n```swift\nlet value = 1\n```\n\n"
        let long = String(repeating: section, count: 600 * 1_024 / section.utf8.count)
        for (name, source) in [("list.md", list), ("table.md", table), ("long.md", long)] {
            guard case let .markdown(file) = WorkspaceFilePreview.read(WorkspaceFileDocument(path: name, text: source), as: .markdown)
            else { return XCTFail("\(name) should preview") }
            switch name {
            case "list.md":
                XCTAssertEqual(file.entries.count, 9)
                guard case let .listItems(.orderedList(start, items, _), 0, 96, 100)? = file.entries.last else {
                    return XCTFail("Expected the list's last items")
                }
                XCTAssertEqual(start, 97)
                XCTAssertEqual(items.count, 4)
            case "table.md":
                guard case let .table(data, 0)? = file.entries.first else { return XCTFail("Expected a table view") }
                XCTAssertEqual(data.headers, ["Name", "Count"])
                XCTAssertEqual(data.rows.last, ["row 100", "100"])
            default:
                XCTAssertGreaterThan(source.utf8.count, 500 * 1_024)
                XCTAssertEqual(file.entries.count, file.document.blocks.count)
            }
        }
    }

    func testFrontMatterIsReadAsFieldsAndARuleIsNot() throws {
        let source = """
            ---\r
            title: "직접 도구 호출과 \\"코드 모드\\""\r
            slug: direct-tools # the address\r
            date: 2026-12-01\r
            keywords: [MCP, 'code mode', "tools, agents"]\r
            tags:\r
              - one\r
              - two\r
            description: >\r
              First line\r
              folded on.\r
            author:\r
              name: Ada\r
            ...\r
            # Heading\r
            """
        let split = try XCTUnwrap(WorkspaceFrontMatter.split(source))
        XCTAssertEqual(split.fields, [
            .init(key: "title", value: .text("직접 도구 호출과 \"코드 모드\"")),
            .init(key: "slug", value: .text("direct-tools")),
            .init(key: "date", value: .text("2026-12-01")),
            .init(key: "keywords", value: .list(["MCP", "code mode", "tools, agents"])),
            .init(key: "tags", value: .list(["one", "two"])),
            .init(key: "description", value: .text("First line folded on.")),
            .init(key: "author", value: .text("name: Ada"))
        ])
        guard case let .markdown(file) = WorkspaceFilePreview.read(WorkspaceFileDocument(path: "post.md", text: source), as: .markdown),
              case let .heading(1, heading)? = file.document.blocks.first
        else { return XCTFail("Expected the body's heading") }
        XCTAssertEqual(heading.plainText, "Heading")
        XCTAssertEqual(file.frontMatter.count, 7)

        let commented = try XCTUnwrap(WorkspaceFrontMatter.split(
            "\u{FEFF}---\ntitle: \"Hello\" # comment\nkeywords: [a, \"b \\\" c, d\"] # comment\nnote: plain # comment\n---\nBody"))
        XCTAssertEqual(commented.fields, [
            .init(key: "title", value: .text("Hello")),
            .init(key: "keywords", value: .list(["a", "b \" c, d"])),
            .init(key: "note", value: .text("plain"))
        ])
        XCTAssertEqual(commented.body, "Body")

        for document in ["---\n\nA paragraph after a rule.\n\n---\nMore", "---\n- a\n- b\n---", "---\ntitle: open", "text\n---\nkey: v\n---"] {
            XCTAssertNil(WorkspaceFrontMatter.split(document), document)
        }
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
              case let .heading(_, heading)? = markdown.document.blocks.first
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
