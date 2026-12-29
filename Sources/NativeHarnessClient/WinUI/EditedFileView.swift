import Foundation
import UWP
import WinUI

@MainActor
final class EditedFileView: FileTextView {
    private static let top = 12.0
    private static let mostMarks = 300

    let view = ScrollViewer()
    let editor: FileEditor
    var line: Int? {
        didSet {
            mark.visibility = .collapsed
            hasGoneToLine = false
        }
    }
    private var hasGoneToLine = false
    var column: Int?
    private let numbers: TextBlock
    private let mark = Border()
    private let marks = Grid()
    private var matches: FileMatches?
    private var currentMatch: Int?
    private var marked = 0..<0
    private var lines: Int
    private var wantsLine = false
    private var bookmark: FileReadingBookmark?
    private let keep: @MainActor (FileReadingBookmark) -> Void

    init(_ editor: FileEditor, path: String, bookmark: FileReadingBookmark?,
         keep: @escaping @MainActor (FileReadingBookmark) -> Void) {
        self.editor = editor
        self.bookmark = bookmark
        self.keep = keep
        lines = editor.lineCount
        numbers = SidePanelParts.code(Self.numbers(lines), tone: .tertiary)
        numbers.textAlignment = .right
        numbers.verticalAlignment = .top
        numbers.minWidth = 32
        marks.isHitTestVisible = false
        let text = Grid()
        text.children.append(marks)
        text.children.append(editor.box)
        let columns = ConversationStyle.row([numbers, text], spacing: 12)
        columns.padding = Thickness(left: 10, top: Self.top, right: 16, bottom: 12)
        mark.background = WindowsTheme.accent.brush
        mark.opacity = 0.18
        mark.verticalAlignment = .top
        mark.visibility = .collapsed
        let page = Grid()
        page.verticalAlignment = .top
        page.children.append(mark)
        page.children.append(columns)
        view.horizontalScrollBarVisibility = .auto
        view.horizontalScrollMode = .enabled
        view.verticalScrollBarVisibility = .auto
        view.bringIntoViewOnFocusChange = false
        view.content = page
        try? AutomationProperties.setName(view, path)
        FileLines.space(numbers)
        editor.onLines = { [weak self] in self?.count($0) }
        editor.box.sizeChanged.addHandler { [weak self] _, _ in
            self?.alignNumbers()
            self?.place()
            self?.drawMarks()
        }
        editor.box.loaded.addHandler { [weak self] _, _ in self?.place() }
        view.sizeChanged.addHandler { [weak self] _, _ in self?.place() }
        view.viewChanged.addHandler { [weak self] _, args in
            self?.followMarks()
            if args?.isIntermediate == false { self?.keepPlace() }
        }
        CodeFont.shared.follow(self) { [weak self] in self?.followFont() }
    }

    var isLoaded: Bool { editor.box.isLoaded }

    func comeBack(to bookmark: FileReadingBookmark?) { self.bookmark = bookmark }

    private static func numbers(_ count: Int) -> String {
        (1...max(1, count)).map(String.init).joined(separator: "\n")
    }

    private func followFont() {
        if bookmark == nil, !wantsLine { bookmark = here }
        mark.visibility = .collapsed
        CodeFont.shared.apply(to: numbers, size: 12)
        editor.applyFont()
        FileLines.space(numbers)
        try? view.updateLayout()
        place()
    }

    private func alignNumbers() {
        guard lineHeight > 0, abs(numbers.lineHeight - lineHeight) > 0.005 else { return }
        numbers.lineHeight = lineHeight
    }

    private func count(_ lines: Int) {
        self.lines = lines
        mark.visibility = .collapsed
        numbers.text = Self.numbers(lines)
    }

    private var lineHeight: Double { editor.box.actualHeight / Double(max(1, lines)) }

    private func keepPlace() {
        guard bookmark == nil, !wantsLine, let here else { return }
        keep(here)
    }

    private var here: FileReadingBookmark? {
        guard lineHeight > 0 else { return nil }
        let offset = max(0, view.verticalOffset - Self.top), line = Int(offset / lineHeight)
        return FileReadingBookmark(line: line + 1, lineOffset: offset - Double(line) * lineHeight,
                                   horizontalOffset: view.horizontalOffset)
    }

    func focus(line: Int?) {
        editor.focus(line: hasGoneToLine ? nil : line, column: column)
        if line != nil { hasGoneToLine = true }
    }

    var words: String { editor.current }
    var selected: Range<Int> { editor.selected }

    func select(_ range: Range<Int>) {
        editor.selected = range
        guard lineHeight > 0 else { return }
        let starts = editor.lineStarts, row = FileRows.first(in: starts.indices) { starts[$0] > range.lowerBound } - 1
        let x = 10 + numbers.actualWidth + 12 + (editor.frame(of: range).map { Double($0.x) } ?? 0)
        bringIntoView(x: x, y: Self.top + Double(row) * lineHeight, rowHeight: lineHeight, atThird: true)
    }

    func mark(_ matches: FileMatches?, current: Int?) {
        self.matches = matches
        currentMatch = current
        drawMarks()
    }

    private var linesInView: Range<Int> {
        let first = Int(max(0, view.verticalOffset - Self.top) / lineHeight)
        return min(first, lines - 1)..<min(lines, first + Int(max(600, view.viewportHeight) / lineHeight) + 2)
    }

    private func followMarks() {
        guard matches != nil, lineHeight > 0 else { return }
        let shown = linesInView
        if shown.lowerBound < marked.lowerBound || shown.upperBound > marked.upperBound { drawMarks() }
    }

    private func drawMarks() {
        if marks.children.size > 0 { marks.children.clear() }
        guard let matches, lineHeight > 0, editor.lineStarts.count == lines else { return }
        let starts = editor.lineStarts, shown = linesInView
        marked = max(0, shown.lowerBound - 20)..<min(lines, shown.upperBound + 20)
        let end = marked.upperBound < lines ? starts[marked.upperBound] : editor.current.utf16.count
        for index in matches.indices(in: starts[marked.lowerBound]..<end).prefix(Self.mostMarks) {
            let range = matches.range(index)
            guard let frame = editor.frame(of: range) else { continue }
            let row = FileRows.first(in: marked) { starts[$0] > range.lowerBound } - 1, match = Border()
            match.background = (index == currentMatch ? FindableTexts.activeMatch : FindableTexts.match).brush
            match.horizontalAlignment = .left
            match.verticalAlignment = .top
            match.width = Double(frame.width)
            match.height = lineHeight
            match.margin = Thickness(left: Double(frame.x), top: Double(row) * lineHeight, right: 0, bottom: 0)
            marks.children.append(match)
        }
    }

    func showLine() {
        wantsLine = line != nil
        place()
    }

    private func place() {
        guard isLoaded, editor.box.actualHeight > 0, view.actualHeight > 0 else { return }
        let height = lineHeight, bookmark = bookmark
        self.bookmark = nil
        guard wantsLine, let line else {
            guard let bookmark else { return }
            let top = Self.top + Double(min(bookmark.line, lines) - 1) * height + bookmark.lineOffset
            _ = try? view.changeView(bookmark.horizontalOffset, top, nil, true)
            return
        }
        wantsLine = false
        let top = Self.top + Double(min(max(1, line), lines) - 1) * height
        mark.height = height
        mark.margin = Thickness(left: 0, top: top, right: 0, bottom: 0)
        mark.visibility = .visible
        _ = try? view.changeView(nil, max(0, top - view.actualHeight / 3), nil, true)
    }
}
