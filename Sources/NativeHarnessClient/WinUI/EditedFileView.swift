import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class EditedFileView: FileTextView {
    private static let top = 6.0
    private static let bottom = 12.0
    private static let spareLines = 40
    private static let fewSpareLines = 10
    private static let mostMarks = 1000
    private static let holdsFor: TimeInterval = 0.5

    private struct Aim {
        var x, y: Double
    }

    private struct Place {
        var x, y, width, height: Double

        func shows(_ caret: WindowsFoundation.Rect) -> Bool {
            Double(caret.x) >= x && Double(caret.x) <= x + width
                && Double(caret.y) + Double(caret.height) > y && Double(caret.y) < y + height
        }
    }

    let element: FrameworkElement
    let editor: FileEditor
    private(set) var scroller: ScrollViewer?
    var line: Int? {
        didSet {
            mark.visibility = .collapsed
            hasGoneToLine = false
        }
    }
    private var hasGoneToLine = false
    var column: Int?
    private let numbers = SidePanelParts.code("", tone: .tertiary)
    private let gutter = StackPanel()
    private let behind = StackPanel()
    private let across = StackPanel()
    private let mark = Border()
    private var markedRow = 0
    private let marks = Grid()
    private var matches: FileMatches?
    private var currentMatch: Int?
    private var numbered = 0..<0
    private var marked = 0..<0
    private var lines: Int
    private var lineHeight = 0.0
    private var wantsLine = false
    private var bookmark: FileReadingBookmark?
    private var seen: Place?
    private var aim: Aim?
    private var held: (place: Place, caret: Int, until: Date)?
    private let keep: @MainActor (FileReadingBookmark) -> Void

    init(_ editor: FileEditor, path: String, bookmark: FileReadingBookmark?,
         keep: @escaping @MainActor (FileReadingBookmark) -> Void) {
        self.editor = editor
        self.bookmark = bookmark
        self.keep = keep
        lines = editor.lineCount
        numbers.textAlignment = .right
        numbers.verticalAlignment = .top
        gutter.children.append(numbers)
        marks.isHitTestVisible = false
        let row = StackPanel(), text = Grid()
        row.orientation = .horizontal
        row.children.append(marks)
        behind.children.append(row)
        mark.background = WindowsTheme.accent.brush
        mark.opacity = 0.18
        mark.visibility = .collapsed
        across.children.append(mark)
        for layer in [behind, across] { layer.isHitTestVisible = false }
        for layer in [gutter, behind, across] {
            layer.margin = Thickness(left: 0, top: Self.top, right: 0, bottom: Self.bottom)
        }
        editor.box.padding = Thickness(left: 0, top: Self.top, right: 16, bottom: Self.bottom)
        text.children.append(behind)
        text.children.append(editor.box)
        let columns = ConversationStyle.marked(gutter, text, spacing: 12), view = Grid()
        gutter.verticalAlignment = .stretch
        columns.padding = Thickness(left: 10, top: 0, right: 0, bottom: 0)
        columns.background = ConversationStyle.clear.brush
        view.children.append(across)
        view.children.append(columns)
        element = view
        text.sizeChanged.addHandler { [weak self] _, args in Self.cut(self?.behind, to: args?.newSize) }
        view.sizeChanged.addHandler { [weak self] _, args in
            for layer in [self?.across, self?.gutter] { Self.cut(layer, to: args?.newSize) }
        }
        FileLines.space(numbers)
        fitGutter()
        editor.onLines = { [weak self] in self?.count($0) }
        editor.keepingPlace = { [weak self] change in
            guard let self else { return change() }
            self.hold(from: self.now)
            change()
            self.held?.caret = self.editor.caret
        }
        editor.box.loaded.addHandler { [weak self] _, _ in self?.appeared() }
        editor.box.sizeChanged.addHandler { [weak self] _, _ in self?.resized() }
        editor.box.selectionChanged.addHandler { [weak self] _, _ in self?.seen = self?.now }
        editor.box.gettingFocus.addHandler { [weak self] _, _ in self?.hold(from: self?.now) }
        editor.box.actualThemeChanged.addHandler { [weak self] _, _ in self?.hold(from: self?.now) }
        columns.pointerWheelChanged.addHandler { [weak self] _, args in
            guard let self, let args, let turned = try? args.getCurrentPoint(self.element)?.properties else { return }
            args.handled = true
            self.turn(by: Double(turned.mouseWheelDelta), across: turned.isHorizontalMouseWheel)
        }
        CodeFont.shared.follow(self) { [weak self] in self?.followFont() }
    }

    var isLoaded: Bool { editor.box.isLoaded }

    func comeBack(to bookmark: FileReadingBookmark?) { self.bookmark = bookmark }

    private static func cut(_ layer: StackPanel?, to size: WindowsFoundation.Size?) {
        guard let layer, let size else { return }
        let shape = RectangleGeometry()
        shape.rect = .init(x: 0, y: 0, width: size.width, height: max(0, size.height - Float(top + bottom)))
        layer.clip = shape
    }

    private func appeared() {
        findScroller()
        measure()
        place()
    }

    private func findScroller() {
        guard scroller == nil, let found = DialogScale.part("ContentElement", of: editor.box, depth: 4) as? ScrollViewer else { return }
        scroller = found
        found.viewChanged.addHandler { [weak self] _, args in self?.scrolled(isUnderWay: args?.isIntermediate == true) }
    }

    private func resized() {
        findScroller()
        hold(from: seen)
        measure()
        place()
    }

    private func turn(by delta: Double, across: Bool) {
        guard let scroller else { return }
        var aim = aim ?? Aim(x: scroller.horizontalOffset, y: scroller.verticalOffset)
        if across {
            aim.x = min(max(0, aim.x + delta), scroller.scrollableWidth)
        } else {
            aim.y = min(max(0, aim.y - delta), scroller.scrollableHeight)
        }
        self.aim = aim
        _ = try? scroller.changeView(aim.x, aim.y, nil, false)
    }

    private func scrolled(isUnderWay: Bool) {
        if isUnderWay { goesAlong() } else { aim = nil }
        if !isUnderWay, let held, isJump(from: held.place, caret: held.caret, until: held.until) {
            _ = try? scroller?.changeView(held.place.x, held.place.y, nil, true)
            return
        }
        seen = now
        follow()
        if !isUnderWay { keepPlace() }
    }

    private var now: Place? {
        scroller.map { Place(x: $0.horizontalOffset, y: $0.verticalOffset, width: $0.viewportWidth, height: $0.viewportHeight) }
    }

    private func hold(from place: Place?) {
        let caret = editor.caret
        guard let place, let now, let there = editor.frame(at: caret), !place.shows(there) else { return held = nil }
        held = (Place(x: now.x, y: now.y, width: place.width, height: place.height), caret, Date().addingTimeInterval(Self.holdsFor))
    }

    private func goesAlong() {
        guard let held, let now, let there = editor.frame(at: held.caret), !now.shows(there) else { return self.held = nil }
        self.held?.place.x = now.x
        self.held?.place.y = now.y
    }

    private func isJump(from place: Place, caret: Int, until end: Date) -> Bool {
        guard Date() < end, let now, abs(now.x - place.x) > lineHeight || abs(now.y - place.y) > lineHeight,
              editor.caret == caret, let there = editor.frame(at: caret) else { return false }
        return now.shows(there)
    }

    private func go(x: Double? = nil, y: Double) {
        _ = try? scroller?.changeView(x, max(0, y), nil, true)
        hold(from: now)
    }

    private func followFont() {
        if bookmark == nil, !wantsLine { bookmark = here }
        mark.visibility = .collapsed
        CodeFont.shared.apply(to: numbers, size: 12)
        editor.applyFont()
        FileLines.space(numbers)
        try? element.updateLayout()
        fitGutter()
        measure()
        place()
    }

    private func measure() {
        guard isLoaded, let height = editor.lineHeight, abs(height - lineHeight) > 0.005 else { return }
        lineHeight = height
        numbers.lineHeight = height
        numbered = 0..<0
        marked = 0..<0
    }

    private func fitGutter() {
        let width = Double(String(lines).count) * CodeFont.shared.characterWidth(12)
        gutter.width = max(32, width.rounded(.up) + 1)
    }

    private func count(_ lines: Int) {
        self.lines = lines
        mark.visibility = .collapsed
        fitGutter()
        numbered = 0..<0
        follow()
    }

    private func keepPlace() {
        guard bookmark == nil, !wantsLine, let here else { return }
        keep(here)
    }

    private var here: FileReadingBookmark? {
        guard lineHeight > 0, let scroller else { return nil }
        let offset = max(0, scroller.verticalOffset), line = Int(offset / lineHeight)
        return FileReadingBookmark(line: line + 1, lineOffset: offset - Double(line) * lineHeight,
                                   horizontalOffset: scroller.horizontalOffset)
    }

    func focus(line: Int?) {
        editor.focus(line: hasGoneToLine ? nil : line, column: column)
        if line != nil { hasGoneToLine = true }
    }

    var words: String { editor.current }
    var selected: Range<Int> { editor.selected }

    func select(_ range: Range<Int>) {
        held = nil
        let before = now
        editor.selected = range
        guard lineHeight > 0, let before else { return }
        let x = editor.frame(of: range).map { Double($0.x) } ?? 0
        bringIntoView(x: x, y: Double(editor.row(at: range.lowerBound)) * lineHeight, rowHeight: lineHeight, atThird: true,
                      from: (before.x, before.y))
    }

    func mark(_ matches: FileMatches?, current: Int?) {
        self.matches = matches
        currentMatch = current
        drawMarks()
        follow()
    }

    private var linesInView: Range<Int> {
        guard let scroller else { return 0..<1 }
        let first = min(max(0, Int(scroller.verticalOffset / lineHeight)), lines - 1)
        return first..<min(lines, first + Int(max(600, scroller.viewportHeight) / lineHeight) + 2)
    }

    private func follow() {
        guard let scroller, lineHeight > 0 else { return }
        let shown = linesInView, top = scroller.verticalOffset
        func isPast(_ drawn: Range<Int>) -> Bool { shown.lowerBound < drawn.lowerBound || shown.upperBound > drawn.upperBound }
        func offset(of row: Int) -> Float { Float(Double(row) * lineHeight - top) }
        if isPast(numbered) {
            numbered = around(shown, spare: Self.spareLines)
            numbers.text = numbered.map { String($0 + 1) }.joined(separator: "\n")
        }
        numbers.translation = .init(x: 0, y: offset(of: numbered.lowerBound), z: 0)
        mark.translation = .init(x: 0, y: offset(of: markedRow), z: 0)
        guard matches != nil else { return }
        if isPast(marked) { drawMarks() }
        marks.translation = .init(x: Float(-scroller.horizontalOffset), y: offset(of: marked.lowerBound), z: 0)
    }

    private func around(_ shown: Range<Int>, spare: Int) -> Range<Int> {
        max(0, shown.lowerBound - spare)..<min(lines, shown.upperBound + spare)
    }

    private func drawMarks() {
        if marks.children.size > 0 { marks.children.clear() }
        guard let matches, lineHeight > 0, editor.lineStarts.count == lines else { return }
        let starts = editor.lineStarts
        func found(in rows: Range<Int>) -> Range<Int> {
            matches.indices(in: starts[rows.lowerBound]..<(rows.upperBound < lines ? starts[rows.upperBound] : editor.current.utf16.count))
        }
        marked = [Self.spareLines, Self.fewSpareLines].lazy.map { self.around(self.linesInView, spare: $0) }
            .first { found(in: $0).count <= Self.mostMarks } ?? linesInView
        for index in found(in: marked).prefix(Self.mostMarks) {
            let range = matches.range(index)
            guard let frame = editor.frame(of: range) else { continue }
            let row = editor.row(at: range.lowerBound) - marked.lowerBound, match = Border()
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
        guard isLoaded, let scroller, lineHeight > 0, scroller.viewportHeight > 0 else { return }
        defer { follow() }
        let bookmark = bookmark
        self.bookmark = nil
        guard wantsLine, let line else {
            guard let bookmark else { return }
            return go(x: bookmark.horizontalOffset, y: Double(min(bookmark.line, lines) - 1) * lineHeight + bookmark.lineOffset)
        }
        wantsLine = false
        markedRow = min(max(1, line), lines) - 1
        mark.height = lineHeight
        mark.visibility = .visible
        go(y: Double(markedRow) * lineHeight - scroller.viewportHeight / 3)
    }
}
