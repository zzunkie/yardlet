import Foundation
import UWP
import WinAppSDK
@preconcurrency import WindowsFoundation
import WinSDK
import WinUI

@MainActor
final class FileEditor {
    let box = RichEditBox()
    var onEdit: @MainActor (String) -> Void = { _ in }
    var onTake: @MainActor () -> Void = {}
    var latest: @MainActor () -> String? = { nil }
    var onSave: @MainActor () -> Void = {}
    var onLines: @MainActor (Int) -> Void = { _ in }
    var keepingPlace: @MainActor (() -> Void) -> Void = { $0() }
    private let text: EditableFileText
    private(set) var current: String { didSet { knownStarts = nil } }
    private var knownStarts: [Int]?
    private var agreed: String
    private var colored: Foundation.UUID?
    private var paint: FileEditorPaint?
    private var hasNewWords = false
    private var isCheckDue = false
    private var isTaking = false
    private var isBehind = false
    private var waiting: WorkspaceFileDocument?
    private let typing = DraftTyping()
    private static let keysThatMove = [VK_LEFT, VK_UP, VK_RIGHT, VK_DOWN, VK_HOME, VK_END, VK_PRIOR, VK_NEXT, VK_ESCAPE]

    init?(_ document: WorkspaceFileDocument) {
        guard document.isEditable, document.sourceDigest != nil, let text = EditableFileText(document.text) else { return nil }
        self.text = text
        current = text.shown
        agreed = document.text
        ComposerParts.styleBare(box)
        box.minHeight = 0
        box.textWrapping = .noWrap
        box.isSpellCheckEnabled = false
        box.isTextPredictionEnabled = false
        box.disabledFormattingAccelerators = .all
        box.clipboardCopyFormat = .plainText
        box.verticalAlignment = .stretch
        try? ScrollViewer.setHorizontalScrollMode(box, .enabled)
        try? ScrollViewer.setHorizontalScrollBarVisibility(box, .auto)
        try? ScrollViewer.setVerticalScrollMode(box, .enabled)
        try? ScrollViewer.setVerticalScrollBarVisibility(box, .auto)
        try? AutomationProperties.setName(box, document.path)
        applyFont()
        try? box.document.setText(.none, text.shown)
        spaceLines()
        guard read() == text.shown else { return nil }
        paint = FileEditorPaint(box, count: current.utf16.count) { [weak self] in self?.read() ?? "" }
        paint?.keepingPlace = { [weak self] change in self?.keepingPlace(change) ?? change() }
        color(document)
        box.textChanging.addHandler { [weak self] _, args in
            guard let self, args?.isContentChanging == true, !self.isTaking, self.paint?.isPainting != true else { return }
            self.hasNewWords = true
        }
        box.textChanged.addHandler { [weak self] _, _ in self?.changed() }
        box.textCompositionEnded.addHandler { [weak self] _, _ in
            Task { @MainActor in self?.composed() }
        }
        box.paste.addHandler { [weak self] _, args in
            guard let self, let args, !args.handled else { return }
            args.handled = true
            self.paint?.finish()
            try? self.box.document.selection.paste(CF_UNICODETEXT)
        }
        box.contextMenuOpening.addHandler { [weak self] _, _ in self?.paint?.finish() }
        box.dragEnter.addHandler { [weak self] _, _ in self?.paint?.finish() }
        box.previewKeyDown.addHandler { [weak self] _, args in
            if !Self.onlyMoves(args) { self?.paint?.finish() }
            self?.pressed(args)
        }
        DroppedWords.take(on: box) { [weak self] _ in
            guard let self, !self.box.isReadOnly, self.paint?.isComposing != true else { return nil }
            return { [weak self] in
                self?.paint?.finish()
                self?.drop($0, at: $1)
            }
        }
        typing.keep = { [weak self] in self?.edited() }
        HeldKeys.repeats(in: box)
    }

    var lineCount: Int { EditableFileText.lineCount(of: current) }

    @discardableResult
    func color(_ document: WorkspaceFileDocument) -> Bool {
        guard document.highlightID != colored else {
            paint?.paint()
            return true
        }
        edited()
        if document.text != text.source(from: current) {
            if let newest = latest(), newest != document.text { return true }
            guard paint?.isComposing != true else {
                waiting = document
                return true
            }
            guard take(document.text) else { return false }
        }
        waiting = nil
        colored = document.highlightID
        agreed = document.text
        guard !document.awaitsHighlight else { return true }
        paint?.show(FileColors.shown(document), in: current)
        return true
    }

    private func take(_ source: String) -> Bool {
        let next = EditableFileText.shown(source), change = EditableFileText.change(from: current, to: next)
        guard read() == current,
              let place = try? box.document.getRange(Int32(change.range.lowerBound), Int32(change.range.upperBound))
        else { return false }
        isTaking = true
        defer { isTaking = false }
        var isSet = false
        keepingPlace { isSet = (try? place.setText(.none, change.words)) != nil }
        let shown = read(), lines = lineCount
        paint?.edited(from: current, to: shown)
        current = shown
        if lineCount != lines { onLines(lineCount) }
        isBehind = !isSet || shown != next
        guard !isBehind else { return false }
        agreed = source
        onTake()
        return true
    }

    func put(_ next: String, caret: Int) -> Bool {
        guard !isTaking, !isBehind, waiting == nil, paint?.isComposing != true,
              read().isSameText(as: current) else { return false }
        if !next.isSameText(as: current) {
            let change = EditableFileText.change(from: current, to: next)
            guard let document = box.document,
                  let place = try? document.getRange(Int32(change.range.lowerBound), Int32(change.range.upperBound))
            else { return false }
            paint?.finish()
            try? document.beginUndoGroup()
            let isSet = (try? place.setText(.none, change.words)) != nil
            try? document.endUndoGroup()
            guard isSet else { return false }
            let end = change.range.lowerBound + change.words.utf16.count
            selected = end..<end
            edited()
        }
        selected = caret..<caret
        return true
    }

    private func drop(_ words: String, at point: Point?) {
        guard let document = box.document else { return }
        let under = point.flatMap { try? document.getRangeFromPoint($0, .clientCoordinates) }
        let start = Int32(min(under.map { Int($0.startPosition) } ?? selected.upperBound, current.utf16.count))
        guard let place = try? document.getRange(start, start) else { return }
        try? document.beginUndoGroup()
        try? place.setText(.none, words.replacingOccurrences(of: "\n", with: "\r"))
        try? document.endUndoGroup()
        let end = start + Int32(words.utf16.count)
        try? document.selection.setRange(end, end)
        _ = try? box.focus(.programmatic)
    }

    private func composed() {
        guard paint?.isComposing != true else { return }
        edited()
        if isBehind { _ = take(latest() ?? agreed) }
        guard let waiting else { return }
        self.waiting = nil
        color(waiting)
    }

    func applyFont() {
        box.fontFamily = CodeFont.shared.family()
        box.fontSize = CodeFont.shared.size(12)
        spaceLines()
    }

    private func spaceLines() {
        let points = Float(FileLines.height * 0.75)
        if let format = try? box.document.getDefaultParagraphFormat() {
            try? format.setLineSpacing(.exactly, points)
            try? box.document.setDefaultParagraphFormat(format)
        }
        if let format = try? box.document.getRange(0, Int32.max)?.paragraphFormat {
            try? format.setLineSpacing(.exactly, points)
        }
    }

    func focus(line: Int?, column: Int?) {
        _ = try? box.focus(.programmatic)
        guard let line else { return }
        let place = EditableFileText.place(line: line, column: column ?? 1, in: lineStarts, length: current.utf16.count)
        let start = Int32(place)
        try? box.document.selection.setRange(start, start)
    }

    var lineStarts: [Int] {
        if let knownStarts { return knownStarts }
        let starts = [0] + current.utf16.enumerated().lazy.filter { $0.element == 13 }.map { $0.offset + 1 }
        knownStarts = starts
        return starts
    }

    var selected: Range<Int> {
        get {
            guard let selection = box.document.selection else { return 0..<0 }
            let ends = [Int(selection.startPosition), Int(selection.endPosition)].sorted()
            return ends[0]..<ends[1]
        }
        set { try? box.document.selection.setRange(Int32(newValue.lowerBound), Int32(newValue.upperBound)) }
    }

    var caret: Int {
        guard let selection = box.document.selection else { return 0 }
        let isAtStart = selection.options.rawValue & SelectionOptions.startActive.rawValue != 0
        return Int(isAtStart ? selection.startPosition : selection.endPosition)
    }

    func row(at offset: Int) -> Int {
        let starts = lineStarts
        return max(0, FileRows.first(in: starts.indices) { starts[$0] > offset } - 1)
    }

    var lineHeight: Double? {
        let starts = lineStarts
        guard let first = frame(at: 0), first.height > 0 else { return nil }
        guard starts.count > 1, let last = starts.last, let end = frame(at: last), end.y > first.y else { return Double(first.height) }
        return Double(end.y - first.y) / Double(starts.count - 1)
    }

    func frame(of range: Range<Int>) -> WindowsFoundation.Rect? { rect(range).flatMap { $0.width > 0 ? $0 : nil } }

    func frame(at offset: Int) -> WindowsFoundation.Rect? { rect(offset..<offset) }

    private func rect(_ range: Range<Int>) -> WindowsFoundation.Rect? {
        var frame = WindowsFoundation.Rect(x: 0, y: 0, width: 0, height: 0), hit: Int32 = 0
        guard let place = try? box.document.getRange(Int32(range.lowerBound), Int32(range.upperBound)),
              (try? place.getRect(.none, &frame, &hit)) != nil else { return nil }
        return frame
    }

    private func read() -> String {
        var words = ""
        try? box.document.getText(.none, &words)
        return text.shown(in: words)
    }

    private func changed() {
        guard !isTaking else { return }
        guard !hasNewWords else {
            hasNewWords = false
            return edited()
        }
        guard !isCheckDue else { return }
        isCheckDue = true
        Task { [weak self] in
            self?.isCheckDue = false
            self?.edited()
        }
    }

    func edited() {
        guard !isTaking else { return }
        let next = read()
        guard !next.isSameText(as: current) else { return }
        let lines = lineCount, last = current, others = latest() ?? agreed
        paint?.edited(from: current, to: next)
        current = next
        if lineCount != lines { onLines(lineCount) }
        let joined = others == agreed && !isBehind ? next : EditableFileText.joined(next, EditableFileText.shown(others), from: last)
        agreed = text.source(from: joined)
        isBehind = !joined.isSameText(as: next)
        onEdit(agreed)
        if isBehind, paint?.isComposing != true { _ = take(agreed) }
    }

    private static func onlyMoves(_ args: KeyRoutedEventArgs?) -> Bool {
        guard let args, let press = TaskKeys.terminalPress(args.key.rawValue) else { return false }
        return BrowserPanelCommand.isModifier(press) || keysThatMove.contains(press.key)
    }

    private func pressed(_ args: KeyRoutedEventArgs?) {
        guard let args, let press = TaskKeys.terminalPress(args.key.rawValue), !press.alt else { return }
        switch (Int32(press.key), press.control, press.shift) {
        case (0x53, true, false):
            args.handled = true
            onSave()
        case (0x5A, true, _), (0x59, true, false):
            args.handled = true
            paint?.step(back: press.key == 0x5A && !press.shift)
        case (VK_TAB, false, false):
            args.handled = true
            try? box.document.selection.typeText("\t")
        case (VK_RETURN, _, _) where press.control || press.shift:
            args.handled = true
            try? box.document.selection.typeText("\r")
        default: return
        }
    }
}

@MainActor
enum FileLines {
    static var height: Double { CodeFont.shared.height(15).rounded() }

    static func space(_ block: TextBlock) {
        block.lineStackingStrategy = .blockLineHeight
        block.lineHeight = height
    }
}
