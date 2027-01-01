import Foundation
import UWP
import WinAppSDK
@preconcurrency import WindowsFoundation
import WinSDK
import WinUI

@MainActor
protocol SearchedText: AnyObject {
    var words: String { get }
    var selected: Range<Int> { get }
    func focus(line: Int?)
    func select(_ range: Range<Int>)
    func mark(_ matches: FileMatches?, current: Int?)
}

@MainActor
protocol FileTextView: SearchedText {
    var element: FrameworkElement { get }
    var scroller: ScrollViewer? { get }
    var line: Int? { get set }
    var column: Int? { get set }
    var isLoaded: Bool { get }
    func showLine()
}

extension FileTextView {
    func bringIntoView(x: Double, y: Double, rowHeight: Double, atThird: Bool, from start: (x: Double, y: Double)? = nil) {
        guard let scroller else { return }
        let left = start?.x ?? scroller.horizontalOffset, width = scroller.viewportWidth
        let top = start?.y ?? scroller.verticalOffset, height = scroller.viewportHeight
        let isAcross = x >= left && x <= left + width - 24, isBelow = y + rowHeight > top + height
        guard start != nil || !isAcross || isBelow || y < top else { return }
        let nextLeft = isAcross ? left : x <= width - 24 ? 0 : x - width / 2
        let nextTop = isBelow ? y - (atThird ? height / 3 : height - rowHeight) : y < top ? y - (atThird ? height / 3 : 0) : top
        _ = try? scroller.changeView(nextLeft, max(0, nextTop), nil, true)
    }
}

@MainActor
final class FileLinesView: FileTextView {
    @MainActor
    private final class Block {
        let view = Grid()
        let numbers = SidePanelParts.code("", tone: .tertiary)
        let text = SidePanelParts.code("", tone: .primary)
        var index: Int?
        var piece: FileRows.Piece?

        init(gutter: Double) {
            SidebarStyle.columns(view, [SidebarStyle.pixels(gutter), SidebarStyle.star])
            for words in [numbers, text] {
                words.verticalAlignment = .top
                FileLines.space(words)
            }
            numbers.textAlignment = .right
            numbers.isHitTestVisible = false
            text.isHitTestVisible = false
            text.horizontalAlignment = .left
            text.margin = Thickness(left: 12, top: 0, right: 16, bottom: 0)
            try? Grid.setColumn(text, 1)
            view.verticalAlignment = .top
            view.children.append(numbers)
            view.children.append(text)
        }
    }

    private enum Grain {
        case character, word, line
    }

    private static let top = 12.0
    private static let left = 10.0
    private static let near = 400.0
    private static let mostMarks = 500

    private let view = ScrollViewer()
    var element: FrameworkElement { view }
    var scroller: ScrollViewer? { view }
    var line: Int? { didSet { mark.visibility = .collapsed } }
    var column: Int?
    private let document: WorkspaceFileDocument
    private let rows: FileRows
    private let rowsAtOnce: Int
    private let showsNumbers: Bool
    private let page = Grid()
    private let mark = Border()
    private let ruler = SidePanelParts.code("", tone: .primary)
    private let menu = MenuFlyout()
    private var blocks: [Block] = []
    private var rowHeight = FileLines.height
    private var gutter = 32.0
    private var bookmark: FileReadingBookmark?
    private let keep: @MainActor (FileReadingBookmark) -> Void
    private var wantsLine = false
    private var selection: FileSelection? { didSet { if selection != oldValue { drawHighlights() } } }
    private var matches: FileMatches?
    private var current: Int?
    private var grain: Grain?
    private var clicks = RemotePageClicks()
    private var dragged = WindowsFoundation.Point(x: 0, y: 0)
    private var scrolling: Task<Void, Never>?

    init(_ document: WorkspaceFileDocument, rows: FileRows, bookmark: FileReadingBookmark?, showsNumbers: Bool = true,
         keep: @escaping @MainActor (FileReadingBookmark) -> Void) {
        self.document = document
        self.bookmark = bookmark
        self.keep = keep
        self.rows = rows
        self.showsNumbers = showsNumbers
        rowsAtOnce = rows.columns > 400 ? 10 : 30
        view.horizontalScrollBarVisibility = .auto
        view.horizontalScrollMode = .enabled
        view.verticalScrollBarVisibility = .auto
        view.isTabStop = true
        view.useSystemFocusVisuals = true
        view.content = page
        try? AutomationProperties.setName(view, document.path)
        page.background = ConversationStyle.clear.brush
        page.verticalAlignment = .top
        mark.background = WindowsTheme.accent.brush
        mark.opacity = 0.18
        mark.verticalAlignment = .top
        mark.visibility = .collapsed
        page.children.append(mark)
        fit()
        view.viewChanged.addHandler { [weak self] _, args in
            self?.drawVisible()
            if args?.isIntermediate == false { self?.keepPlace() }
        }
        view.sizeChanged.addHandler { [weak self] _, _ in self?.resized() }
        page.sizeChanged.addHandler { [weak self] _, _ in self?.place() }
        view.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, self.view.focusState != .unfocused, self.take(args.key) else { return }
            args.handled = true
        }
        menu.items.append(MenuFlyoutItem())
        menu.opening.addHandler { [weak self] _, _ in self?.fillMenu() }
        view.contextFlyout = menu
        followPointer()
        CodeFont.shared.follow(self) { [weak self] in self?.followFont() }
    }

    var isLoaded: Bool { view.isLoaded }

    private var textLeft: Double { Self.left + gutter + 12 }

    private func fit() {
        rowHeight = FileLines.height
        let width = CodeFont.shared.characterWidth(12)
        gutter = showsNumbers ? max(32, (Double(String(rows.lineCount).count) * width).rounded(.up) + 1) : 0
        page.height = Self.top + Double(rows.count) * rowHeight + 12
        page.minWidth = max(Double(view.viewportWidth), textLeft + Double(rows.columns + 1) * width + 16)
    }

    private func resized() {
        fit()
        drawVisible()
        place()
    }

    private func followFont() {
        if bookmark == nil, !wantsLine { bookmark = here }
        mark.visibility = .collapsed
        CodeFont.shared.apply(to: ruler, size: 12)
        page.children.clear()
        page.children.append(mark)
        blocks = []
        fit()
        drawVisible()
        try? view.updateLayout()
        place()
    }

    private func drawVisible() {
        let tall = Double(rowsAtOnce) * rowHeight, top = Double(view.verticalOffset) - Self.top
        let last = (rows.count - 1) / rowsAtOnce, height = max(600, Double(view.viewportHeight))
        let first = min(last, max(0, Int((top - Self.near) / tall)))
        let end = min(last, max(first, Int((top + height + Self.near) / tall)))
        let missing = (first...end).filter { index in !blocks.contains { $0.index == index } }
        guard !missing.isEmpty else { return }
        var free = blocks.filter { $0.index.map { $0 < first || $0 > end } ?? true }
        for index in missing {
            let block = free.popLast() ?? addBlock()
            draw(block, at: index)
        }
    }

    private func addBlock() -> Block {
        let block = Block(gutter: gutter)
        blocks.append(block)
        page.children.append(block.view)
        return block
    }

    private func draw(_ block: Block, at index: Int) {
        let shown = index * rowsAtOnce..<min(rows.count, (index + 1) * rowsAtOnce), piece = rows.piece(shown)
        block.index = index
        block.piece = piece
        block.view.margin = Thickness(left: Self.left, top: Self.top + Double(shown.lowerBound) * rowHeight, right: 0, bottom: 0)
        block.view.height = Double(shown.count) * rowHeight
        if showsNumbers { block.numbers.text = piece.numbers }
        let tokens = piece.tokens(from: document.tokens, most: MarkdownView.mostColors)
        if tokens.isEmpty {
            block.text.text = piece.text
        } else {
            block.text.inlines.clear()
            MarkdownView.color(block.text, piece.text, tokens)
        }
        drawHighlights(in: block)
    }

    private func drawHighlights() {
        for block in blocks { drawHighlights(in: block) }
    }

    private func drawHighlights(in block: Block) {
        guard let piece = block.piece, let highlighters = block.text.textHighlighters else { return }
        if highlighters.size > 0 { highlighters.clear() }
        if let matches {
            let here = matches.indices(in: piece.range).prefix(Self.mostMarks)
            let others = here.filter { $0 != current }.compactMap { piece.place(matches.range($0)) }
            if !others.isEmpty {
                highlighters.append(FindableTexts.highlighter(others.map { NSRange($0) }, color: FindableTexts.match))
            }
            if let place = current.flatMap({ piece.place(matches.range($0)) }) {
                highlighters.append(FindableTexts.highlighter([NSRange(place)], color: FindableTexts.activeMatch))
                if current.map(matches.range) == selection?.range { return }
            }
        }
        if let place = selection.flatMap({ piece.place($0.range) }) {
            highlighters.append(FindableTexts.highlighter([NSRange(place)], color: WindowsTheme.composerFocusBorder))
        }
    }

    private func keepPlace() {
        guard bookmark == nil, !wantsLine else { return }
        keep(here)
    }

    private var here: FileReadingBookmark {
        let offset = max(0, Double(view.verticalOffset) - Self.top), line = rows.line(ofRow: firstRow)
        return FileReadingBookmark(line: line, lineOffset: offset - Double(rows.rows(ofLine: line).lowerBound) * rowHeight,
                                   horizontalOffset: Double(view.horizontalOffset))
    }

    private func place() {
        guard page.actualHeight > 0, view.actualHeight > 0 else { return }
        let bookmark = bookmark
        self.bookmark = nil
        guard wantsLine, let line else {
            guard let bookmark else { return }
            let top = Self.top + Double(rows.rows(ofLine: bookmark.line).lowerBound) * rowHeight + bookmark.lineOffset
            _ = try? view.changeView(bookmark.horizontalOffset, top, nil, true)
            return
        }
        wantsLine = false
        let shown = rows.rows(ofLine: line), top = Self.top + Double(shown.lowerBound) * rowHeight
        mark.height = Double(shown.count) * rowHeight
        mark.margin = Thickness(left: 0, top: top, right: 0, bottom: 0)
        mark.visibility = .visible
        _ = try? view.changeView(nil, max(0, top - view.actualHeight / 3), nil, true)
    }

    func showLine() {
        guard let line else { return }
        wantsLine = true
        let start = document.range(line: line, column: column ?? 1).location
        selection = FileSelection(start..<start)
        place()
    }

    func focus(line: Int?) { _ = try? view.focus(.programmatic) }

    var words: String { document.text }

    var selected: Range<Int> {
        let top = rows.range(ofRow: firstRow).lowerBound
        return selection?.range ?? top..<top
    }

    func select(_ range: Range<Int>) {
        selection = FileSelection(range)
        bringIntoView(range.lowerBound, atThird: true)
    }

    func mark(_ matches: FileMatches?, current: Int?) {
        self.matches = matches
        self.current = current
        drawHighlights()
    }

    private func followPointer() {
        page.pointerPressed.addHandler { [weak self] _, args in
            guard let self, let args, args.pointer?.pointerDeviceType != .touch,
                  let point = try? args.getCurrentPoint(self.view) else { return }
            _ = try? self.view.focus(.pointer)
            guard point.properties?.isLeftButtonPressed == true else { return }
            args.handled = true
            _ = try? self.page.capturePointer(args.pointer)
            self.press(at: point.position)
        }
        page.pointerMoved.addHandler { [weak self] _, args in
            _ = SetCursor(LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32513)))
            guard let self, let args, self.grain != nil, let point = try? args.getCurrentPoint(self.view) else { return }
            args.handled = true
            self.dragged = point.position
            self.extendToPointer()
            self.scrollWhileOutside()
        }
        page.pointerReleased.addHandler { [weak self] _, args in
            guard let self, let args, self.grain != nil else { return }
            _ = try? self.page.releasePointerCapture(args.pointer)
            self.endDrag()
        }
        page.pointerCaptureLost.addHandler { [weak self] _, _ in self?.endDrag() }
    }

    private func endDrag() {
        grain = nil
        scrolling?.cancel()
        scrolling = nil
    }

    private func press(at point: WindowsFoundation.Point) {
        let x = Double(point.x) + Double(view.horizontalOffset), y = Double(point.y) + Double(view.verticalOffset)
        let grain: Grain = switch clicks.count(x: x, y: y, within: .milliseconds(Int(GetDoubleClickTime()))) {
        case 1: .character
        case 2: .word
        default: .line
        }
        self.grain = grain
        dragged = point
        if grain == .character, TaskKeys.isShiftDown, selection != nil { return extendToPointer() }
        selection = FileSelection(place(grain))
    }

    private func place(_ grain: Grain) -> Range<Int> {
        let x = Double(dragged.x) + Double(view.horizontalOffset) - textLeft
        let y = Double(dragged.y) + Double(view.verticalOffset) - Self.top
        let row = min(max(0, Int((y / rowHeight).rounded(.down))), rows.count - 1), start = rows.range(ofRow: row).lowerBound
        if grain == .line { return rows.line(at: start) }
        let offset = start + units(in: rows.shown(row: row), before: x, rounded: grain == .character)
        return grain == .word ? rows.word(at: offset) : offset..<offset
    }

    private func extendToPointer() {
        guard let grain else { return }
        selection?.extend(to: place(grain))
    }

    private func scrollWhileOutside() {
        guard scrolling == nil, outside != 0 else { return }
        scrolling = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.grain != nil, self.outside != 0 else { break }
                _ = try? self.view.changeView(nil, max(0, Double(self.view.verticalOffset) + self.outside), nil, true)
                self.extendToPointer()
                try? await Task.sleep(for: .milliseconds(30))
            }
            if !Task.isCancelled { self?.scrolling = nil }
        }
    }

    private var outside: Double {
        let y = Double(dragged.y), height = Double(view.viewportHeight)
        return y < 0 ? max(y, -200) / 2 : y > height ? min(y - height, 200) / 2 : 0
    }

    private func width(of words: some StringProtocol) -> Double {
        func measured(_ text: String) -> Double {
            ruler.text = text
            try? ruler.measure(.init(width: .infinity, height: .infinity))
            return Double(ruler.desiredSize.width)
        }
        return words.isEmpty ? 0 : max(0, measured(words + "|") - measured("|"))
    }

    private func units(in words: String, before x: Double, rounded: Bool) -> Int {
        guard x > 0, !words.isEmpty else { return 0 }
        let ends = words.indices.map { words.index(after: $0) }
        var low = 0, high = ends.count
        while low < high {
            let middle = (low + high) / 2
            if width(of: words[..<ends[middle]]) > x { high = middle } else { low = middle + 1 }
        }
        let start = low == 0 ? words.startIndex : ends[low - 1]
        guard rounded, low < ends.count else { return words.utf16.distance(from: words.startIndex, to: start) }
        let half = (width(of: words[..<start]) + width(of: words[..<ends[low]])) / 2
        return words.utf16.distance(from: words.startIndex, to: x > half ? ends[low] : start)
    }

    private var selectedText: String? {
        selection.flatMap { $0.range.isEmpty ? nil : rows.text(in: $0.range) }
    }

    private func copy() {
        if let selectedText { ConversationStyle.copy(selectedText) }
    }

    private func selectAll() { selection = FileSelection(0..<rows.length) }

    private func fillMenu() {
        menu.items.clear()
        let copies = TaskActions.item(L10n.string("Copy")) { [weak self] in self?.copy() }
        copies.isEnabled = selection?.range.isEmpty == false
        menu.items.append(copies)
        menu.items.append(TaskActions.item(L10n.string("Select All")) { [weak self] in self?.selectAll() })
    }

    private func take(_ key: UWP.VirtualKey) -> Bool {
        let isControl = ComposerKeys.isControlDown
        switch key {
        case .c where isControl && selectedText != nil: copy()
        case .a where isControl: selectAll()
        case .home where isControl && !ComposerKeys.isShiftDown: _ = try? view.changeView(0, 0, nil, true)
        case .end where isControl && !ComposerKeys.isShiftDown: _ = try? view.changeView(0, view.scrollableHeight, nil, true)
        case .escape where selection?.range.isEmpty == false: selection = nil
        case .left where ComposerKeys.isShiftDown: extend(by: .left)
        case .right where ComposerKeys.isShiftDown: extend(by: .right)
        case .up where ComposerKeys.isShiftDown: extend(by: .up)
        case .down where ComposerKeys.isShiftDown: extend(by: .down)
        case .home where ComposerKeys.isShiftDown: extend(by: .rowStart)
        case .end where ComposerKeys.isShiftDown: extend(by: .rowEnd)
        default: return false
        }
        return true
    }

    private var firstRow: Int { min(rows.count - 1, Int(max(0, Double(view.verticalOffset) - Self.top) / rowHeight)) }

    private func extend(by step: FileRows.Step) {
        var next = selection ?? FileSelection(selected)
        let end = rows.moved(next.end, by: step)
        next.extend(to: end..<end)
        selection = next
        bringIntoView(end, atThird: false)
    }

    private func bringIntoView(_ offset: Int, atThird: Bool) {
        let row = rows.row(at: offset), before = offset - rows.range(ofRow: row).lowerBound
        let x = textLeft + width(of: String(rows.shown(row: row).utf16.prefix(before)) ?? "")
        bringIntoView(x: x, y: Self.top + Double(row) * rowHeight, rowHeight: rowHeight, atThird: atThird)
    }
}
