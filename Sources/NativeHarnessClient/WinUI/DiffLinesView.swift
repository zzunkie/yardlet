import Foundation
import Observation
import UWP
import WinUI

struct DiffLineRows {
    static let blockLength = 60

    enum Row: Equatable {
        case lines(Range<Int>)
        case cards(after: Int)
    }

    struct Stretch: Equatable {
        let kind: DiffLineKind
        let lines: Range<Int>
    }

    static func rows(count: Int, cardsAfter: Set<Int>) -> [Row] {
        var rows: [Row] = [], start = 0
        func lines(to end: Int) {
            while start < end {
                let next = min(end, (start / blockLength + 1) * blockLength)
                rows.append(.lines(start..<next))
                start = next
            }
        }
        for line in cardsAfter.sorted() where line >= -1 && line < count {
            lines(to: line + 1)
            rows.append(.cards(after: line))
        }
        lines(to: count)
        return rows
    }

    static func stretches(of lines: [DiffLine], in range: Range<Int>) -> [Stretch] {
        var stretches: [Stretch] = [], start = range.lowerBound
        for index in range where index + 1 == range.upperBound || lines[index + 1].kind != lines[start].kind {
            stretches.append(Stretch(kind: lines[start].kind, lines: start..<index + 1))
            start = index + 1
        }
        return stretches
    }

    static func index(of line: Int, in old: [DiffLine], among next: [DiffLine]) -> Int? {
        guard old.indices.contains(line), !next.isEmpty else { return nil }
        func isSame(_ one: DiffLine, _ other: DiffLine) -> Bool { one.kind == other.kind && one.text == other.text }
        if zip(old, next).prefix(line + 1).allSatisfy(isSame), next.count > line { return line }
        let fromEnd = old.count - line
        if next.count >= fromEnd, zip(old.reversed(), next.reversed()).prefix(fromEnd).allSatisfy(isSame) {
            return next.count - fromEnd
        }
        if let number = old[line].oldLine { return next.firstIndex { ($0.oldLine ?? 0) >= number } ?? next.count - 1 }
        if let number = old[line].newLine { return next.firstIndex { ($0.newLine ?? 0) >= number } ?? next.count - 1 }
        return min(line, next.count - 1)
    }

    private static let shownLength = 5_000
    private static let lineBreaks: Set<Unicode.Scalar> = ["\r", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}"]

    static func shown(_ text: String) -> String {
        let whole = text.hasSuffix("\r") ? String(text.dropLast()) : text
        return onOneLine(whole.utf16.count > shownLength ? String(whole.prefix(shownLength)) + "…" : whole)
    }

    static func onOneLine(_ line: String) -> String {
        guard line.unicodeScalars.contains(where: lineBreaks.contains) else { return line }
        return String(String.UnicodeScalarView(line.unicodeScalars.map { lineBreaks.contains($0) ? "↵" : $0 }))
    }

    static func columns(of text: String) -> Int { min(shownLength, text.displayColumns) }
}

@MainActor
final class DiffLinesView {
    struct Notes {
        let read: @MainActor () -> [DiffComment]
        let write: @MainActor ([DiffComment]) -> Void
        let edit: @MainActor (UUID, String?) -> Void
    }

    @MainActor
    private final class Block {
        let lines: Range<Int>
        let view = Grid()
        let chosen = Border()
        var text: TextBlock?
        var isConnected = false

        init(_ lines: Range<Int>) { self.lines = lines }
    }

    private struct Placed {
        let element: FrameworkElement
        let block: Int?
    }

    static let lineTint = 0.075
    private static let clear = ConversationStyle.clear.brush

    let view = ScrollViewer()
    let headed = Grid()
    var openFile: (@MainActor (URL) -> Void)?
    var onTyped: @MainActor () -> Void = {}
    private var keptEdits: [UUID: String] = [:]
    private let notes: Notes?
    private let log: QAEventLog
    private let stack = StackPanel()
    private let head = DiffLinesHead()
    private let menu = MenuFlyout()
    private let plus = Button()
    private var plusPlace: (block: Int, line: Int)?
    private var file: DiffFile?
    private var section: DiffFileSection?
    private var url: URL?
    private var root: String?
    private var lines: [DiffLine] = []
    private var places: [Int: Int] = [:]
    private var longest = 0
    private var blocks: [Block] = []
    private var placed: [Placed] = []
    private var comments: [DiffComment] = []
    private var cards: [UUID: ReviewCommentCard] = [:]
    private var newCard: ReviewCommentCard?
    private var newComment: DiffComment?
    private var selection: DiffLineSelection?
    private var pointed: Int?
    private var gutter: Double = 38
    private var reads = 0

    private struct TopLine {
        var line: Int
        let into: Double
    }

    init(notes: Notes?, log: QAEventLog) {
        self.notes = notes
        self.log = log
        view.horizontalScrollBarVisibility = .auto
        view.horizontalScrollMode = .enabled
        view.verticalScrollBarVisibility = .auto
        view.content = stack
        view.isTabStop = true
        view.useSystemFocusVisuals = true
        for (row, part) in ([head.view, view] as [FrameworkElement]).enumerated() {
            let definition = RowDefinition()
            definition.height = row == 0 ? SidebarStyle.auto : SidebarStyle.star
            headed.rowDefinitions.append(definition)
            try? Grid.setRow(part, Int32(row))
            headed.children.append(part)
        }
        stack.padding = Thickness(left: 0, top: 4, right: 0, bottom: 12)
        view.viewChanged.addHandler { [weak self] _, _ in self?.drawVisible() }
        view.sizeChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            let top = self.placed.contains { $0.block == nil } ? self.topLine : nil
            self.fitWidths()
            self.stay(at: top)
            self.drawVisible()
        }
        view.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, self.view.focusState != .unfocused, self.take(args.key) else { return }
            args.handled = true
        }
        plus.content = ConversationStyle.icon("\u{E710}", size: 9, brush: ConversationStyle.prominentForeground.brush)
        ComposerParts.styleFlat(plus, rest: WindowsTheme.accent.brush, pointerOver: WindowsTheme.accent.brush,
                                pressed: WindowsTheme.accent.brush, radius: 4)
        plus.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        plus.horizontalAlignment = .left
        plus.verticalAlignment = .top
        SidebarStyle.leastSquare(18, of: plus)
        try? AutomationProperties.setName(plus, L10n.string("Request changes"))
        try? ToolTipService.setToolTip(plus, L10n.string("Request changes"))
        plus.click.addHandler { [weak self] _, _ in
            guard let self, let line = self.plusPlace?.line else { return }
            self.startComment(at: line)
        }
        menu.opening.addHandler { [weak self] _, _ in self?.fillMenu() }
        menu.items.append(MenuFlyoutItem())
        view.contextFlyout = menu
        follow()
        CodeFont.shared.follow(self) { [weak self] in
            guard let self else { return }
            let top = self.topLine
            self.measureGutter()
            self.layOut(at: top, anew: true)
        }
    }

    func stop() { reads += 1 }

    var unsavedEdits: [UUID: String] {
        get {
            var edits = keptEdits
            for (id, card) in cards { edits[id] = card.unsavedEdit }
            return edits
        }
        set {
            keptEdits = newValue
            for (id, words) in newValue { notes?.edit(id, words) }
        }
    }

    var unsavedComment: DiffComment? {
        guard var comment = newComment, let words = newCard?.typed, !words.isEmpty else { return nil }
        comment.body = words
        return comment
    }

    func show(_ next: DiffFile, section: DiffFileSection, url: URL?, root: String?, unsaved: DiffComment? = nil) {
        self.url = url
        guard next != file || root != self.root else { return }
        let isSame = section == self.section && root == self.root
        let step = isSame ? file.flatMap(next.step(from:)) : nil
        if !isSame {
            newComment = nil
            newCard = nil
            keptEdits = unsavedEdits
            cards = [:]
            if let unsaved, unsaved.workspaceRoot == root { write(unsaved) }
            _ = try? view.changeView(0, 0, nil, true)
            try? view.updateLayout()
        }
        if let newComment {
            selection = next.selection(showing: newComment)
        } else {
            selection = step.flatMap { selection?.moved(by: $0) }
        }
        self.root = root
        self.section = section
        file = next
        let old = lines, top = isSame ? topLine : nil
        lines = next.shownLines
        places = Dictionary(uniqueKeysWithValues: lines.enumerated().map { ($1.id, $0) })
        guard step == nil else { return }
        longest = lines.reduce(0) { max($0, DiffLineRows.columns(of: $1.text)) }
        try? AutomationProperties.setName(view, next.path)
        measureGutter()
        layOut(at: top.flatMap { top in
            DiffLineRows.index(of: top.line, in: old, among: lines).map { TopLine(line: $0, into: top.into) }
        }, anew: true)
    }

    private var topLine: TopLine? {
        let offset = Double(view.verticalOffset)
        guard offset > 1 else { return nil }
        var y = stack.padding.top
        for place in placed {
            let tall = height(of: place)
            defer { y += tall }
            guard let index = place.block, y + tall > offset else { continue }
            let range = blocks[index].lines, line = tall / Double(max(1, range.count))
            let passed = min(range.count - 1, Int(max(0, offset - y) / line))
            return TopLine(line: range.lowerBound + passed, into: offset - y - Double(passed) * line)
        }
        return nil
    }

    private func height(of place: Placed) -> Double {
        place.block.map { Double(blocks[$0].view.height) }
            ?? place.element.actualHeight + place.element.margin.top + place.element.margin.bottom
    }

    private func stay(at top: TopLine?) {
        guard let top, view.actualHeight > 0 else { return }
        try? view.updateLayout()
        var y = stack.padding.top
        for place in placed {
            if let index = place.block, blocks[index].lines.contains(top.line) {
                let offset = y + Double(top.line - blocks[index].lines.lowerBound) * Self.lineHeight + top.into
                if abs(offset - Double(view.verticalOffset)) > 1 { _ = try? view.changeView(nil, max(0, offset), nil, true) }
                return
            }
            y += height(of: place)
        }
    }

    private func measureGutter() {
        let numbers = lines.reduce(0) { max($0, $1.oldLine ?? 0, $1.newLine ?? 0) }
        gutter = max(38, Double(String(numbers).count) * CodeFont.shared.height(7.5) + 12)
        head.fit(gutter)
    }

    private func follow() {
        guard let notes else { return }
        reads += 1
        let current = reads
        let next = withObservationTracking { notes.read() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.reads == current else { return }
                self.follow()
            }
        }
        guard next != comments else { return }
        comments = next
        if file != nil { layOut(at: topLine) }
    }

    private func layOut(at top: TopLine?, anew: Bool = false) {
        guard let file else { return }
        pointed = nil
        let typing = ([newCard] + cards.values.map(Optional.some)).compactMap { $0 }.first(where: \.isTyping)
        let shown = root.map { file.lineIDs(showing: comments, under: $0) } ?? [:]
        var after: [Int: [ReviewCommentCard]] = [:]
        for (line, comments) in shown {
            guard let place = places[line] else { continue }
            after[place] = comments.map(card)
        }
        if let newCard {
            let line = newComment.flatMap(file.lineID(nearest:)).flatMap { places[$0] }
            after[line ?? -1, default: []].append(newCard)
        }
        let known = Set(comments.map(\.id))
        cards = cards.filter { known.contains($0.key) }
        if !known.isEmpty { keptEdits = keptEdits.filter { known.contains($0.key) } }

        removePlus()
        let reads = blocks.contains { ($0.text?.focusState ?? .unfocused) != .unfocused }
        let made = anew ? [:] : Dictionary(uniqueKeysWithValues: blocks.map { ($0.lines, $0) })
        let before = placed.map(\.element)
        blocks = []
        placed = []
        for row in DiffLineRows.rows(count: lines.count, cardsAfter: Set(after.keys)) {
            switch row {
            case let .lines(range):
                let block = made[range] ?? newBlock(range)
                placed.append(Placed(element: block.view, block: blocks.count))
                blocks.append(block)
            case let .cards(line):
                for card in after[line] ?? [] { placed.append(Placed(element: card.view, block: nil)) }
            }
        }
        stack.keepChildren(placed.map(\.element), shown: before)
        fitWidths()
        stay(at: top)
        for block in blocks where block.text != nil { drawChosen(block) }
        drawVisible()
        if let typing, !typing.isTyping { typing.focus() }
        if reads, !blocks.contains(where: { ($0.text?.focusState ?? .unfocused) != .unfocused }) { WindowKeyboard.give(to: view) }
    }

    private func fitWidths() {
        let viewport = Double(view.viewportWidth)
        stack.minWidth = max(viewport, 2 * gutter + 24 + Double(longest + 1) * CodeFont.shared.characterWidth(12))
        let width = max(240, min(640, viewport - 2 * gutter - 24))
        for place in placed where place.block == nil {
            place.element.width = width
            place.element.margin = Thickness(left: 2 * gutter + 6, top: 6, right: 0, bottom: 6)
        }
    }

    private func card(for comment: DiffComment) -> ReviewCommentCard {
        if let card = cards[comment.id] {
            card.show(comment.body)
            return card
        }
        let id = comment.id
        let card = ReviewCommentCard(
            title: comment.lineTitle, text: comment.body, edit: keptEdits[id], isNew: false,
            onSave: { [weak self] body in
                self?.change("edited") { comments in
                    guard let index = comments.firstIndex(where: { $0.id == id }) else { return }
                    comments[index].body = body
                }
            },
            onCancel: { [weak self] in self?.takeKeyboard() },
            onDelete: { [weak self] in self?.delete(id) })
        card.onTyped = { [weak self, weak card] in
            self?.notes?.edit(id, card?.unsavedEdit)
            self?.onTyped()
        }
        cards[id] = card
        return card
    }

    private func delete(_ id: UUID) {
        change("deleted") { $0.removeAll { $0.id == id } }
        let others = [newCard] + cards.filter { $0.key != id }.values.map(Optional.some)
        others.compactMap { $0 }.first { $0.isEditing && isInView($0) }?.focus()
    }

    private func change(_ word: String, _ edit: (inout [DiffComment]) -> Void) {
        guard let notes else { return }
        var next = notes.read()
        edit(&next)
        notes.write(next)
        log.write("review comment: \(word), \(next.count)")
        takeKeyboard()
    }

    private func takeKeyboard() { _ = try? view.focus(.programmatic) }

    private func startComment(at index: Int) {
        guard notes != nil, let file, let root, lines.indices.contains(index), lines[index].commentAnchor != nil else { return }
        let id = lines[index].id
        let chosen = selection.flatMap { $0.ids.contains(id) ? $0 : nil } ?? DiffLineSelection(line: id)
        guard let draft = file.comment(from: chosen.anchor, to: chosen.extent, workspaceRoot: root, body: "") else { return }
        let card = write(draft)
        selection = chosen
        layOut(at: topLine)
        card.focus()
    }

    @discardableResult
    private func write(_ draft: DiffComment) -> ReviewCommentCard {
        let card = ReviewCommentCard(title: draft.lineTitle, text: draft.body, isNew: true, onSave: { [weak self] body in
            guard let self else { return }
            var comment = draft
            comment.body = body
            self.endNewCard()
            self.change("added") { $0.append(comment) }
        }, onCancel: { [weak self] in
            self?.endNewCard()
            self?.takeKeyboard()
        })
        card.onTyped = { [weak self] in self?.onTyped() }
        newComment = draft
        newCard = card
        return card
    }

    private func endNewCard() {
        newCard = nil
        newComment = nil
        selection = nil
        layOut(at: topLine)
        onTyped()
    }

    private func newBlock(_ lines: Range<Int>) -> Block {
        let block = Block(lines)
        block.view.height = Double(lines.count) * Self.lineHeight
        block.view.background = Self.clear
        return block
    }

    private func connect(_ block: Block) {
        guard !block.isConnected else { return }
        block.isConnected = true
        let lines = block.lines
        SidebarStyle.columns(block.view, [SidebarStyle.pixels(gutter), SidebarStyle.pixels(gutter), SidebarStyle.star])
        block.view.pointerMoved.addHandler { [weak self] sender, args in
            guard let self, let place = sender as? UIElement, let point = try? args?.getCurrentPoint(place) else { return }
            self.point(at: Self.line(in: lines, y: Double(point.position.y)), in: lines)
        }
        block.view.pointerExited.addHandler { [weak self] _, _ in self?.point(at: nil, in: lines) }
        block.view.pointerPressed.addHandler { [weak self] sender, args in
            guard let self, let args, let place = sender as? UIElement,
                  let point = try? args.getCurrentPoint(place) else { return }
            _ = try? self.view.focus(.pointer)
            let line = Self.line(in: lines, y: Double(point.position.y))
            self.pointed = line
            guard let line, point.properties?.isLeftButtonPressed == true,
                  Double(point.position.x) < 2 * self.gutter else { return }
            args.handled = true
            self.choose(line, extending: ComposerKeys.isShiftDown)
        }
        block.view.contextFlyout = menu
    }

    private static func line(in range: Range<Int>, y: Double) -> Int? {
        let line = range.lowerBound + Int(max(0, y) / lineHeight)
        return range.contains(line) ? line : nil
    }

    private func point(at line: Int?, in range: Range<Int>) {
        guard let block = blocks.firstIndex(where: { $0.lines == range }) else { return }
        pointed = line
        let next = line.flatMap { notes != nil && newCard == nil && lines[$0].commentAnchor != nil ? $0 : nil }
        guard next != plusPlace?.line else { return }
        removePlus()
        guard let next, blocks[block].text != nil else { return }
        let top = Double(next - blocks[block].lines.lowerBound) * Self.lineHeight + 1
        plus.margin = Thickness(left: 3, top: top, right: 0, bottom: 0)
        blocks[block].view.children.append(plus)
        plusPlace = (block, next)
    }

    private func removePlus() {
        if let place = plusPlace, blocks.indices.contains(place.block) { blocks[place.block].view.children.removeAtEnd() }
        plusPlace = nil
    }

    private func drawVisible() {
        let top = Double(view.verticalOffset), height = max(600, Double(view.viewportHeight))
        var y = 0.0
        for place in placed {
            let tall = place.block.map { Double(blocks[$0].lines.count) * Self.lineHeight }
                ?? max(60, place.element.actualHeight + 12)
            defer { y += tall }
            guard let index = place.block else { continue }
            let block = blocks[index], isNear = y < top + height + 500 && y + tall > top - 500
            if isNear, block.text == nil {
                draw(block)
            } else if block.text != nil, y > top + height + 4_000 || y + tall < top - 4_000 {
                if plusPlace?.block == index { removePlus() }
                block.view.children.clear()
                block.text = nil
            }
        }
    }

    private func draw(_ block: Block) {
        connect(block)
        let numbers = Border()
        numbers.background = WindowsTheme.subtleFill.brush
        try? Grid.setColumnSpan(numbers, 2)
        block.view.children.append(numbers)
        let text = Self.words("", tone: .primary)
        for stretch in DiffLineRows.stretches(of: lines, in: block.lines) {
            if let tint = Self.tint(of: stretch.kind) {
                place(tint, over: stretch.lines, in: block)
                block.view.children.append(tint)
            }
            let run = Run()
            run.text = stretch.lines.map { DiffLineRows.shown(lines[$0].text) }.joined(separator: "\n")
                + (stretch.lines.upperBound < block.lines.upperBound ? "\n" : "")
            if let color = Self.color(of: stretch.kind) { run.foreground = color }
            if stretch.kind == .hunkHeader || stretch.kind == .fileHeader { run.fontWeight = UWP.FontWeight(weight: 600) }
            text.inlines.append(run)
        }
        block.chosen.background = WindowsTheme.composerFocusBorder.brush
        block.chosen.isHitTestVisible = false
        block.chosen.verticalAlignment = .top
        block.chosen.opacity = 0.5
        try? Grid.setColumnSpan(block.chosen, 3)
        block.view.children.append(block.chosen)
        for (column, number) in [\DiffLine.oldLine, \DiffLine.newLine].enumerated() {
            let words = Self.words(block.lines.map { lines[$0][keyPath: number].map(String.init) ?? "" }.joined(separator: "\n"),
                                   tone: .secondary)
            words.textAlignment = .right
            words.fontSize = CodeFont.shared.size(11)
            words.margin = Thickness(left: 0, top: Self.textTop, right: 6, bottom: 0)
            words.isHitTestVisible = false
            try? Grid.setColumn(words, Int32(column))
            block.view.children.append(words)
        }
        text.isTextSelectionEnabled = true
        WindowsTheme.dressSelection(of: text)
        text.contextFlyout = menu
        text.margin = Thickness(left: 10, top: Self.textTop, right: 12, bottom: 0)
        text.horizontalAlignment = .left
        try? Grid.setColumn(text, 2)
        block.view.children.append(text)
        block.text = text
        drawChosen(block)
    }

    private static var lineHeight: Double { CodeFont.shared.height(20).rounded() }
    private static var textTop: Double { -lineHeight / 10 }

    private static func words(_ string: String, tone: ConversationStyle.Tone) -> TextBlock {
        let block = SidePanelParts.code(string, tone: tone)
        block.verticalAlignment = .top
        block.lineHeight = lineHeight
        block.lineStackingStrategy = .blockLineHeight
        return block
    }

    private static func tint(of kind: DiffLineKind) -> Border? {
        let brush: SolidColorBrush
        switch kind {
        case .addition: brush = ConversationStyle.green.opacity(lineTint).brush
        case .deletion: brush = ConversationStyle.red.opacity(lineTint).brush
        case .hunkHeader: brush = ConversationStyle.blue.opacity(0.055).brush
        case .fileHeader: brush = WindowsTheme.subtleFill.brush
        case .context, .metadata: return nil
        }
        let tint = Border()
        tint.background = brush
        return tint
    }

    private static func color(of kind: DiffLineKind) -> SolidColorBrush? {
        switch kind {
        case .addition: ConversationStyle.green.solid.brush
        case .deletion: ConversationStyle.red.solid.brush
        case .hunkHeader: ConversationStyle.blue.solid.brush
        case .context, .metadata: WindowsTheme.secondaryText.brush
        case .fileHeader: nil
        }
    }

    private func place(_ element: Border, over range: Range<Int>, in block: Block) {
        element.isHitTestVisible = false
        element.verticalAlignment = .top
        element.height = Double(range.count) * Self.lineHeight
        element.margin = Thickness(left: 0, top: Double(range.lowerBound - block.lines.lowerBound) * Self.lineHeight,
                                   right: 0, bottom: 0)
        try? Grid.setColumnSpan(element, 3)
    }

    private func drawChosen(_ block: Block) {
        let ids = selection?.ids
        let chosen = block.lines.filter { ids?.contains(lines[$0].id) == true }
        block.chosen.visibility = chosen.isEmpty ? .collapsed : .visible
        if let first = chosen.first, let last = chosen.last { place(block.chosen, over: first..<last + 1, in: block) }
    }

    private func choose(_ index: Int, extending: Bool) {
        guard newCard == nil, lines[index].commentAnchor != nil else { return }
        selection = DiffLineSelection.choosing(lines[index].id, extending: extending, from: selection)
        drawSelection()
    }

    private func drawSelection() {
        for block in blocks where block.text != nil { drawChosen(block) }
        let line = selection.flatMap { chosen in lines.first { $0.id == chosen.extent } }
        try? AutomationProperties.setHelpText(view, line?.text ?? "")
    }

    private func take(_ key: UWP.VirtualKey) -> Bool {
        switch key {
        case .down where !ComposerKeys.isControlDown: move(by: 1)
        case .up where !ComposerKeys.isControlDown: move(by: -1)
        case .escape where selection != nil && newCard == nil:
            selection = nil
            drawSelection()
        case .enter:
            guard newCard == nil, let index = selection.flatMap(extentIndex) else { return false }
            startComment(at: index)
        case .c where ComposerKeys.isControlDown:
            guard let file, let selection else { return false }
            ConversationStyle.copy(file.code(from: selection.anchor, to: selection.extent))
        default:
            return false
        }
        return true
    }

    private func extentIndex(_ selection: DiffLineSelection) -> Int? { lines.firstIndex { $0.id == selection.extent } }

    private func move(by step: Int) {
        guard newCard == nil, !lines.isEmpty else { return }
        let start = selection.flatMap(extentIndex).map { $0 + step } ?? firstVisibleLine
        var index = start
        while lines.indices.contains(index), lines[index].commentAnchor == nil { index += step }
        guard lines.indices.contains(index) else { return }
        let id = lines[index].id
        if ComposerKeys.isShiftDown, selection != nil { selection?.extent = id } else { selection = DiffLineSelection(line: id) }
        drawSelection()
        bringIntoView(index)
    }

    private var firstVisibleLine: Int {
        var y = 0.0
        for place in placed {
            let block = place.block.map { blocks[$0] }
            let tall = block.map { Double($0.lines.count) * Self.lineHeight } ?? place.element.actualHeight + 12
            if let block, y + tall > Double(view.verticalOffset) {
                return block.lines.lowerBound + Int(max(0, Double(view.verticalOffset) - y) / Self.lineHeight)
            }
            y += tall
        }
        return 0
    }

    private func isInView(_ card: ReviewCommentCard) -> Bool {
        let top = Double(view.verticalOffset), bottom = top + Double(view.viewportHeight)
        var y = 4.0
        for place in placed {
            let tall = place.block.map { Double(blocks[$0].lines.count) * Self.lineHeight } ?? place.element.actualHeight + 12
            if place.element === card.view { return y >= top && y + tall <= bottom }
            y += tall
        }
        return false
    }

    private func bringIntoView(_ index: Int) {
        var y = 4.0
        for place in placed {
            guard let block = place.block.map({ blocks[$0] }) else {
                y += place.element.actualHeight + 12
                continue
            }
            if block.lines.contains(index) {
                y += Double(index - block.lines.lowerBound) * Self.lineHeight
                break
            }
            y += Double(block.lines.count) * Self.lineHeight
        }
        let top = Double(view.verticalOffset), height = Double(view.viewportHeight)
        if y < top + Self.lineHeight {
            _ = try? view.changeView(nil, max(0, y - Self.lineHeight), nil, true)
        } else if y + 2 * Self.lineHeight > top + height {
            _ = try? view.changeView(nil, y + 2 * Self.lineHeight - height, nil, true)
        }
    }

    private func fillMenu() {
        menu.items.clear()
        guard let file else { return }
        func add(_ title: String, _ action: @escaping @MainActor () -> Void) {
            menu.items.append(TaskActions.item(title, action: action))
        }
        func copies(_ title: String, _ words: String) { add(title) { ConversationStyle.copy(words) } }
        let index = (pointed ?? selection.flatMap(extentIndex)).flatMap { lines.indices.contains($0) ? $0 : nil }
        let marked = index.flatMap { index in blocks.first { $0.lines.contains(index) }?.text?.selectedText } ?? ""
        if !marked.isEmpty { copies(L10n.string("Copy"), marked) }
        let line = index.map { lines[$0] }
        if let line {
            if let selection, selection.anchor != selection.extent, selection.ids.contains(line.id) {
                copies(L10n.string("Copy selected lines"), file.code(from: selection.anchor, to: selection.extent))
            } else if line.commentAnchor != nil {
                copies(L10n.string("Copy line"), file.code(from: line.id, to: line.id))
            }
            if let hunk = file.hunk(containing: line.id) { copies(L10n.string("Copy hunk"), hunk) }
            menu.items.append(MenuFlyoutSeparator())
        }
        copies(L10n.string("Copy path"), file.path)
        if let number = line?.newLine ?? line?.oldLine {
            copies(L10n.string("Copy path and line"), "\(file.path):\(number)")
        }
        if let url {
            menu.items.append(MenuFlyoutSeparator())
            if let openFile {
                let place = DiffFile.url(url, line: line?.newLine)
                add(L10n.string("Open in Files")) { openFile(place) }
            }
            add(L10n.string("Show in File Explorer")) { WindowsFileExplorer.reveal(url) }
        }
        if let index, let line, notes != nil, newCard == nil, line.commentAnchor != nil {
            menu.items.append(MenuFlyoutSeparator())
            add(L10n.string("Request changes")) { [weak self] in self?.startComment(at: index) }
        }
    }
}

extension String {
    var displayColumns: Int {
        utf16.reduce(0) { $0 + ($1 == 9 ? 8 : $1 < 0x1100 ? 1 : 2) }
    }
}
