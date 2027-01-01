import Foundation
import UWP
import WinAppSDK
@preconcurrency import WindowsFoundation
import WinSDK
import WinUI

@MainActor
final class NoteBox {
    private static let undoLimit: UInt32 = 1_000
    private static let pause: Swift.Duration = .milliseconds(250)
    private static let lineSpacing: Float = 1.25

    let box = RichEditBox()
    var onEdit: @MainActor (String) -> Void = { _ in }
    var onSelection: @MainActor () -> Void = {}
    var onSettled: @MainActor () -> Void = {}
    var onLink: @MainActor (URL) -> Void = { _ in }
    var onPainted: @MainActor () -> Void = {}
    var onRevise: (@MainActor () -> Void)?
    private(set) var current = "" { didSet { count = current.utf16.count } }
    private(set) var count = 0
    private(set) var isFilling = false
    private(set) var isComposing = false
    private(set) var isFaithful = true
    private var isTaking = false
    private var hasNewWords = false
    private var isCheckDue = false
    private var continuesTypedLine = false
    private var filling: Task<Void, Never>?
    private var reading: Task<Void, Never>?
    private let typing = DraftTyping()
    private let paint: NoteBoxPaint
    private var stepsHoldOldInks = false
    private var ink: UWP.Color?

    init() {
        paint = NoteBoxPaint(box)
        ComposerParts.styleBare(box)
        _ = box.resources?.insert("TextControlThemeMinHeight", 0.0)
        box.minHeight = 0
        box.fontSize = Double(DesignTypeMetrics.writingBody)
        box.textWrapping = .wrap
        box.acceptsReturn = true
        box.isSpellCheckEnabled = false
        box.isTextPredictionEnabled = false
        box.disabledFormattingAccelerators = .all
        box.clipboardCopyFormat = .plainText
        box.selectionFlyout = nil
        box.contextFlyout = menu()
        box.selectionHighlightColor = WindowsTheme.selection.brush
        box.selectionHighlightColorWhenNotFocused = WindowsTheme.selection.brush
        box.verticalAlignment = .stretch
        box.horizontalAlignment = .stretch
        try? ScrollViewer.setVerticalScrollBarVisibility(box, .auto)
        try? ScrollViewer.setHorizontalScrollBarVisibility(box, .disabled)
        try? AutomationProperties.setName(box, L10n.string("Note text"))
        fit(width: 0)
        follow()
    }

    var canEdit: Bool { isFaithful && !isFilling }

    var selection: NSRange {
        guard let selection = box.document.selection else { return NSRange(location: 0, length: 0) }
        let last = count
        let ends = [Int(selection.startPosition), Int(selection.endPosition)].map { min(max(0, $0), last) }.sorted()
        return NSRange(location: ends[0], length: ends[1] - ends[0])
    }

    var words: String { isFaithful ? current : NoteBoxText.source(read()) }

    func frame(of range: Range<Int>) -> WindowsFoundation.Rect? {
        var frame = WindowsFoundation.Rect(x: 0, y: 0, width: 0, height: 0), hit: Int32 = 0
        guard let words = try? box.document.getRange(Int32(range.lowerBound), Int32(range.upperBound)),
              (try? words.getRect(.none, &frame, &hit)) != nil else { return nil }
        return frame
    }

    private func follow() {
        box.sizeChanged.addHandler { [weak self] _, change in
            guard let change, change.newSize.width != change.previousSize.width else { return }
            self?.fit(width: Double(change.newSize.width))
        }
        box.textChanging.addHandler { [weak self] _, args in
            if let self, args?.isContentChanging == true, !self.isTaking { self.hasNewWords = true }
        }
        box.textChanged.addHandler { [weak self] _, _ in self?.changed() }
        box.selectionChanged.addHandler { [weak self] _, _ in
            guard let self, !self.isTaking, !self.paint.isPainting else { return }
            if !self.hasNewWords { self.paint.caretMoved() }
            self.onSelection()
        }
        box.textCompositionStarted.addHandler { [weak self] _, _ in self?.isComposing = true }
        box.textCompositionEnded.addHandler { [weak self] _, _ in self?.composed() }
        box.lostFocus.addHandler { [weak self] _, _ in
            if self?.isComposing == true { self?.composed() }
        }
        box.paste.addHandler { [weak self] _, args in
            guard let self, let args, !args.handled else { return }
            args.handled = true
            self.paste()
        }
        box.previewKeyDown.addHandler { [weak self] _, args in
            if let args { self?.pressed(args) }
        }
        box.tapped.addHandler { [weak self] _, args in
            if let args { self?.tapped(args) }
        }
        DroppedWords.take(on: box) { [weak self] _ in
            guard let self, self.canEdit, !self.isComposing else { return nil }
            return { [weak self] in self?.drop($0, at: $1) }
        }
        paint.onPainted = { [weak self] in self?.onPainted() }
        paint.mayPaint = { [weak self] in
            guard let self else { return false }
            guard self.canEdit, !self.isTaking, !self.isComposing else { return false }
            return self.stepsHoldOldInks || !self.canStep(back: false)
        }
        box.loaded.addHandler { [weak self] _, _ in self?.renewPaint() }
        box.actualThemeChanged.addHandler { [weak self] _, _ in self?.renewPaint() }
        WindowsTheme.followColors(self) { [weak self] in self?.renewPaint() }
        CodeFont.shared.follow(self) { [weak self] in self?.renewPaint() }
        typing.keep = { [weak self] in self?.sync() }
        HeldKeys.repeats(in: box)
    }

    private func renewPaint() {
        Task { [weak self] in
            guard let self else { return }
            let now = WindowsTheme.text.brush.color, isNew = self.ink.map { $0 != now } ?? false
            self.ink = now
            guard isNew else { return self.paint.renew() }
            if self.canStep(back: true) || self.canStep(back: false) { self.stepsHoldOldInks = true }
            self.box.foreground = SolidColorBrush(now)
            try? await Task.sleep(for: Self.pause)
            self.paint.renew()
        }
    }

    private func fit(width: Double) {
        let side = NoteBoxText.column(width: width)
        box.padding = DesignParts.sides(side, NotesLook.above, side, NotesLook.below)
    }

    func put(_ text: String) {
        filling?.cancel()
        reading?.cancel()
        filling = nil
        isTaking = true
        isFilling = true
        isFaithful = true
        isComposing = false
        continuesTypedLine = false
        hasNewWords = false
        box.document.undoLimit = 0
        box.isReadOnly = false
        spaceLines()
        let pieces = NoteBoxText.pieces(of: NoteBoxText.shown(text))
        try? box.document.setText(.none, "")
        if let plain = (try? box.document.getDefaultCharacterFormat()).flatMap({ try? $0.getClone() }) {
            try? box.document.getRange(0, 1)?.characterFormat.setClone(plain)
        }
        try? box.document.setText(.none, pieces.first ?? "")
        current = ""
        guard pieces.count > 1 else { return filled(text) }
        box.isReadOnly = true
        filling = Task { [weak self] in
            for piece in pieces.dropFirst() {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled, let self else { return }
                self.append(piece)
            }
            if !Task.isCancelled { self?.filled(text) }
        }
    }

    private func append(_ piece: String) {
        box.isReadOnly = false
        let end = max(0, Int32(box.document.selection?.storyLength ?? 1) - 1)
        try? box.document.getRange(end, end)?.setText(.none, piece)
        box.isReadOnly = true
    }

    private func filled(_ text: String) {
        filling = nil
        isFilling = false
        isFaithful = NoteBoxText.source(read()).isSameText(as: text)
        current = text
        box.isReadOnly = !isFaithful
        try? box.document.selection.setRange(0, 0)
        box.document.undoLimit = Self.undoLimit
        try? box.document.clearUndoRedoHistory()
        isTaking = false
        stepsHoldOldInks = false
        paint.put(isFaithful ? text : "")
        paint.settle()
        onSettled()
    }

    private func spaceLines() {
        guard let format = try? box.document.getDefaultParagraphFormat() else { return }
        try? format.setLineSpacing(.multiple, Self.lineSpacing)
        try? box.document.setDefaultParagraphFormat(format)
    }

    private func read() -> String {
        var words = ""
        try? box.document.getText(.none, &words)
        return words
    }

    private func changed() {
        guard !isTaking else { return }
        guard count > NoteBoxText.quickLetters else {
            guard !hasNewWords else { return takeTyped() }
            return checkSoon()
        }
        guard hasNewWords else { return }
        reading?.cancel()
        reading = Task { [weak self] in
            try? await Task.sleep(for: Self.pause)
            if !Task.isCancelled { self?.takeTyped() }
        }
    }

    private func checkSoon() {
        guard !isCheckDue else { return }
        isCheckDue = true
        Task { [weak self] in
            self?.isCheckDue = false
            self?.takeTyped()
        }
    }

    func sync() {
        guard !isTaking, canEdit else { return }
        reading?.cancel()
        hasNewWords = false
        let next = NoteBoxText.source(read())
        guard !next.isSameText(as: current) else { return }
        current = next
        paint.take(next)
        onEdit(next)
        paint.settle()
    }

    private func takeTyped() {
        sync()
        guard continuesTypedLine, canEdit, !isComposing, !isTaking else { return }
        let caret = selection
        guard caret.length == 0, caret.location > 0,
              (current as NSString).character(at: caret.location - 1) == 10 else { return }
        continuesTypedLine = false
        if let next = NoteBoxText.continuation(typedIn: current, caret: caret.location) { goOn(next) }
    }

    private func goOn(_ next: (range: NSRange, replacement: String)) {
        let end = next.range.location + next.replacement.utf16.count
        replace(next.range, with: next.replacement, selecting: NSRange(location: end, length: 0))
    }

    private func composed() {
        isComposing = false
        Task { [weak self] in
            guard let self, !self.isComposing else { return }
            self.takeTyped()
            self.paint.settle()
            self.onSettled()
        }
    }

    @discardableResult
    func replace(_ range: NSRange, with words: String, selecting next: NSRange? = nil) -> Bool {
        guard canEdit, !isComposing, let document = box.document, NSMaxRange(range) <= count,
              let place = try? document.getRange(Int32(range.location), Int32(NSMaxRange(range))) else { return false }
        try? document.beginUndoGroup()
        let isSet = (try? place.setText(.none, NoteBoxText.shown(words))) != nil
        try? document.endUndoGroup()
        sync()
        if let next { show(next) }
        return isSet
    }

    func select(_ range: NSRange) {
        let range = NoteBoxText.clamped(range, to: count)
        try? box.document.selection.setRange(Int32(range.location), Int32(NSMaxRange(range)))
    }

    func show(_ range: NSRange) {
        select(range)
        try? box.document.selection.scrollIntoView(.none)
    }

    func focus() { WindowKeyboard.give(to: box) }

    private func drop(_ words: String, at point: Point?) {
        sync()
        let under = point.flatMap { try? box.document.getRangeFromPoint($0, .clientCoordinates) }
        let start = min(under.map { Int($0.startPosition) } ?? NSMaxRange(selection), count)
        let end = NSRange(location: start + words.utf16.count, length: 0)
        replace(NSRange(location: start, length: 0), with: words, selecting: end)
        _ = try? box.focus(.programmatic)
    }

    private func paste() {
        guard canEdit else { return }
        try? box.document.selection.paste(CF_UNICODETEXT)
    }

    private func copy(cuts: Bool) {
        sync()
        let range = selection
        guard range.length > 0 else { return }
        let words = (current as NSString).substring(with: range)
        guard ConversationStyle.copy(words), cuts else { return }
        replace(range, with: "", selecting: NSRange(location: range.location, length: 0))
    }

    private func canStep(back: Bool) -> Bool {
        (try? back ? box.document.canUndo() : box.document.canRedo()) ?? false
    }

    private func move(back: Bool) -> Bool {
        guard canStep(back: back) else { return false }
        return (try? back ? box.document.undo() : box.document.redo()) != nil
    }

    private func step(back: Bool) {
        guard canEdit, !isComposing else { return }
        sync()
        let before = current
        var left = Int(Self.undoLimit)
        func stays(_ text: String) -> Bool { NoteBoxText.source(read()).isSameText(as: text) }
        while left > 0, stays(before), move(back: back) { left -= 1 }
        let reached = NoteBoxText.source(read())
        if back, reached.isSameText(as: before) { while left < Int(Self.undoLimit), move(back: false) { left += 1 } }
        while !back, left > 0, !reached.isSameText(as: before), move(back: false) {
            left -= 1
            guard !stays(reached) else { continue }
            _ = move(back: true)
            break
        }
        sync()
        if stepsHoldOldInks { paint.lookAgain() }
    }

    private func pressed(_ args: KeyRoutedEventArgs) {
        guard let press = TaskKeys.terminalPress(args.key.rawValue) else { return }
        let chord = WindowsKeyChord(press)
        continuesTypedLine = isComposing && chord == WindowsKeyChord(VK_RETURN)
        guard !NoteBoxText.formats(chord) else { return args.handled = true }
        guard !isComposing else { return }
        switch (chord.key, chord.control, chord.shift, chord.alt) {
        case (0x5A, true, _, false), (0x59, true, false, false), (VK_BACK, false, false, true):
            args.handled = true
            step(back: chord.key != 0x59 && (chord.key != 0x5A || !chord.shift))
        case (VK_RETURN, true, false, false):
            args.handled = true
            sync()
            if !toggleTask(at: selection.location) { breakLine() }
        case (VK_RETURN, _, true, false):
            args.handled = true
            breakLine()
        case (VK_RETURN, false, false, false):
            sync()
            guard canEdit, let next = NoteBoxText.continuation(of: current, at: selection) else { return }
            args.handled = true
            goOn(next)
        default: return
        }
    }

    private func breakLine() {
        if canEdit { try? box.document.selection.typeText("\r") }
    }

    @discardableResult
    private func toggleTask(at place: Int) -> Bool {
        guard canEdit, let task = NoteBoxText.task(at: place, in: current) else { return false }
        let kept = selection
        return replace(task.box, with: task.replacement, selecting: kept)
    }

    private func tapped(_ args: TappedRoutedEventArgs) {
        guard let (place, point) = place(of: args) else { return }
        sync()
        if TaskKeys.isControlDown {
            guard let link = NoteBoxText.link(at: place, in: current) else { return }
            args.handled = true
            return onLink(link)
        }
        guard selection.length == 0, let task = NoteBoxText.task(at: place, in: current), covers(task.box, point) else { return }
        args.handled = true
        toggleTask(at: place)
    }

    private func place(of args: TappedRoutedEventArgs) -> (place: Int, point: Point)? {
        guard let point = try? args.getPosition(box) else { return nil }
        let inside = DroppedWords.inText(point, of: box)
        guard let under = try? box.document.getRangeFromPoint(inside, .clientCoordinates) else { return nil }
        return (Int(under.startPosition), inside)
    }

    private func covers(_ range: NSRange, _ point: Point) -> Bool {
        guard let frame = frame(of: range.location..<NSMaxRange(range)) else { return false }
        return (frame.x - 2...frame.x + frame.width + 2).contains(point.x) && (frame.y...frame.y + frame.height).contains(point.y)
    }

    private func menu() -> MenuFlyout {
        let menu = DesignMenus.menu(of: .notes)
        menu.items.append(MenuFlyoutItem())
        menu.opening.addHandler { [weak self] sender, _ in
            guard let self, let menu = sender as? MenuFlyout else { return }
            self.fill(menu)
            DesignMenus.dress(menu, of: .notes)
        }
        return menu
    }

    private func fill(_ menu: MenuFlyout) {
        sync()
        menu.items.clear()
        func add(_ title: String, _ glyph: String, _ key: String? = nil, isEnabled: Bool = true,
                 _ action: @escaping @MainActor () -> Void) {
            let item = ComposerParts.menuItem(title, glyph: glyph, keys: key.map { "Ctrl+\($0)" }, action: action)
            item.isEnabled = isEnabled
            menu.items.append(item)
        }
        let range = selection, isMarked = range.length > 0, count = count
        if isMarked, canEdit, let onRevise { add(L10n.string("Revise with AI"), "\u{E945}") { onRevise() } }
        if let link = NoteBoxText.link(at: range.location, in: current) {
            add(L10n.string("Open Link"), "\u{E8A7}") { [weak self] in self?.onLink(link) }
        }
        if !isMarked, canEdit, let task = NoteBoxText.task(at: range.location, in: current) {
            let title = L10n.string(task.replacement == "[x]" ? "Mark as done" : "Mark as not done")
            add(title, "\u{E73A}", "Enter") { [weak self] in self?.toggleTask(at: range.location) }
        }
        if menu.items.size > 0 { menu.items.append(MenuFlyoutSeparator()) }
        if isMarked, canEdit { add(L10n.string("Cut"), "\u{E8C6}", "X") { [weak self] in self?.copy(cuts: true) } }
        if isMarked { add(L10n.string("Copy"), "\u{E8C8}", "C") { [weak self] in self?.copy(cuts: false) } }
        if canEdit {
            let holdsText = IsClipboardFormatAvailable(UINT(CF_UNICODETEXT))
            add(L10n.string("Paste"), "\u{E77F}", "V", isEnabled: holdsText) { [weak self] in self?.paste() }
        }
        if canEdit, canStep(back: true) {
            add(L10n.string("Undo"), "\u{E7A7}", "Z") { [weak self] in self?.step(back: true) }
        }
        if canEdit, canStep(back: false) {
            add(L10n.string("Redo"), "\u{E7A6}", "Y") { [weak self] in self?.step(back: false) }
        }
        if count > 0 {
            add(L10n.string("Select All"), "\u{E8B3}", "A") { [weak self] in self?.select(NSRange(location: 0, length: count)) }
        }
    }
}
