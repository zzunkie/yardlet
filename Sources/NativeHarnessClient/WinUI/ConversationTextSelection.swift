import Foundation
import UWP
import WindowsFoundation
import WinSDK
import WinUI

@MainActor
final class ConversationTextSelection {
    struct Piece {
        let message: Int
        let texts: FindableTexts
        let key: ConversationFindSegmentKey

        @MainActor var block: TextBlock? { texts.block(at: key) }
        @MainActor var element: FrameworkElement? { texts.element(at: key) }
        @MainActor var isLine: Bool { texts.isLine(key) }
        @MainActor func isSame(as text: ShownText) -> Bool { texts === text.texts && key == text.key }
        @MainActor func isSame(as other: Piece) -> Bool { texts === other.texts && key == other.key }
    }

    private struct Anchor {
        let piece: Piece
        var range: NSRange
        var unit = ConversationTextUnit.character
    }

    private struct Release {
        let time: ContinuousClock.Instant
        let place: Point
        let count: Int

        func isFollowed(at place: Point) -> Bool {
            ContinuousClock.now - time <= ConversationTextSelection.pause
                && !ConversationTextSelection.isDrag(from: self.place, to: place)
        }
    }

    private struct Native: Equatable {
        let start: Int32?
        let end: Int32?

        @MainActor init(_ block: TextBlock?) {
            start = block?.selectionStart?.offset
            end = block?.selectionEnd?.offset
        }
    }

    private static let step = Swift.Duration.milliseconds(16)
    private static let fastest = 36.0
    private static let slack = 16.0
    private static let scrollBar = 16.0
    private nonisolated static let dragLength = 4.0

    private let area: UIElement
    private let scroller: ScrollViewer
    var texts: @MainActor () -> [FindableTexts] = { [] }
    var isMenuOpen = false
    private var focused: TextBlock?
    private var watch: EventCleanup?
    private var anchor: Anchor?
    private var holder: Piece?
    private var released: Release?
    private var third: Task<Void, Never>?
    private var parts: [(piece: Piece, range: NSRange)] = []
    private var isDrawn = false
    private var settled = Native(nil)
    private var isClearing = false
    private var follow: Task<Void, Never>?
    private var known: [Piece]?
    private var lengths: [Int: Int] = [:]
    private var positions: [Int: TextPositions] = [:]

    init(in area: UIElement, scrolledBy scroller: ScrollViewer) {
        self.area = area
        self.scroller = scroller
        area.gotFocus.addHandler { [weak self] _, args in self?.gotFocus(args?.originalSource as? TextBlock) }
        area.lostFocus.addHandler { [weak self] _, _ in self?.lostFocus() }
        scroller.pointerPressed.addHandler { [weak self] _, args in self?.pressed(args) }
        area.pointerCaptureLost.addHandler { [weak self] _, args in
            if args?.originalSource is TextBlock { self?.noteRelease() }
        }
        WholeWords.followClicks(on: area)
        area.previewKeyDown.addHandler { [weak self] _, args in
            guard let args, !args.handled, self?.take(args.key) == true else { return }
            args.handled = true
        }
#if DEBUG
        QATextSelection.follow(self, in: area, scrolledBy: scroller)
#endif
    }

    var words: String {
        guard isDrawn, !parts.isEmpty else { return WholeWords.plain(focused?.selectedText ?? "") }
        return ConversationTextSpan.joined(parts.compactMap { part in
            part.piece.texts.words(at: part.piece.key).map {
                ConversationTextPart(message: part.piece.message, key: part.piece.key, text: $0.text, marker: $0.marker,
                                     range: part.piece.isLine ? NSRange(location: 0, length: $0.text.utf16.count) : part.range)
            }
        })
    }

    func covers(_ block: TextBlock) -> Bool {
        guard isDrawn, let text = block.tag as? ShownText else { return false }
        return parts.contains { $0.piece.isSame(as: text) }
    }

    func contentChanged() {
        known = nil
    }

    func keep<Result>(_ block: TextBlock, during step: () -> Result) -> Result {
        isClearing = true
        defer {
            isClearing = false
            if focused == block { settled = Native(block) }
            contentChanged()
        }
        return step()
    }

    func move(_ key: ConversationFindSegmentKey, of texts: FindableTexts, to range: NSRange) {
        guard let index = parts.firstIndex(where: { $0.piece.texts === texts && $0.piece.key == key }) else { return }
        let old = parts[index].range
        parts[index].range = range
        guard let held = anchor?.range, anchor?.piece.isSame(as: parts[index].piece) == true else { return }
        anchor?.range.location = held.location == old.location ? range.location
            : NSMaxRange(held) == NSMaxRange(old) ? max(0, NSMaxRange(range) - held.length) : held.location
    }

    func forget() {
        follow?.cancel()
        follow = nil
        third?.cancel()
        third = nil
        released = nil
        clear()
        anchor = nil
        known = nil
    }

    func selectAll(around block: TextBlock) {
        try? block.selectAll()
        settled = Native(block)
        guard let text = block.tag as? ShownText else { return }
        contentChanged()
        let pieces = pieces()
        let own = pieces.indices.filter { pieces[$0].texts === text.texts }
        guard let first = own.first, let last = own.last, last > first else { return clear() }
        anchor = Anchor(piece: pieces[first], range: NSRange())
        show(from: .init(piece: first, index: 0), to: .init(piece: last, index: length(of: last, in: pieces)),
             in: pieces)
        note()
    }

    private func pressed(_ args: PointerRoutedEventArgs?) {
        let point = try? args?.getCurrentPoint(scroller)
        guard point?.properties?.isRightButtonPressed != true else { return }
        clear()
        if args?.pointer?.pointerDeviceType != .touch { clearNative() }
        guard follow == nil, let args, args.pointer?.pointerDeviceType == .mouse, let start = point?.position,
              point?.properties?.isLeftButtonPressed == true, let place = (try? args.getCurrentPoint(area))?.position,
              !ComposerKeys.isShiftDown, !ComposerKeys.isControlDown, !ComposerKeys.isAltDown,
              Double(start.x) < scroller.actualWidth - Self.scrollBar,
              isBesideWords(args.originalSource as? DependencyObject) else { return }
        follow(from: start, at: place)
    }

    private func clearNative() {
        guard let focused, !focused.selectedText.isEmpty else { return }
        isClearing = true
        try? focused.select(focused.contentStart, focused.contentStart)
        isClearing = false
        settled = Native(focused)
    }

    private func isBesideWords(_ pressed: DependencyObject?) -> Bool {
        var above = pressed
        while let part = above {
            if part == scroller { return true }
            if part is WinUI.Control || part is TextBlock || part is Image || part is WebView2 { return false }
            above = try? VisualTreeHelper.getParent(part)
        }
        return false
    }

    private func follow(from start: Point, at place: Point) {
        follow = Task { [weak self] in
            var isDragged = false
            while Self.isPressed, !Task.isCancelled {
                try? await Task.sleep(for: Self.step)
                guard let self, !Task.isCancelled else { return }
                if !isDragged { isDragged = self.beginDrag(from: start, at: place) }
                if isDragged, let anchor = self.anchor { self.extend(from: anchor) }
            }
            if isDragged { try? await Task.sleep(for: Self.step * 4) }
            if !Task.isCancelled { self?.settleDrag() }
        }
    }

    private func beginDrag(from start: Point, at place: Point) -> Bool {
        guard let now = PointerPlace.over(scroller), Self.isDrag(from: start, to: now), let point = point(at: place)
        else { return false }
        anchor = Anchor(piece: pieces()[point.piece], range: NSRange(location: point.index, length: 0))
        return true
    }

    nonisolated static func isDrag(from start: Point, to now: Point) -> Bool {
        hypot(Double(now.x - start.x), Double(now.y - start.y)) > dragLength
    }

    private func settleDrag() {
        defer { follow = nil }
        guard let first = parts.first, let block = first.piece.block ?? textBeside(first.piece) else { return }
        if !block.selectedText.isEmpty { try? block.select(block.contentStart, block.contentStart) }
        settled = Native(block)
        follow = nil
        block.focusInPlace(.programmatic)
        draw(true)
        note()
    }

    private func textBeside(_ line: Piece) -> TextBlock? {
        if let text = parts.first(where: { $0.piece.block != nil }) { return text.piece.block }
        let pieces = pieces(), index = pieces.firstIndex { $0.isSame(as: line) } ?? 0
        holder = pieces[..<index].last { $0.block != nil } ?? pieces[index...].first { $0.block != nil }
        return holder?.block
    }

    private func take(_ key: UWP.VirtualKey) -> Bool {
        guard let focused, ComposerKeys.isControlDown, !ComposerKeys.isAltDown else { return false }
        switch key {
        case .c, .insert:
            guard isDrawn, !parts.isEmpty else { return WholeWords.copies(key, from: focused) }
            ConversationStyle.copy(words)
            return true
        case .a:
            guard focused.tag is ShownText else { return false }
            selectAll(around: focused)
            return true
        default:
            return false
        }
    }

    private func gotFocus(_ block: TextBlock?) {
        watch?.dispose()
        watch = nil
        focused = block
        guard let block, block.tag is ShownText else { return }
        watch = block.selectionChanged.addHandler { [weak self] _, _ in self?.nativeChanged() }
        if Self.isPressed, Self.isPointed(at: block) {
            begin()
        } else if let text = block.tag as? ShownText,
                  holder?.isSame(as: text) == true || parts.contains(where: { $0.piece.isSame(as: text) }) {
            settled = Native(block)
            draw(true)
        } else {
            clear()
        }
    }

    private func lostFocus() {
        watch?.dispose()
        watch = nil
        focused = nil
        if !isMenuOpen { draw(false) }
    }

    private func nativeChanged() {
        guard follow == nil, !isClearing, Native(focused) != settled else { return }
        if Self.isPressed {
            begin()
        } else if !parts.isEmpty {
            clear()
        }
    }

    private func noteRelease() {
        guard let place = PointerPlace.over(scroller) else { return released = nil }
        if let last = released, last.isFollowed(at: place) {
            released = Release(time: .now, place: place, count: last.count % 3 + 1)
        } else {
            released = focused?.selectedText.isEmpty == false ? nil : Release(time: .now, place: place, count: 1)
        }
    }

    private func pressedUnit() -> ConversationTextUnit {
        guard let released, focused?.selectedText.isEmpty == false, let place = PointerPlace.over(scroller),
              released.isFollowed(at: place) else { return .character }
        return ConversationTextUnit(clicks: released.count % 3 + 1)
    }

    private func awaitThird(at place: Point) {
        third = Task { [weak self] in
            let end = ContinuousClock.now + Self.pause
            while ContinuousClock.now < end, !Task.isCancelled {
                try? await Task.sleep(for: Self.step)
                guard let self, !Task.isCancelled, self.follow == nil else { return }
                guard Self.isPressed else { continue }
                guard let now = PointerPlace.over(self.scroller), !Self.isDrag(from: place, to: now) else { return }
                return self.begin(by: .paragraph)
            }
        }
    }

    private func begin(by unit: ConversationTextUnit? = nil) {
        guard follow == nil, let origin = focused?.tag as? ShownText else { return }
        let held = ComposerKeys.isShiftDown ? anchor.flatMap { $0.piece.isSame(as: origin) ? nil : $0 } : nil
        let unit = unit ?? pressedUnit(), place = PointerPlace.over(scroller)
        if held == nil { clear() }
        contentChanged()
        follow = Task { [weak self] in
            while Self.isPressed, !Task.isCancelled {
                try? await Task.sleep(for: Self.step)
                self?.extend(from: origin, by: unit, or: held)
            }
            try? await Task.sleep(for: Self.step * 4)
            guard !Task.isCancelled, let self else { return }
            self.settle(at: origin, by: unit)
            if unit == .word, self.parts.isEmpty, let place { self.awaitThird(at: place) }
        }
    }

    private func extend(from origin: ShownText, by unit: ConversationTextUnit, or held: Anchor?) {
        guard let block = focused, let point = PointerPlace.over(block) else { return }
        if let held { return extend(from: held) }
        scrollAlong()
        let isInside = point.x >= 0 && Double(point.x) <= block.actualWidth
            && point.y >= 0 && Double(point.y) <= block.actualHeight
        guard !isInside || !parts.isEmpty else { return }
        let pieces = pieces()
        guard let place = PointerPlace.over(area), let target = reach(place, by: unit, in: pieces),
              let index = pieces.firstIndex(where: { $0.isSame(as: origin) }) else { return }
        guard target.piece != index else { return clear() }
        let end = target.piece > index || unit != .character ? block.selectionStart : block.selectionEnd
        guard let pressed = positions(of: index, in: pieces)?.index(of: end) else { return }
        let anchor = Anchor(piece: pieces[index], range: self.unit(unit, at: pressed, of: pieces[index]), unit: unit)
        self.anchor = anchor
        show(from: (index, anchor.range), to: target, in: pieces)
    }

    private func extend(from held: Anchor) {
        scrollAlong()
        let pieces = pieces()
        guard let place = PointerPlace.over(area), let target = reach(place, by: held.unit, in: pieces),
              let index = pieces.firstIndex(where: { $0.isSame(as: held.piece) }) else { return }
        show(from: (index, held.range), to: target, in: pieces)
    }

    private func show(from anchor: (piece: Int, range: NSRange), to focus: (piece: Int, range: NSRange), in pieces: [Piece]) {
        let ends = ConversationTextSpan.ends(anchor, focus)
        show(from: ends.start, to: ends.end, in: pieces)
    }

    private func reach(_ place: Point, by unit: ConversationTextUnit, in pieces: [Piece]) -> (piece: Int, range: NSRange)? {
        guard let (point, isPast) = locate(place, in: pieces) else { return nil }
        let piece = pieces[point.piece]
        if isPast { return (point.piece, NSRange(location: point.index, length: 0)) }
        if piece.isLine { return (point.piece, NSRange(location: 0, length: length(of: point.piece, in: pieces))) }
        return (point.piece, self.unit(unit, at: point.index, of: piece))
    }

    private func unit(_ unit: ConversationTextUnit, at index: Int, of piece: Piece) -> NSRange {
        guard unit != .character, let text = piece.texts.words(at: piece.key)?.text
        else { return NSRange(location: index, length: 0) }
        return unit.range(at: index, in: text)
    }

    private func settle(at origin: ShownText, by unit: ConversationTextUnit) {
        follow = nil
        settled = Native(focused)
        guard parts.isEmpty else { return note() }
        guard let texts = origin.texts, let block = focused, let index = TextPositions(block)?.index(of: block.selectionStart)
        else { return }
        let piece = Piece(message: 0, texts: texts, key: origin.key)
        anchor = Anchor(piece: piece, range: self.unit(unit, at: index, of: piece), unit: unit)
    }

    private func scrollAlong() {
        guard let place = PointerPlace.over(scroller) else { return }
        let y = Double(place.y), height = scroller.viewportHeight
        let past = y < 0 ? y : max(0, y - height)
        guard past != 0 else { return }
        let step = min(Self.fastest, max(1, abs(past) / 4))
        let target = min(max(0, scroller.verticalOffset + (past < 0 ? -step : step)), scroller.scrollableHeight)
        if target != scroller.verticalOffset { _ = try? scroller.changeView(nil, target, nil, true) }
    }

    private func pieces() -> [Piece] {
        if let known { return known }
        let pieces = texts().enumerated().flatMap { message, texts in
            texts.selectable().map { Piece(message: message, texts: texts, key: $0) }
        }
        known = pieces
        lengths = [:]
        positions = [:]
        return pieces
    }

    private func length(of index: Int, in pieces: [Piece]) -> Int {
        if let length = lengths[index] { return length }
        let length = pieces[index].texts.words(at: pieces[index].key)?.text.utf16.count ?? 0
        lengths[index] = length
        return length
    }

    private func positions(of index: Int, in pieces: [Piece]) -> TextPositions? {
        if let positions = positions[index] { return positions }
        let made = pieces[index].block.flatMap(TextPositions.init)
        positions[index] = made
        return made
    }

    private func corner(of piece: Piece) -> Point? {
        try? piece.element?.transformToVisual(area)?.transformPoint(Point(x: 0, y: 0))
    }

    func point(at place: Point) -> ConversationTextPoint? {
        contentChanged()
        return point(at: place, in: pieces())
    }

    private func point(at place: Point, in pieces: [Piece]) -> ConversationTextPoint? {
        locate(place, in: pieces)?.point
    }

    private func locate(_ place: Point, in pieces: [Piece]) -> (point: ConversationTextPoint, isPast: Bool)? {
        guard !pieces.isEmpty else { return nil }
        var low = 0, high = pieces.count
        while low < high {
            let middle = (low + high) / 2
            guard let corner = corner(of: pieces[middle]) else { return nil }
            if corner.y <= place.y { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { return (.init(piece: 0, index: 0), true) }
        var index = low - 1
        guard var corner = corner(of: pieces[index]) else { return nil }
        while index > 0, corner.x > place.x, let before = self.corner(of: pieces[index - 1]), abs(before.y - corner.y) <= 2 {
            index -= 1
            corner = before
        }
        let piece = pieces[index]
        guard let element = piece.element, let text = piece.texts.words(at: piece.key)?.text else { return nil }
        let inside = Point(x: place.x - corner.x, y: place.y - corner.y), isPast = Double(inside.y) > element.actualHeight
        if piece.isLine, !isPast { return (.init(piece: index, index: 0), false) }
        guard !isPast, let positions = positions(of: index, in: pieces) else {
            return (.init(piece: index, index: length(of: index, in: pieces)), true)
        }
        return (.init(piece: index, index: ConversationTextSpan.whole(positions.index(at: inside), in: text)), false)
    }

    func show(from start: ConversationTextPoint, to end: ConversationTextPoint) {
        show(from: start, to: end, in: pieces())
        note()
    }

#if DEBUG
    func chooseWord(at place: Point) -> String {
        guard let point = point(at: place), let block = pieces()[point.piece].block, let positions = TextPositions(block)
        else { return "" }
        positions.select(NSRange(location: point.index, length: 1), in: block)
        WholeWords.chooseWord(in: block)
        return WholeWords.plain(block.selectedText)
    }
#endif

    private func show(from start: ConversationTextPoint, to end: ConversationTextPoint, in pieces: [Piece]) {
        let before = parts
        parts = ConversationTextSpan.ranges(from: start, to: end) { length(of: $0, in: pieces) }
            .map { (pieces[$0.piece], $0.range) }
        isDrawn = true
        draw(clearing: before)
    }

    private func clear() {
        let before = parts
        parts = []
        holder = nil
        isDrawn = false
        draw(clearing: before)
    }

    private func draw(_ shows: Bool) {
        guard shows != isDrawn, !parts.isEmpty else { return }
        isDrawn = shows
        draw(clearing: parts)
    }

    private func draw(clearing before: [(piece: Piece, range: NSRange)]) {
        var ranges: [ObjectIdentifier: (texts: FindableTexts, ranges: [ConversationFindSegmentKey: NSRange])] = [:]
        for part in before { ranges[ObjectIdentifier(part.piece.texts)] = (part.piece.texts, [:]) }
        for part in isDrawn ? parts : [] {
            ranges[ObjectIdentifier(part.piece.texts), default: (part.piece.texts, [:])].ranges[part.piece.key] = part.range
        }
        for entry in ranges.values { entry.texts.select(entry.ranges) }
    }

    private func note() {
        let characters = parts.reduce(0) { $0 + $1.range.length }
        QAEventLog.shared.write("conversation selection: \(parts.count) texts, \(characters) characters")
    }

    private static func isPointed(at block: TextBlock) -> Bool {
        guard let point = PointerPlace.over(block) else { return false }
        let x = Double(point.x), y = Double(point.y)
        return x >= -slack && y >= -slack && x <= block.actualWidth + slack && y <= block.actualHeight + slack
    }

    static func isPressed(on block: TextBlock) -> Bool {
        isPressed && ScreenReader.isInFront(block) && (block.focusState != .unfocused || isPointed(at: block))
    }

    private nonisolated static let pause = Swift.Duration.milliseconds(Int(GetDoubleClickTime()))

    static var isPressed: Bool {
        GetAsyncKeyState(GetSystemMetrics(SM_SWAPBUTTON) == 0 ? VK_LBUTTON : VK_RBUTTON) < 0
    }
}
