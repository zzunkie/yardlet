import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

enum NoteEscape: Equatable {
    case find, suggestion, failure

    static func next(isFinding: Bool, hasSuggestion: Bool, asking: NoteBook.Asking) -> NoteEscape? {
        if isFinding { return .find }
        if hasSuggestion { return .suggestion }
        if case .failed = asking { return .failure }
        return nil
    }
}

enum NoteSearchRules {
    struct Frame: Equatable {
        var x, y, width, height: Double
    }

    static let mostMarks = 600

    static func wordsToFind(at range: NSRange, in text: String) -> String? {
        let text = text as NSString
        guard range.length > 0, range.location >= 0, NSMaxRange(range) <= text.length,
              text.rangeOfCharacter(from: .newlines, range: range).location == NSNotFound else { return nil }
        return text.substring(with: range)
    }

    static func pieces(of range: Range<Int>, frame: (Range<Int>) -> Frame?) -> [Frame] {
        guard !range.isEmpty, let whole = frame(range) else { return [] }
        guard range.count > 1, let first = frame(range.lowerBound..<range.lowerBound + 1),
              whole.height > first.height * 1.5 else { return [whole] }
        func isOnFirstLine(_ place: Int) -> Bool {
            frame(place..<place + 1).map { $0.y < first.y + first.height / 2 } ?? true
        }
        if isOnFirstLine(range.upperBound - 1) { return [whole] }
        var same = range.lowerBound, next = range.upperBound - 1
        while next - same > 1 {
            let middle = (same + next) / 2
            if isOnFirstLine(middle) { same = middle } else { next = middle }
        }
        return [frame(range.lowerBound..<next)].compactMap { $0 } + pieces(of: next..<range.upperBound, frame: frame)
    }

    static func shown(_ matches: FileMatches, from top: Double, to bottom: Double,
                      frame: (Range<Int>) -> Frame?) -> Range<Int> {
        let all = matches.starts.indices
        let first = FileRows.first(in: all) { index in
            frame(matches.range(index)).map { $0.y + $0.height > top } ?? true
        }
        let end = FileRows.first(in: all) { index in
            frame(matches.range(index)).map { $0.y >= bottom } ?? true
        }
        return first..<max(first, end)
    }
}

@MainActor
final class NoteSearch: SearchedText {
    let view = Grid()
    private let note: NoteBox
    private let behind = StackPanel()
    private let marks = Grid()
    private var scroller: ScrollViewer?
    private var matches: FileMatches?
    private var currentMatch: Int?
    private var drawn: (top: Double, bottom: Double)?
    private var parts: [(match: Int, view: Border)] = []
    private var isDrawDue = false
    private var isOutdated = false

    init(_ note: NoteBox) {
        self.note = note
        let row = StackPanel()
        row.orientation = .horizontal
        row.children.append(marks)
        behind.children.append(row)
        behind.isHitTestVisible = false
        view.children.append(behind)
        view.children.append(note.box)
        note.onPainted = { [weak self] in self?.drawSoon() }
        note.box.loaded.addHandler { [weak self] _, _ in self?.drawSoon() }
        note.box.sizeChanged.addHandler { [weak self] _, _ in self?.drawSoon() }
        TextScale.shared.follow(self) { [weak self] in self?.drawSoon() }
    }

    var words: String { note.words }

    var selected: Range<Int> {
        let range = note.selection
        return range.location..<NSMaxRange(range)
    }

    func focus(line: Int?) { note.focus() }

    func select(_ range: Range<Int>) {
        note.show(NSRange(location: range.lowerBound, length: range.count))
    }

    func textChanged() { isOutdated = true }

    func mark(_ matches: FileMatches?, current: Int?) {
        let isSame = matches != nil && matches == self.matches && drawn != nil && !isOutdated
        self.matches = matches
        currentMatch = current
        guard isSame else { return draw() }
        for part in parts { part.view.background = ground(of: part.match) }
        follow()
    }

    private func ground(of index: Int) -> Brush {
        (index == currentMatch ? FindableTexts.activeMatch : FindableTexts.match).brush
    }

    private func findScroller() {
        guard scroller == nil, let found = DialogScale.part("ContentElement", of: note.box, depth: 4) as? ScrollViewer else { return }
        scroller = found
        found.viewChanged.addHandler { [weak self] _, _ in self?.follow() }
    }

    private func drawSoon() {
        guard matches != nil, !isDrawDue else { return }
        isDrawDue = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(30))
            self?.isDrawDue = false
            self?.draw()
        }
    }

    private func follow() {
        guard matches != nil, let scroller, let drawn else { return }
        let top = scroller.verticalOffset
        guard top >= drawn.top, top + scroller.viewportHeight <= drawn.bottom else { return draw() }
        place(from: drawn.top, in: scroller)
    }

    private func place(from top: Double, in scroller: ScrollViewer) {
        marks.translation = .init(x: 0, y: Float(top - scroller.verticalOffset), z: 0)
    }

    private func draw() {
        if marks.children.size > 0 { marks.children.clear() }
        parts = []
        drawn = nil
        isOutdated = false
        guard let matches else { return }
        findScroller()
        guard let scroller, scroller.viewportHeight > 0 else { return }
        fit(to: scroller)
        let height = scroller.viewportHeight, offset = scroller.verticalOffset
        var top = max(0, offset - height / 2), bottom = offset + height * 1.5
        var shown = NoteSearchRules.shown(matches, from: top, to: bottom, frame: frame)
        if shown.count > NoteSearchRules.mostMarks {
            (top, bottom) = (offset, offset + height)
            shown = NoteSearchRules.shown(matches, from: top, to: bottom, frame: frame)
        }
        for index in shown.prefix(NoteSearchRules.mostMarks) {
            for piece in NoteSearchRules.pieces(of: matches.range(index), frame: frame) where piece.width > 0 {
                let match = Border()
                match.background = ground(of: index)
                match.horizontalAlignment = .left
                match.verticalAlignment = .top
                match.width = piece.width
                match.height = piece.height
                match.margin = Thickness(left: piece.x, top: piece.y - top, right: 0, bottom: 0)
                marks.children.append(match)
                parts.append((index, match))
            }
        }
        drawn = (top, bottom)
        place(from: top, in: scroller)
    }

    private func fit(to scroller: ScrollViewer) {
        guard let corner = try? scroller.transformToVisual(note.box)?.transformPoint(Point(x: 0, y: 0)) else { return }
        let sides = scroller.padding
        behind.margin = Thickness(left: Double(corner.x) + sides.left, top: Double(corner.y) + sides.top, right: 0, bottom: 0)
        let shape = RectangleGeometry()
        shape.rect = .init(x: 0, y: 0, width: Float(scroller.viewportWidth), height: Float(scroller.viewportHeight))
        behind.clip = shape
    }

    private func frame(_ range: Range<Int>) -> NoteSearchRules.Frame? {
        note.frame(of: range).map {
            .init(x: Double($0.x), y: Double($0.y), width: Double($0.width), height: Double($0.height))
        }
    }
}
