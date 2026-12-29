import Foundation
import UWP
import WinUI

@MainActor
final class FindableTexts {
    static let match = ThemeColor(light: .rgba(1, 0.80, 0, 0.42), dark: .rgba(1, 0.84, 0.04, 0.34))
    static let activeMatch = ThemeColor(light: .rgba(1, 0.58, 0, 0.62), dark: .rgba(1, 0.62, 0.04, 0.78))
    private static let selectedText = SolidColorBrush(UWP.Color(a: 255, r: 255, g: 255, b: 255))

    struct Part {
        var marker = ""
        var whole: String?
        var isShown: (@MainActor () -> Bool)?
        var showRest: (@MainActor () -> Void)?
    }

    private struct Entry {
        let block: TextBlock
        let part: Part
        let shown: @MainActor () -> String
        let unfold: (@MainActor () -> Void)?
        let byLine: Bool
        let here: (@MainActor (Bool) -> Void)?

        func showing(_ words: String) -> Entry {
            Entry(block: block, part: part, shown: { words }, unfold: unfold, byLine: byLine, here: here)
        }
    }

    private struct Line {
        let element: FrameworkElement
        let words: String
        let blocks: @MainActor () -> [TextBlock]
    }

    private var lines: [ConversationFindSegmentKey: Line] = [:]
    private var entries: [ConversationFindSegmentKey: Entry] = [:]
    private var selected: [ConversationFindSegmentKey: NSRange] = [:]
    private var marked: Set<ConversationFindSegmentKey> = []
    private var marks = FoundMarks()
    private var query: String?
    private var active: ConversationFindLocation?
    var menu: MessageTextMenu?
    var openRest: (@MainActor () -> Void)?

    func add(_ block: TextBlock, at key: ConversationFindSegmentKey, showing shown: @autoclosure @escaping @MainActor () -> String,
             byLine: Bool = false, links: [ConversationLinks.Placed] = [], actions: [TextMenu.Action] = [],
             part: Part = Part(), unfold: (@MainActor () -> Void)? = nil, here: (@MainActor (Bool) -> Void)? = nil) {
        block.tag = ShownText(key, in: self, links: links, actions: actions)
        if let menu { block.contextFlyout = menu.flyout } else { WholeWords.offerCopy(on: block) }
        entries[key] = Entry(block: block, part: part, shown: shown, unfold: unfold, byLine: byLine, here: here)
        here?(Self.isHere(key, query: query, active: active))
        draw(key)
    }

    func add(line element: FrameworkElement, at key: ConversationFindSegmentKey, showing words: String,
             blocks: @escaping @MainActor () -> [TextBlock]) {
        lines[key] = Line(element: element, words: words, blocks: blocks)
        if selected[key] != nil { draw(key) }
    }

    func renewed() -> FindableTexts {
        guard entries.isEmpty else { return FindableTexts() }
        lines = [:]
        return self
    }

    func change(_ shown: ShownText, on block: TextBlock, to words: String, by step: () -> [ConversationLinks.Placed]) {
        let key = shown.key
        guard let entry = entries[key], entry.block == block else {
            _ = step()
            return
        }
        let before = entry.shown()
        let links = menu?.selection?.keep(block, during: step) ?? step()
        entries[key] = entry.showing(words)
        block.tag = ShownText(key, in: self, links: links, actions: shown.actions)
        marks.forget(key)
        if let range = selected[key], before != words {
            let moved = ConversationTextSpan.moved(range, from: before, to: words)
            selected[key] = moved
            menu?.selection?.move(key, of: self, to: moved)
        }
        draw(key)
    }

    func remove(under path: [Int], from index: Int) {
        for key in entries.keys where key.isInside(path, from: index) {
            entries[key] = nil
            marked.remove(key)
            marks.forget(key)
        }
    }

    func selectable() -> [ConversationFindSegmentKey] {
        (entries.filter { $0.value.block.isTextSelectionEnabled && $0.value.part.isShown?() != false }.map(\.key) + lines.keys)
            .map { ($0, $0.order) }
            .sorted { $0.1.lexicographicallyPrecedes($1.1) }
            .map(\.0)
    }

    func block(at key: ConversationFindSegmentKey) -> TextBlock? { entries[key]?.block }

    func element(at key: ConversationFindSegmentKey) -> FrameworkElement? { entries[key]?.block ?? lines[key]?.element }

    func isLine(_ key: ConversationFindSegmentKey) -> Bool { lines[key] != nil }

    func words(at key: ConversationFindSegmentKey) -> (text: String, marker: String)? {
        if let line = lines[key] { return (line.words, "") }
        return entries[key].map { ($0.part.whole ?? $0.shown(), $0.part.marker) }
    }

    func select(_ ranges: [ConversationFindSegmentKey: NSRange]) {
        guard ranges != selected else { return }
        let changed = Set(ranges.keys).union(selected.keys).filter { ranges[$0] != selected[$0] }
        selected = ranges
        for key in changed { draw(key) }
    }

    func mark(_ query: String?, active: ConversationFindLocation?) {
        guard query != self.query || active != self.active else { return }
        let isSameQuery = query == self.query
        let last = self.active?.key, changed = isSameQuery ? Set([last, active?.key].compactMap { $0 }) : Set(entries.keys)
        self.query = query
        self.active = active
        for key in changed { entries[key]?.here?(Self.isHere(key, query: query, active: active)) }
        guard isSameQuery else { return redraw() }
        if let last, last != active?.key { draw(last) }
        if let active { draw(active.key) }
    }

    static func isHere(_ key: ConversationFindSegmentKey, query: String?, active: ConversationFindLocation?) -> Bool {
        query?.isEmpty == false && active?.key == key
    }

    func redraw() {
        marks = FoundMarks()
        guard query?.isEmpty == false else { return entries.keys.forEach(draw) }
        for (key, _) in entries.keys.map({ ($0, $0.order) }).sorted(by: { $0.1.lexicographicallyPrecedes($1.1) }) { draw(key) }
    }

    func place(of location: ConversationFindLocation) -> (block: TextBlock, fraction: Double)? {
        guard let query else { return nil }
        for open in [entries[location.key]?.part.showRest, openRest] where !holds(location, of: query) { open?() }
        if !holds(location, of: query) { entries[location.key]?.part.showRest?() }
        guard let entry = entries[location.key] else { return nil }
        if let unfold = entry.unfold {
            unfold()
            draw(location.key)
        }
        let text = entry.shown()
        let ranges = ConversationFindEngine.occurrences(of: query, in: text)
        guard ranges.indices.contains(location.occurrence) else { return (entry.block, 0.5) }
        return (entry.block, ConversationFindEngine.position(of: ranges[location.occurrence], in: text as NSString,
                                                             byLine: entry.byLine))
    }

    private func holds(_ location: ConversationFindLocation, of query: String) -> Bool {
        guard let entry = entries[location.key] else { return false }
        return ConversationFindEngine.occurrences(of: query, in: entry.shown()).count > location.occurrence
    }

    private func draw(_ line: Line, at key: ConversationFindSegmentKey) {
        for block in line.blocks() {
            block.textHighlighters?.clear()
            guard selected[key] != nil else { continue }
            Self.highlight([NSRange(location: 0, length: WholeWords.plain(block.text).utf16.count)], in: block,
                           background: block.selectionHighlightColor, foreground: Self.selectedText)
        }
    }

    private func draw(_ key: ConversationFindSegmentKey) {
        if let line = lines[key] { return draw(line, at: key) }
        guard let entry = entries[key] else { return }
        if marked.remove(key) != nil { entry.block.textHighlighters?.clear() }
        markFound(key, in: entry)
        guard let range = selected[key], let text = words(at: key)?.text else { return }
        let shown = NSIntersectionRange(range, NSRange(location: 0, length: text.utf16.count))
        guard shown.length > 0 else { return }
        marked.insert(key)
        Self.highlight([shown], in: entry.block, background: entry.block.selectionHighlightColor, foreground: Self.selectedText)
    }

    private func markFound(_ key: ConversationFindSegmentKey, in entry: Entry) {
        guard let query, !query.isEmpty else { return }
        let found = marks.take(key, active: active?.key == key ? active?.occurrence : nil) {
            ConversationFindEngine.occurrences(of: query, in: entry.shown(), limit: $0)
        }
        guard found.active != nil || !found.others.isEmpty else { return }
        marked.insert(key)
        if let active = found.active { Self.highlight([active], in: entry.block, background: Self.activeMatch.brush) }
        Self.highlight(found.others, in: entry.block, background: Self.match.brush)
    }

    private static func highlight(_ ranges: [NSRange], in block: TextBlock, background: SolidColorBrush?,
                                  foreground: SolidColorBrush = WindowsTheme.text.brush) {
        guard !ranges.isEmpty else { return }
        let joints = WholeWords.Joints(in: block.text.utf16)
        block.textHighlighters?.append(highlighter(ranges.map(joints.shown), background: background, foreground: foreground))
    }

    static func highlighter(_ ranges: [NSRange], color: ThemeColor) -> TextHighlighter {
        highlighter(ranges, background: color.brush, foreground: WindowsTheme.text.brush)
    }

    private static func highlighter(_ ranges: [NSRange], background: SolidColorBrush?,
                                    foreground: SolidColorBrush) -> TextHighlighter {
        let highlighter = TextHighlighter()
        highlighter.background = background ?? WindowsTheme.accent.brush
        highlighter.foreground = foreground
        for range in ranges {
            highlighter.ranges.append(TextRange(startIndex: Int32(range.location), length: Int32(range.length)))
        }
        return highlighter
    }
}
