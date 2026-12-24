import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WorkspaceFileReaderTests: XCTestCase {
    private final class Switches: @unchecked Sendable { var count = 0 }
    private let switches = Switches()
    private var observer: NSObjectProtocol?

    override func setUp() async throws {
        let switches = switches
        observer = NotificationCenter.default.addObserver(
            forName: NSTextView.willSwitchToNSLayoutManagerNotification, object: nil, queue: nil
        ) { notification in
            if notification.object is WorkspaceFileTextView { switches.count += 1 }
        }
    }

    override func tearDown() async throws {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        XCTAssertEqual(switches.count, 0, "Something asked the reader for TextKit 1")
    }

    private func reader(_ document: WorkspaceFileDocument, bookmark: FileReadingBookmark = .init(),
                        location: WorkspaceFileLocation? = nil, onBookmark: @escaping (FileReadingBookmark) -> Void = { _ in },
                        onEdit: ((String) -> Void)? = nil) -> WindowlessRender.Host<WorkspaceFileReader> {
        let host = WindowlessRender.Host(WorkspaceFileReader(
            document: document, bookmark: bookmark, location: location, navigationID: UUID(), fontSize: 12, focus: nil,
            onBookmark: onBookmark, onNavigated: { _ in }, onEdit: onEdit), size: NSSize(width: 640, height: 420))
        host.settle(passes: 4)
        return host
    }

    private func textView(in host: WindowlessRender.Host<WorkspaceFileReader>) throws -> WorkspaceFileTextView {
        func find(_ view: NSView) -> WorkspaceFileTextView? {
            if let text = view as? WorkspaceFileTextView { return text }
            return view.subviews.lazy.compactMap(find).first
        }
        return try XCTUnwrap(find(host.hosting))
    }

    func testAFarReadingPositionOpensOnItsLine() throws {
        let text = (1...60_000).map { "line \($0) " + String(repeating: "x", count: $0 % 90) }.joined(separator: "\n") + "\n"
        let document = WorkspaceFileDocument(path: "notes.txt", text: text)
        let host = reader(document, bookmark: .init(line: 41_234, lineOffset: 0, horizontalOffset: 0))
        defer { host.close() }
        let view = try textView(in: host)
        XCTAssertNotNil(view.textLayoutManager)
        let top = try XCTUnwrap(view.enclosingScrollView?.contentView.bounds.minY)
        let shown = try XCTUnwrap(view.line(atY: top))
        XCTAssertEqual(document.line(atUTF16Offset: shown.offset), 41_234)
        var numbered: [Int] = []
        view.enumerateLines(in: try XCTUnwrap(view.enclosingScrollView?.contentView.bounds)) { offset, _ in
            numbered.append(document.line(atUTF16Offset: offset))
        }
        XCTAssertEqual(numbered.first, 41_234)
        XCTAssertEqual(numbered, Array(41_234..<(41_234 + numbered.count)))

        let end = reader(document, location: .init(relativePath: "notes.txt", line: 60_001))
        defer { end.close() }
        let last = try textView(in: end)
        var lines: [Int] = []
        last.enumerateLines(in: try XCTUnwrap(last.enclosingScrollView?.contentView.bounds)) { offset, _ in
            lines.append(document.line(atUTF16Offset: offset))
        }
        XCTAssertEqual(lines.last, 60_001)
        XCTAssertEqual(last.selectedRange(), NSRange(location: document.utf16Length, length: 0))
    }

    func testAReadOnlyFileMovesItsWindowWithTheReader() throws {
        let text = (1...300_000).map { "line \($0)" }.joined(separator: "\n") + "\n"
        let document = WorkspaceFileDocument(path: "big.log", text: text, isEditable: false)
        var kept: FileReadingBookmark?
        let host = reader(document, bookmark: .init(line: 250_000, lineOffset: 0, horizontalOffset: 0), onBookmark: { kept = $0 })
        defer { host.close() }
        let view = try textView(in: host)
        let clip = try XCTUnwrap(view.enclosingScrollView?.contentView)
        XCTAssertLessThan(try XCTUnwrap(view.textStorage?.length), text.utf16.count / 20, "Only a window is in the text storage")
        XCTAssertEqual(view.documentLength, document.utf16Length)
        func shownLines() -> [Int] {
            var lines: [Int] = []
            view.enumerateLines(in: clip.bounds) { offset, top in
                if top >= clip.bounds.minY { lines.append(document.line(atUTF16Offset: offset)) }
            }
            return lines
        }
        XCTAssertEqual(shownLines().first, 250_000)
        let top = try XCTUnwrap(view.line(atY: clip.bounds.minY))
        XCTAssertEqual(document.line(atUTF16Offset: top.offset), 250_000)

        let laid = try XCTUnwrap(view.textLayoutManager?.textLayoutFragment(for: CGPoint(x: 0, y: clip.bounds.minY - view.textContainerOrigin.y + 2)))
        let content = try XCTUnwrap(view.textLayoutManager?.textContentManager)
        let offset = content.offset(from: content.documentRange.location, to: laid.rangeInElement.location)
        XCTAssertEqual((view.string as NSString).substring(with: NSRange(location: offset, length: 11)), "line 250000")

        view.scrollToEndOfDocument(nil)
        host.settle(passes: 2)
        XCTAssertEqual(shownLines().last, 300_001)
        XCTAssertEqual(kept?.line, document.line(atUTF16Offset: try XCTUnwrap(view.line(atY: clip.bounds.minY)).offset))
        view.scrollToBeginningOfDocument(nil)
        host.settle(passes: 2)
        XCTAssertEqual(shownLines().first, 1)

        let link = reader(document, location: .init(relativePath: "big.log", line: 123_456))
        defer { link.close() }
        let linked = try textView(in: link)
        let pasteboard = NSPasteboard(name: .init("WorkspaceFileReaderTests.\(UUID().uuidString)"))
        pasteboard.clearContents()
        XCTAssertTrue(linked.writeSelection(to: pasteboard, types: linked.writablePasteboardTypes))
        XCTAssertEqual(pasteboard.string(forType: .string), "line 123456\n")
        pasteboard.releaseGlobally()
    }

    func testALinkWithAColumnPutsTheCaretThereAndSelectsTheLineOfAReadOnlyFile() throws {
        let text = "one\ntwo\nthree\nfour\n", place = WorkspaceFileLocation(relativePath: "notes.txt", line: 3, column: 2)
        let editable = reader(WorkspaceFileDocument(path: "notes.txt", text: text), location: place, onEdit: { _ in })
        defer { editable.close() }
        XCTAssertEqual(try textView(in: editable).selectedRange(), NSRange(location: 9, length: 0))
        let readOnly = reader(WorkspaceFileDocument(path: "notes.txt", text: text, isEditable: false), location: place)
        defer { readOnly.close() }
        XCTAssertEqual(try textView(in: readOnly).selectedRange(), NSRange(location: 8, length: 6))
    }

    func testScrollingKeepsTheLineAtTheTop() throws {
        let text = (1...5_000).map { "line \($0)" }.joined(separator: "\n")
        let document = WorkspaceFileDocument(path: "notes.txt", text: text)
        var kept: FileReadingBookmark?
        let host = reader(document, onBookmark: { kept = $0 })
        defer { host.close() }
        let view = try textView(in: host)
        let clip = try XCTUnwrap(view.enclosingScrollView?.contentView)
        let target = try XCTUnwrap(view.lineTop(atUTF16Offset: document.lineStarts[2_999]))
        clip.scroll(to: NSPoint(x: 0, y: target + 5))
        view.enclosingScrollView?.reflectScrolledClipView(clip)
        host.settle(passes: 2)
        XCTAssertEqual(kept?.line, 3_000)
        XCTAssertEqual(try XCTUnwrap(kept?.lineOffset), 5, accuracy: 0.5)
    }

    func testALongLastLineWithoutALineBreakGetsOneThatIsNeverSelectedOrEdited() throws {
        let text = String(repeating: "x", count: 5_000)
        let document = WorkspaceFileDocument(path: "bundle.min.js", text: text)
        var edits: [String] = []
        let host = reader(document, onEdit: { edits.append($0) })
        defer { host.close() }
        let view = try textView(in: host)
        XCTAssertEqual(view.textStorage?.length, 5_001)
        XCTAssertEqual(view.documentLength, 5_000)
        XCTAssertEqual(view.documentText, text)
        view.selectAll(nil)
        XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 5_000))

        view.setSelectedRange(NSRange(location: 5_001, length: 0))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 5_000, length: 0))
        view.insertText("y", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(edits.last, text + "y")
        view.deleteForward(nil)
        XCTAssertEqual(view.documentText, text + "y", "The added line break stays")
        XCTAssertEqual(view.textStorage?.length, 5_002)

        XCTAssertTrue(view.allowsUndo)
        XCTAssertFalse(view.isAutomaticQuoteSubstitutionEnabled)
        XCTAssertFalse(view.isAutomaticDashSubstitutionEnabled)
        XCTAssertFalse(view.isAutomaticTextReplacementEnabled)
        XCTAssertTrue(view.usesFindBar)
        XCTAssertTrue(TextFinderRouting.textWithFindBar(from: view) === view)
        let undo = try XCTUnwrap(view.undoManager)
        undo.removeAllActions()
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.insertText("\"z\"", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(view.documentText, "\"z\"" + text + "y")
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(view.documentText, text + "y")
        undo.redo()
        XCTAssertEqual(edits.last, "\"z\"" + text + "y")

        for short in ["let a = 1", String(repeating: "x", count: 5_000) + "\n"] {
            let plain = reader(WorkspaceFileDocument(path: "a.swift", text: short))
            defer { plain.close() }
            XCTAssertEqual(try textView(in: plain).textStorage?.string, short)
        }
    }

    private func color(at offset: Int, in view: WorkspaceFileTextView) -> NSColor? {
        view.textStorage?.attribute(.foregroundColor, at: offset, effectiveRange: nil) as? NSColor
    }

    func testColorsFollowAnEditUntilNewOnesArrive() throws {
        let document = WorkspaceFileDocument(path: "a.swift", text: "let a = \"b\"\n")
        let host = reader(document, onEdit: { _ in })
        defer { host.close() }
        let view = try textView(in: host)
        XCTAssertEqual(color(at: 0, in: view), .systemPurple)
        XCTAssertEqual(color(at: 9, in: view), .systemGreen)
        XCTAssertEqual(color(at: 4, in: view), .labelColor)

        view.setSelectedRange(NSRange(location: 4, length: 0))
        view.insertText("bb", replacementRange: NSRange(location: NSNotFound, length: 0))
        host.settle(passes: 2)
        XCTAssertEqual(color(at: 11, in: view), .systemGreen)
        XCTAssertEqual(color(at: 0, in: view), .systemPurple)

        let selection = NSRange(location: 2, length: 3)
        view.setSelectedRange(selection)
        let recolored = WorkspaceFileDocument(id: document.id, path: "a.swift", text: view.documentText)
            .highlighted([.init(range: NSRange(location: 0, length: 3), kind: .comment)])
        host.hosting.rootView = WorkspaceFileReader(
            document: recolored, bookmark: .init(), location: nil, navigationID: UUID(), fontSize: 12, focus: nil,
            onBookmark: { _ in }, onNavigated: { _ in })
        host.settle(passes: 2)
        XCTAssertEqual(color(at: 0, in: view), .secondaryLabelColor)
        XCTAssertEqual(color(at: 11, in: view), .labelColor)
        XCTAssertEqual(view.documentText, "let bba = \"b\"\n")
        XCTAssertEqual(view.selectedRange(), selection)
    }

    func testOnlyTheLinesInViewAreColoredUntilTheyComeIntoView() throws {
        let text = String(repeating: "let value = \"text\" // note\n", count: 40_000)
        for editable in [true, false] {
            let document = WorkspaceFileDocument(path: "a.swift", text: text, isEditable: editable)
            XCTAssertFalse(document.tokens.isEmpty)
            let host = reader(document)
            defer { host.close() }
            let view = try textView(in: host)
            let lastLine = document.lineStarts[document.lineStarts.count - 2]
            XCTAssertEqual(color(at: 0, in: view), .systemPurple)
            XCTAssertEqual(color(at: lastLine, in: view), .labelColor, "A line far below is not colored yet")

            let clip = try XCTUnwrap(view.enclosingScrollView?.contentView)
            clip.scroll(to: NSPoint(x: 0, y: try XCTUnwrap(view.lineTop(atUTF16Offset: lastLine)) - 100))
            view.enclosingScrollView?.reflectScrolledClipView(clip)
            host.settle(passes: 2)
            XCTAssertEqual(color(at: lastLine, in: view), .systemPurple)
            XCTAssertEqual(color(at: lastLine + 13, in: view), .systemGreen)
        }
    }

    private func rows(in view: WorkspaceFileTextView, from offset: Int = 0, limit: Int = .max) throws -> [(range: NSRange, top: CGFloat)] {
        let layout = try XCTUnwrap(view.textLayoutManager), content = try XCTUnwrap(layout.textContentManager)
        let start = content.documentRange.location
        var rows: [(range: NSRange, top: CGFloat)] = []
        layout.enumerateTextLayoutFragments(from: content.location(start, offsetBy: offset), options: [.ensuresLayout]) { fragment in
            let lower = content.offset(from: start, to: fragment.rangeInElement.location)
            let upper = content.offset(from: start, to: fragment.rangeInElement.endLocation)
            rows.append((NSRange(location: lower, length: upper - lower), fragment.layoutFragmentFrame.minY))
            return rows.count < limit
        }
        return rows
    }

    private func viewportLength(of view: WorkspaceFileTextView) throws -> Int {
        let layout = try XCTUnwrap(view.textLayoutManager), content = try XCTUnwrap(layout.textContentManager)
        let range = try XCTUnwrap(layout.textViewportLayoutController.viewportRange)
        return content.offset(from: range.location, to: range.endLocation)
    }

    private func longLine(units: Int) -> String {
        let record = "{\"name\":\"렌더 파일 값 👩‍💻\",\"count\":42},"
        return "[" + String(repeating: record, count: units / record.utf16.count) + "0]"
    }

    func testAVeryLongLineIsLaidOutOnlyWhereItIsInView() throws {
        let line = longLine(units: 1_000_000)
        for editable in [true, false] {
            let document = WorkspaceFileDocument(path: "bundle.json", text: "[]\n" + line + "\nend\n", isEditable: editable)
            let host = reader(document, onEdit: { _ in })
            defer { host.close() }
            let view = try textView(in: host)
            let clip = try XCTUnwrap(view.enclosingScrollView?.contentView)
            XCTAssertLessThan(try viewportLength(of: view), 100 * FoldedLines.rowUnits)
            XCTAssertEqual(color(at: 4 + 3, in: view), .systemGreen)
            let farString = (document.text as NSString).range(of: "\"name\"", range: NSRange(location: 800_000, length: 200)).location
            XCTAssertEqual(color(at: farString, in: view), .labelColor, "A row far below is not colored yet")

            view.setSelectedRange(NSRange(location: 500_000, length: 0))
            if editable {
                view.insertText("y", replacementRange: NSRange(location: NSNotFound, length: 0))
                XCTAssertEqual(view.documentLength, document.utf16Length + 1)
            }
            view.scrollRangeToVisible(view.selectedRange())
            host.settle(passes: 2)
            XCTAssertGreaterThan(clip.bounds.minY, 0)
            XCTAssertLessThan(try viewportLength(of: view), 100 * FoldedLines.rowUnits)
        }
    }

    func testALongLineFoldsIntoRowsThatFollowItsEdits() throws {
        let text = "first\n" + longLine(units: 6_000) + "\n" + String(repeating: "x", count: FoldedLines.rowUnits - 1) + "\nlast\n"
        let host = reader(WorkspaceFileDocument(path: "a.json", text: text), onEdit: { _ in })
        defer { host.close() }
        let view = try textView(in: host)

        func check(_ step: String) throws {
            let string = view.string as NSString
            var expected: [Int] = []
            var location = 0
            while location < string.length {
                let line = string.paragraphRange(for: NSRange(location: location, length: 0))
                expected += FoldedLines.rowStarts(in: string, line: line)
                location = NSMaxRange(line)
            }
            let rows = try rows(in: view)
            XCTAssertEqual(rows.map(\.range.location), expected, step)
            XCTAssertEqual(rows.reduce(0) { $0 + $1.range.length }, string.length, step)
            for (row, next) in zip(rows, rows.dropFirst()) { XCTAssertGreaterThan(next.top, row.top, step) }
            for row in rows {
                XCTAssertEqual(string.rangeOfComposedCharacterSequence(at: row.range.location).location, row.range.location, step)
            }
        }

        try check("open")
        let undo = try XCTUnwrap(view.undoManager)
        undo.removeAllActions()
        for (step, range, replacement) in [("type", NSRange(location: 20, length: 0), "abc"),
                                           ("split", NSRange(location: 2_500, length: 0), "\n"),
                                           ("join", NSRange(location: 2_500, length: 1), ""),
                                           ("delete", NSRange(location: 1_200, length: 2_300), ""),
                                           ("join lines", NSRange(location: 5, length: 1), ""),
                                           ("paste", NSRange(location: 3, length: 0), longLine(units: 3_000))] {
            view.insertText(replacement, replacementRange: range)
            host.settle(passes: 1)
            try check(step)
        }
        while undo.canUndo { undo.undo() }
        host.settle(passes: 1)
        try check("undo")
        XCTAssertEqual(view.documentText, text)

        view.setSelectedRange(NSRange(location: 3_000, length: 0))
        view.selectParagraph(nil)
        XCTAssertEqual(view.selectedRange(), (text as NSString).paragraphRange(for: NSRange(location: 3_000, length: 0)))
        view.setSelectedRange(NSRange(location: 3_000, length: 0))
        view.moveDown(nil)
        XCTAssertEqual(view.selectedRange().location, 4_000, accuracy: 40)
    }

    func testAFoldedLineKeepsItsNumberAndReadingPosition() throws {
        let text = "first\n" + longLine(units: 300_000) + "\n" + (3...200).map { "line \($0)" }.joined(separator: "\n") + "\n"
        for editable in [true, false] {
            let document = WorkspaceFileDocument(path: "a.log", text: text, isPartial: !editable, isEditable: editable)
            var kept: FileReadingBookmark?
            let host = reader(document, onBookmark: { kept = $0 })
            defer { host.close() }
            let view = try textView(in: host)
            let clip = try XCTUnwrap(view.enclosingScrollView?.contentView)
            func numbers() -> [Int] {
                var numbers: [Int] = []
                view.enumerateLines(in: clip.bounds) { offset, _ in numbers.append(document.line(atUTF16Offset: offset)) }
                return numbers
            }
            XCTAssertEqual(numbers(), [1, 2])

            let top = try XCTUnwrap(view.lineTop(atUTF16Offset: 150_000))
            clip.scroll(to: NSPoint(x: 0, y: top + 4))
            view.enclosingScrollView?.reflectScrolledClipView(clip)
            host.settle(passes: 2)
            XCTAssertEqual(numbers(), [])
            let bookmark = try XCTUnwrap(kept)
            XCTAssertEqual(bookmark.line, 2)
            XCTAssertGreaterThan(bookmark.lineOffset, 1_500)

            let again = reader(document, bookmark: bookmark)
            defer { again.close() }
            let reopened = try textView(in: again)
            XCTAssertEqual(try XCTUnwrap(reopened.enclosingScrollView?.contentView.bounds.minY), clip.bounds.minY, accuracy: 1)

            let link = reader(document, location: .init(relativePath: "a.log", line: 150))
            defer { link.close() }
            let linked = try textView(in: link)
            let first = try XCTUnwrap(linked.line(atY: try XCTUnwrap(linked.enclosingScrollView?.contentView.bounds.minY)))
            XCTAssertEqual(document.line(atUTF16Offset: first.offset), 150)
        }
    }

    func testAClosedReaderLetsItsTextGoWhileItsTextViewRemains() async throws {
        for editable in [true, false] {
            weak var backing: NSString?
            weak var storage: FoldedLineContentStorage?
            weak var text: NSTextStorage?
            weak var layout: NSTextLayoutManager?
            weak var container: WorkspaceFileContainer?
            var kept: WorkspaceFileTextView?
            autoreleasepool {
                let view = WorkspaceFileTextView.make()
                let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
                scroll.documentView = view
                let holder = WorkspaceFileContainer(scroll: scroll)
                holder.frame = scroll.frame
                let source = NSString(string: longLine(units: 20_000))
                view.show(WorkspaceFileDocument(path: "a.json", text: source as String, isPartial: !editable, isEditable: editable),
                          font: .monospacedSystemFont(ofSize: 12, weight: .regular))
                holder.layoutSubtreeIfNeeded()
                view.layoutSubtreeIfNeeded()
                backing = source
                storage = view.textContentStorage as? FoldedLineContentStorage
                text = view.textStorage
                layout = view.textLayoutManager
                container = holder
                kept = view
                XCTAssertNotNil(storage)
                XCTAssertNotNil(text)
                XCTAssertNotNil(layout)
            }
            try await waitUntil { container == nil && storage == nil && text == nil && layout == nil && backing == nil }
            XCTAssertNil(container)
            XCTAssertNil(storage)
            XCTAssertNil(text)
            XCTAssertNil(layout)
            XCTAssertNil(backing)
            XCTAssertNotNil(kept)
            kept = nil
        }
    }

    func testRowsKeepTheirParagraphsHoweverManyAreLaidOut() throws {
        let line = longLine(units: 700_000)
        let host = reader(WorkspaceFileDocument(path: "a.json", text: line + "\nend\n"), onEdit: { _ in })
        defer { host.close() }
        let view = try textView(in: host)
        let layout = try XCTUnwrap(view.textLayoutManager), content = try XCTUnwrap(layout.textContentManager)
        view.setSelectedRange(NSRange(location: 10, length: 20))
        final class Held { weak var element: NSTextElement?; init(_ element: NSTextElement?) { self.element = element } }
        var held: [Held] = []
        autoreleasepool {
            _ = layout.enumerateTextLayoutFragments(from: content.documentRange.location, options: [.ensuresLayout]) {
                held.append(Held($0.textElement))
                return true
            }
            view.scrollToEndOfDocument(nil)
            host.settle(passes: 2)
            view.scrollToBeginningOfDocument(nil)
            host.settle(passes: 2)
        }
        XCTAssertGreaterThan(held.count, 650)
        XCTAssertEqual(held.dropLast(50).filter { $0.element == nil }.count, 0, "A row not edited keeps its paragraph")
        _ = layout.enumerateTextLayoutFragments(from: content.documentRange.location, options: []) { fragment in
            XCTAssertNotNil(fragment.textElement)
            return true
        }
        let first = try XCTUnwrap(layout.textLayoutFragment(for: content.documentRange.location))
        let paragraph = try XCTUnwrap(first.textElement as? NSTextParagraph)
        XCTAssertEqual(paragraph.attributedString.string, (line as NSString).substring(to: paragraph.attributedString.length))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 10, length: 20))

        for (step, range, replacement) in [("grow", NSRange(location: 100_500, length: 0), String(repeating: "q", count: 2_300)),
                                           ("shrink", NSRange(location: 200_000, length: 50_000), "")] {
            view.insertText(replacement, replacementRange: range)
            host.settle(passes: 1)
            for (place, offset) in [("end", view.documentLength - 2), ("top", 0)] {
                view.scrollRangeToVisible(NSRange(location: offset, length: 0))
                host.settle(passes: 3)
                let viewport = try XCTUnwrap(layout.textViewportLayoutController.viewportRange, "\(step) \(place)")
                let lower = content.offset(from: content.documentRange.location, to: viewport.location)
                let upper = lower + (try viewportLength(of: view))
                XCTAssertTrue((lower..<upper).contains(offset), "\(step) \(place)")
                let shown = try rows(in: view, from: lower, limit: 20).filter { $0.range.location < upper }
                for (row, next) in zip(shown, shown.dropFirst()) {
                    XCTAssertEqual(next.top - row.top, 15, accuracy: 0.5, "\(step) \(place)")
                }
            }
        }
    }

    func testAnEditAtARowsEdgeLaysOutTheRowBeforeItAgain() {
        let unit = FoldedLines.rowUnits
        let text = String(repeating: "x", count: 3 * unit + 500) + "\nnext\nlast\n"
        let nextLine = 3 * unit + 501
        let accent = String(repeating: "x", count: unit - 1) + "e\u{0301}" + String(repeating: "y", count: 500) + "\n"
        let family = String(repeating: "x", count: unit - 2) + "👩\u{200D}💻" + String(repeating: "y", count: 500) + "\n"
        for (name, text, offset, removed, replacement) in [
            ("row's edge", text, unit, 0, "z"), ("second row's edge", text, 2 * unit, 0, "z"), ("next line", text, nextLine, 0, "z"),
            ("line break before the next line", text, nextLine, 0, "\n"), ("next line removed", text, nextLine, 5, ""),
            ("inside a row", text, unit + 500, 0, "z"), ("accent across the edge", accent, unit, 1, ""),
            ("joined emoji across the edge", family, unit, 1, "")
        ] {
            let storage = FoldedLineContentStorage(), layout = NSTextLayoutManager()
            let container = NSTextContainer(size: NSSize(width: 1e7, height: 1e7))
            layout.textContainer = container
            storage.addTextLayoutManager(layout)
            storage.primaryTextLayoutManager = layout
            let start = storage.documentRange.location
            var held: [NSTextLayoutFragment] = []
            autoreleasepool {
                storage.textStorage?.setAttributedString(NSAttributedString(string: text))
                _ = layout.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) {
                    held.append($0)
                    return true
                }
            }
            XCTAssertEqual(held.first?.state, .layoutAvailable)
            autoreleasepool {
                storage.performEditingTransaction {
                    storage.textStorage?.replaceCharacters(in: NSRange(location: offset, length: removed), with: replacement)
                }
            }
            XCTAssertEqual(held.filter { $0.textElement == nil && $0.state == .layoutAvailable }.count, 0, name)
            for fragment in held where fragment.state == .layoutAvailable {
                let lower = storage.offset(from: start, to: fragment.rangeInElement.location)
                let upper = storage.offset(from: start, to: fragment.rangeInElement.endLocation)
                guard lower < upper else { continue }
                XCTAssertEqual(storage.row(at: lower)?.range, NSRange(location: lower, length: upper - lower), name)
            }
            var end = 0
            _ = layout.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
                XCTAssertNotNil(fragment.textElement, name)
                XCTAssertEqual(storage.offset(from: start, to: fragment.rangeInElement.location), end, name)
                end = storage.offset(from: start, to: fragment.rangeInElement.endLocation)
                return true
            }
            XCTAssertEqual(end, storage.textStorage?.length, name)
        }
    }

    func testRowsAreEnumeratedInTheOrderTheSystemStorageEnumeratesParagraphs() throws {
        func starts(in storage: NSTextContentStorage, from offset: Int, options: NSTextContentManager.EnumerationOptions) -> [Int] {
            let start = storage.documentRange.location
            var starts: [Int] = []
            _ = storage.enumerateTextElements(from: storage.location(start, offsetBy: offset), options: options) { element in
                if let range = element.elementRange { starts.append(storage.offset(from: start, to: range.location)) }
                return true
            }
            return starts
        }
        let system = NSTextContentStorage(), folded = FoldedLineContentStorage()
        let unit = FoldedLines.rowUnits
        for (name, foldedText, systemText) in [
            ("short lines", "aaaa\nbbbb\ncccc\n", "aaaa\nbbbb\ncccc\n"),
            ("rows", String(repeating: "a", count: 3 * unit) + "\n",
             (0..<2).map { _ in String(repeating: "a", count: unit - 1) + "\n" }.joined() + String(repeating: "a", count: unit) + "\n")
        ] {
            system.textStorage?.setAttributedString(NSAttributedString(string: systemText))
            folded.textStorage?.setAttributedString(NSAttributedString(string: foldedText))
            let length = foldedText.utf16.count
            for offset in Set([0, 2, 5, 7, 12, unit, unit + 500, 2 * unit, 2 * unit + 1, length]) where offset <= length {
                for options in [NSTextContentManager.EnumerationOptions(), .reverse] {
                    XCTAssertEqual(starts(in: folded, from: offset, options: options), starts(in: system, from: offset, options: options),
                                   "\(name) from \(offset), reverse: \(options.contains(.reverse))")
                }
            }
        }
    }

    func testARowNeverStartsInsideASurrogatePair() {
        for lead in ["", "a"] {
            let text = (lead + "👩" + String(repeating: "\u{200D}👩", count: 1_200)) as NSString
            let starts = FoldedLines.rowStarts(in: text, line: NSRange(location: 0, length: text.length))
            XCTAssertGreaterThan(starts.count, 3)
            for start in starts { XCTAssertFalse(UTF16.isTrailSurrogate(text.character(at: start)), "\(start)") }
        }
    }

    func testAWindowedFileHasTheRowsItsParagraphsAreLaidOutIn() throws {
        let unit = FoldedLines.rowUnits
        func run(_ letter: String, _ count: Int) -> String { String(repeating: letter, count: count) }
        let edge = run("a", unit) + "\r" + run("b", 5 * unit) + "\n"
        XCTAssertEqual(FoldedLines.rowStarts(in: edge as NSString, paragraphStarts: WorkspaceFileDocument(path: "a.log", text: edge).paragraphStarts),
                       [0] + (0..<5).map { unit + 1 + $0 * unit } + [edge.utf16.count])

        let mixed = ["\r", "\u{2029}", "\r\n"].map { separator in
            run("a", unit) + separator + run("b", 2 * unit + 300) + separator + "c" + separator + run("d", unit - 1) + separator + run("e", 1_500)
        }.joined(separator: "\n")
        for (name, text) in [("edge", edge), ("mixed", mixed), ("ends in a return", mixed + "\r"), ("ends in a line break", mixed + "\n"),
                             ("only line breaks", "a\n\n" + run("b", 3_000) + "\n"),
                             ("only returns with line breaks", "a\r\n\r\n" + run("b", 3_000) + "\r\n")] {
            let document = WorkspaceFileDocument(path: "a.log", text: text, isPartial: true)
            let host = reader(document)
            defer { host.close() }
            let view = try textView(in: host)
            var paragraphs = [0]
            while let last = paragraphs.last, last < text.utf16.count {
                let paragraph = (text as NSString).paragraphRange(for: NSRange(location: last, length: 0))
                paragraphs.append(NSMaxRange(paragraph))
            }
            XCTAssertEqual(document.paragraphStarts.filter { $0 < text.utf16.count }, Array(paragraphs.dropLast()), name)
            let laidOut = try rows(in: view).map(\.range.location)
            let starts = FoldedLines.rowStarts(in: text as NSString, paragraphStarts: document.paragraphStarts)
            XCTAssertEqual(starts.filter { $0 < text.utf16.count }, laidOut.filter { $0 < text.utf16.count }, name)
            let layout = try XCTUnwrap(view.textLayoutManager)
            XCTAssertEqual(layout.usageBoundsForTextContainer.height / CGFloat(starts.count), 15, accuracy: 1, name)
            XCTAssertGreaterThanOrEqual(view.frame.height, layout.usageBoundsForTextContainer.height, name)
        }
    }
}
