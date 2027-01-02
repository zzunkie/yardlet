import AppKit
import SwiftUI

struct WorkspaceFileReader: NSViewRepresentable {
    let document: WorkspaceFileDocument
    let bookmark: FileReadingBookmark
    let location: WorkspaceFileLocation?
    let navigationID: UUID
    let fontSize: CGFloat
    let focus: TaskKeyboardFocus?
    let onBookmark: (FileReadingBookmark) -> Void
    let onNavigated: (UUID) -> Void
    var onEdit: ((String) -> Void)? = nil
    var onAttachSelection: ((String) -> Void)? = nil
    var externalChangeRevision: UUID? = nil
    var isSaving = false
    var isVisible = true

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WorkspaceFileContainer {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.drawsBackground = false
        let text = WorkspaceFileTextView.make()
        text.isEditable = false
        text.delegate = context.coordinator
        text.isSelectable = true
        text.isRichText = false
        text.drawsBackground = false
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = true
        text.autoresizingMask = []
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = false
        text.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainerInset = NSSize(width: 10, height: 12)
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        text.isAutomaticLinkDetectionEnabled = false
        text.isAutomaticDataDetectionEnabled = false
        text.smartInsertDeleteEnabled = false
        text.usesFindBar = true
        text.isIncrementalSearchingEnabled = true
        scroll.documentView = text
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.didUndoOrRedo),
                name: name, object: context.coordinator.undo)
        }
        let view = WorkspaceFileContainer(scroll: scroll)
        context.coordinator.gutter = view.gutter
        scroll.contentView.postsBoundsChangedNotifications = true
        context.coordinator.scroll = scroll
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.didScroll),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        text.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.didResize),
            name: NSView.frameDidChangeNotification, object: text)
        return view
    }

    func updateNSView(_ view: WorkspaceFileContainer, context: Context) {
        let scroll = view.scroll
        guard let text = scroll.documentView as? WorkspaceFileTextView else { return }
        let coordinator = context.coordinator
        coordinator.onBookmark = onBookmark
        coordinator.document = document
        coordinator.onEdit = onEdit
        coordinator.onAttachSelection = onAttachSelection
        if !isVisible, let window = view.window, let active = TextFinderRouting.responderView(window.firstResponder),
           active.isDescendant(of: view) {
            window.makeFirstResponder(nil)
        }
        view.isHidden = !isVisible
        text.isEditable = isVisible && onEdit != nil
        let codeFont = context.environment.yardletCodeFont
        let font = codeFont.nsFont(ofSize: codeFont.size(fontSize))
        let themeText = context.environment.yardletColorTheme[ThemeMode(context.environment.colorScheme)].text
        text.baseTextColor = themeText?.nsColor ?? .labelColor
        let externalChanged = externalChangeRevision != nil && coordinator.externalChangeRevision != externalChangeRevision
            && text.documentText != document.text
        let textOutOfSync = coordinator.documentRevision != document.revision && text.documentText != document.text
        let changed = coordinator.documentID != document.id || coordinator.font != font
            || text.documentLength != document.utf16Length || externalChanged || textOutOfSync
        coordinator.isApplying = true
        if changed {
            let swappedDocument = coordinator.documentID != document.id
            coordinator.documentID = document.id
            coordinator.documentRevision = document.revision
            coordinator.externalChangeRevision = externalChangeRevision
            coordinator.font = font
            coordinator.highlightID = document.highlightID
            text.show(document, font: font)
            if swappedDocument { coordinator.undo.removeAllActions() }
            text.setAccessibilityLabel(document.path)
            view.gutter.document = document
            view.gutter.fontSize = font.pointSize
            view.gutter.ruleThickness = max(42, CGFloat(String(document.lineStarts.count).count) * font.pointSize * 0.65 + 18)
            view.needsLayout = true
            view.layoutSubtreeIfNeeded()
        } else {
            coordinator.documentRevision = document.revision
            coordinator.externalChangeRevision = externalChangeRevision
            if coordinator.highlightID != document.highlightID, !document.awaitsHighlight {
                coordinator.highlightID = document.highlightID
                text.color(document.tokens)
            }
        }
        if changed || coordinator.navigationID != navigationID {
            coordinator.navigationID = navigationID
            let range = document.range(line: location?.line ?? bookmark.line, column: onEdit == nil ? nil : location?.column)
            if location?.line != nil { text.select(documentRange: range) }
            if let top = text.lineTop(atUTF16Offset: range.location) {
                let point = NSPoint(x: location?.line == nil ? max(0, bookmark.horizontalOffset) : 0,
                                    y: max(0, top + (location?.line == nil ? bookmark.lineOffset : 0)))
                scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(NSRect(origin: point, size: scroll.contentView.bounds.size)).origin)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            let id = navigationID
            DispatchQueue.main.async { onNavigated(id) }
        }
        coordinator.isApplying = false
        view.gutter.document = document
        view.gutter.needsDisplay = true
        if let request = focus?.request, request.target == .files {
            DispatchQueue.main.async { [weak text] in
                guard let text, !text.isHiddenOrHasHiddenAncestor, let window = text.window, focus?.consume(request) == true else { return }
                window.makeFirstResponder(text)
            }
        }
    }

    static func dismantleNSView(_ view: WorkspaceFileContainer, coordinator: Coordinator) {
        coordinator.didScroll()
        NotificationCenter.default.removeObserver(coordinator)
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        weak var scroll: NSScrollView?
        weak var gutter: FileLineNumberView?
        var document: WorkspaceFileDocument?
        var documentID: UUID?
        var documentRevision: UUID?
        var externalChangeRevision: UUID?
        var font: NSFont?
        var highlightID: UUID?
        var navigationID: UUID?
        var isApplying = false
        var onBookmark: ((FileReadingBookmark) -> Void)?
        var onEdit: ((String) -> Void)?
        var onAttachSelection: ((String) -> Void)?
        let undo = UndoManager()

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
            guard let onAttachSelection, let fileView = view as? WorkspaceFileTextView else { return menu }
            let range = fileView.selectedRange()
            guard range.length > 0 else { return menu }
            let selected = (fileView.string as NSString).substring(with: range)
            guard !selected.isEmpty else { return menu }
            menu.insertItem(ActionMenuItem(L10n.string("Attach Selection to Message"), action: { onAttachSelection(selected) }), at: 0)
            menu.insertItem(.separator(), at: 1)
            return menu
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplying, !undo.isUndoing, !undo.isRedoing,
                  let text = notification.object as? WorkspaceFileTextView else { return }
            onEdit?(text.documentText)
        }

        @objc func didUndoOrRedo(_ notification: Notification) {
            guard !isApplying, let text = scroll?.documentView as? WorkspaceFileTextView else { return }
            onEdit?(text.documentText)
        }

        @objc func didResize() { gutter?.needsDisplay = true }

        @objc func didScroll() {
            gutter?.needsDisplay = true
            guard !isApplying, let scroll, let document, let text = scroll.documentView as? WorkspaceFileTextView else { return }
            let origin = scroll.contentView.bounds.origin
            let value: FileReadingBookmark
            if document.utf16Length == 0 {
                value = FileReadingBookmark(line: 1, lineOffset: origin.y - text.textContainerOrigin.y, horizontalOffset: origin.x)
            } else {
                guard let line = text.line(atY: origin.y) else { return }
                value = FileReadingBookmark(line: document.line(atUTF16Offset: line.offset), lineOffset: origin.y - line.top,
                                            horizontalOffset: origin.x)
            }
            let callback = onBookmark
            DispatchQueue.main.async { callback?(value) }
        }
    }
}

final class WorkspaceFileTextView: NSTextView {
    private var contentStorage: FoldedLineContentStorage? { textContentStorage as? FoldedLineContentStorage }

    static func make() -> WorkspaceFileTextView {
        let storage = FoldedLineContentStorage(), layout = NSTextLayoutManager()
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        layout.textContainer = container
        storage.addTextLayoutManager(layout)
        storage.primaryTextLayoutManager = layout
        return WorkspaceFileTextView(frame: .zero, textContainer: container)
    }

    private typealias Edit = (location: Int, removed: Int, inserted: Int)

    private struct LineWindow {
        let text: NSString
        let lineStarts: [Int]
        let rowStarts: [Int]
        var first = 0
        var count = 0
        func start(_ row: Int) -> Int { row < rowStarts.count ? rowStarts[row] : text.length }
        var startOffset: Int { start(first) }
        var endOffset: Int { start(first + count) }
    }

    private static let windowLead = 200
    private static let windowLines = 4_000
    private static let windowUnits = 1 << 20
    private static let windowMinimum = 400

    private var lineWindow: LineWindow?
    private var lineHeight: CGFloat = 15
    private var attributes: [NSAttributedString.Key: Any] = [:]
    var baseTextColor = NSColor.labelColor {
        didSet {
            guard oldValue != baseTextColor else { return }
            attributes[.foregroundColor] = baseTextColor
            if lineWindow != nil, let storage = textStorage {
                storage.addAttribute(.foregroundColor, value: baseTextColor, range: NSRange(location: 0, length: storage.length))
            } else {
                colored = IndexSet()
                colorLinesInView()
            }
        }
    }
    private var addsLineBreak = false
    private var isPrepared = false
    private var tokens: [TranscriptCodeSyntax.Token] = []
    private var edits: [Edit] = []
    private var colored = IndexSet()

    var documentLength: Int { lineWindow?.text.length ?? shownLength }

    private var shownLength: Int { (textStorage?.length ?? 0) - (addsLineBreak ? 1 : 0) }

    override var textContainerOrigin: NSPoint {
        NSPoint(x: textContainerInset.width, y: textContainerInset.height + CGFloat(lineWindow?.first ?? 0) * lineHeight)
    }

    var documentText: String {
        if let lineWindow { return lineWindow.text as String }
        return addsLineBreak ? (string as NSString).substring(to: shownLength) : string
    }

    func show(_ document: WorkspaceFileDocument, font: NSFont) {
        prepare()
        lineHeight = ceil(font.ascender - font.descender + font.leading)
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        attributes = [.font: font, .foregroundColor: baseTextColor, .paragraphStyle: style]
        tokens = document.tokens
        if document.isEditable || (!document.isPartial && document.utf16Length <= WorkspaceFileService.editableBytes) {
            lineWindow = nil
            isVerticallyResizable = true
            minSize = .zero
            let text = document.text as NSString
            addsLineBreak = Self.needsLineBreak(text, range: NSRange(location: 0, length: text.length),
                                                lastLineStart: document.lineStarts.last ?? 0)
            textStorage?.setAttributedString(shownText(text, range: NSRange(location: 0, length: text.length)))
            colored = tokens.isEmpty ? IndexSet(integersIn: 0..<(textStorage?.length ?? 0)) : IndexSet()
        } else {
            let text = document.text as NSString
            let rowStarts = FoldedLines.rowStarts(in: text, paragraphStarts: document.paragraphStarts)
            lineWindow = LineWindow(text: text, lineStarts: document.lineStarts, rowStarts: rowStarts)
            isVerticallyResizable = false
            let height = 2 * textContainerInset.height + CGFloat(rowStarts.count) * lineHeight
            minSize = NSSize(width: 0, height: height)
            setFrameSize(NSSize(width: frame.width, height: height))
            place(around: 0)
        }
        edits = []
        needsLayout = true
    }

    func releaseDocument() {
        lineWindow = nil
        tokens = []
        edits = []
        colored = IndexSet()
    }

    private func shownText(_ text: NSString, range: NSRange) -> NSAttributedString {
        let shown = NSMutableAttributedString(string: range.location == 0 && range.length == text.length ? text as String
                                                  : text.substring(with: range), attributes: attributes)
        if addsLineBreak { shown.append(NSAttributedString(string: "\n", attributes: attributes)) }
        return shown
    }

    private static func needsLineBreak(_ text: NSString, range: NSRange, lastLineStart: Int) -> Bool {
        NSMaxRange(range) == text.length && text.length - lastLineStart > 1_024
            && ![10, 13].contains(text.character(at: text.length - 1))
    }

    private func place(around row: Int) {
        guard var lineWindow, let storage = textStorage else { return }
        let selection = documentSelection
        let first = max(0, min(row, lineWindow.rowStarts.count - 1) - Self.windowLead)
        var last = first
        let limit = lineWindow.start(first) + Self.windowUnits
        while last < lineWindow.rowStarts.count, last - first < Self.windowLines,
              last - first < Self.windowMinimum || lineWindow.start(last) < limit { last += 1 }
        lineWindow.first = first
        lineWindow.count = last - first
        self.lineWindow = lineWindow
        let range = NSRange(location: lineWindow.startOffset, length: lineWindow.endOffset - lineWindow.startOffset)
        addsLineBreak = Self.needsLineBreak(lineWindow.text, range: range, lastLineStart: lineWindow.lineStarts.last ?? 0)
        storage.setAttributedString(shownText(lineWindow.text, range: range))
        colored = IndexSet(integersIn: 0..<storage.length)
        select(documentRange: selection, placing: false)
        needsLayout = true
        needsDisplay = true
    }

    @objc private func followViewport() {
        guard let lineWindow, let clip = enclosingScrollView?.contentView else { return }
        let top = rowIndex(atY: clip.bounds.minY), bottom = rowIndex(atY: clip.bounds.maxY)
        let end = lineWindow.first + lineWindow.count
        if lineWindow.first > 0 && top < lineWindow.first + 50 || end < lineWindow.rowStarts.count && bottom >= end - 50 {
            place(around: top)
        }
    }

    private func rowIndex(atY y: CGFloat) -> Int {
        guard let lineWindow else { return 0 }
        return min(lineWindow.rowStarts.count - 1, max(0, Int(((y - textContainerInset.height) / lineHeight).rounded(.down))))
    }

    private func rowIndex(atUTF16Offset offset: Int) -> Int {
        guard let lineWindow else { return 0 }
        return FoldedLines.index(of: offset, in: lineWindow.rowStarts)
    }

    private var documentSelection: NSRange {
        let range = selectedRange()
        guard let lineWindow else { return range }
        return NSRange(location: range.location + lineWindow.startOffset, length: range.length)
    }

    func select(documentRange range: NSRange, placing: Bool = true) {
        guard let lineWindow else { return setSelectedRange(range) }
        if placing, range.location < lineWindow.startOffset || range.location > lineWindow.endOffset {
            place(around: rowIndex(atUTF16Offset: range.location))
        }
        guard let current = self.lineWindow else { return }
        let start = min(max(range.location, current.startOffset), current.endOffset)
        let end = min(max(NSMaxRange(range), start), current.endOffset)
        setSelectedRange(NSRange(location: start - current.startOffset, length: end - start))
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
        if let clip = superview as? NSClipView {
            NotificationCenter.default.addObserver(self, selector: #selector(followViewport),
                                                   name: NSView.boundsDidChangeNotification, object: clip)
        }
    }

    override func scrollToBeginningOfDocument(_ sender: Any?) {
        guard lineWindow != nil else { return super.scrollToBeginningOfDocument(sender) }
        scrollTo(y: 0)
    }

    override func scrollToEndOfDocument(_ sender: Any?) {
        guard lineWindow != nil else { return super.scrollToEndOfDocument(sender) }
        scrollTo(y: frame.height)
    }

    override func moveToBeginningOfDocument(_ sender: Any?) {
        guard lineWindow != nil else { return super.moveToBeginningOfDocument(sender) }
        scrollTo(y: 0)
        select(documentRange: NSRange(location: 0, length: 0))
    }

    override func moveToEndOfDocument(_ sender: Any?) {
        guard lineWindow != nil else { return super.moveToEndOfDocument(sender) }
        scrollTo(y: frame.height)
        select(documentRange: NSRange(location: documentLength, length: 0))
    }

    private func scrollTo(y: CGFloat) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: y), size: clip.bounds.size)).origin)
        scroll.reflectScrolledClipView(clip)
    }

    func color(_ tokens: [TranscriptCodeSyntax.Token]) {
        guard lineWindow == nil else { return }
        self.tokens = tokens
        edits = []
        colored = IndexSet()
        colorLinesInView()
    }

    override func layout() {
        super.layout()
        colorLinesInView()
    }

    private func prepare() {
        guard !isPrepared else { return }
        isPrepared = true
        NotificationCenter.default.addObserver(self, selector: #selector(storageDidProcessEditing),
                                               name: NSTextStorage.didProcessEditingNotification, object: textStorage)
    }

    @objc private func storageDidProcessEditing() {
        guard lineWindow == nil, let storage = textStorage, storage.editedMask.contains(.editedCharacters) else { return }
        let range = storage.editedRange, change = storage.changeInLength
        let edit: Edit = (range.location, range.length - change, range.length)
        edits.append(edit)
        colored.shift(startingAt: edit.location + edit.removed, by: -edit.removed)
        colored.shift(startingAt: edit.location, by: edit.inserted)
        colored.insert(integersIn: edit.location..<(edit.location + edit.inserted))
    }

    private func colorLinesInView() {
        guard lineWindow == nil, let storage = textStorage, let layout = textLayoutManager, let content = layout.textContentManager,
              let viewport = layout.textViewportLayoutController.viewportRange else { return }
        let start = content.documentRange.location
        let lower = content.offset(from: start, to: viewport.location)
        let upper = min(storage.length, content.offset(from: start, to: viewport.endLocation))
        guard lower < upper else { return }
        let missing = IndexSet(integersIn: lower..<upper).subtracting(colored)
        guard !missing.isEmpty else { return }
        colored.formUnion(missing)
        storage.beginEditing()
        for range in missing.rangeView {
            storage.addAttribute(.foregroundColor, value: baseTextColor,
                                 range: NSRange(location: range.lowerBound, length: range.count))
            let from = Self.before(range.lowerBound, edits), to = Self.before(range.upperBound, edits)
            var low = 0, high = tokens.count
            while low < high {
                let middle = (low + high) / 2
                if NSMaxRange(tokens[middle].range) <= from { low = middle + 1 } else { high = middle }
            }
            for token in tokens[low...] {
                guard token.range.location < to else { break }
                guard let tokenStart = Self.after(token.range.location, edits),
                      let tokenEnd = Self.after(NSMaxRange(token.range), edits) else { continue }
                let first = max(tokenStart, range.lowerBound), last = min(tokenEnd, range.upperBound)
                guard first < last else { continue }
                storage.addAttribute(.foregroundColor, value: Self.color(token.kind), range: NSRange(location: first, length: last - first))
            }
        }
        storage.endEditing()
        layout.textViewportLayoutController.layoutViewport()
    }

    private static func after(_ offset: Int, _ edits: [Edit]) -> Int? {
        var offset = offset
        for edit in edits {
            if offset >= edit.location + edit.removed { offset += edit.inserted - edit.removed }
            else if offset > edit.location { return nil }
        }
        return offset
    }

    private static func before(_ offset: Int, _ edits: [Edit]) -> Int {
        var offset = offset
        for edit in edits.reversed() {
            if offset >= edit.location + edit.inserted { offset -= edit.inserted - edit.removed }
            else if offset > edit.location { offset = edit.location }
        }
        return offset
    }

    static func color(_ kind: TranscriptCodeSyntax.Kind) -> NSColor {
        switch kind {
        case .comment: .secondaryLabelColor
        case .string: .systemGreen
        case .keyword: .systemPurple
        case .number: .systemBlue
        }
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        guard addsLineBreak else { return super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting) }
        let length = shownLength
        let kept = ranges.map { value -> NSValue in
            let range = value.rangeValue, start = min(range.location, length)
            return NSValue(range: NSRange(location: start, length: min(NSMaxRange(range), length) - start))
        }
        super.setSelectedRanges(kept, affinity: affinity, stillSelecting: stillSelecting)
    }

    override func shouldChangeText(inRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        guard !addsLineBreak || affectedRanges.allSatisfy({ NSMaxRange($0.rangeValue) <= shownLength }) else { return false }
        return super.shouldChangeText(inRanges: affectedRanges, replacementStrings: replacementStrings)
    }

    func lineTop(atUTF16Offset offset: Int) -> CGFloat? {
        let origin = textContainerOrigin
        if lineWindow != nil { return textContainerInset.height + CGFloat(rowIndex(atUTF16Offset: offset)) * lineHeight }
        guard documentLength > 0 else { return origin.y }
        guard let layout = textLayoutManager, let content = layout.textContentManager else { return nil }
        let atEnd = offset >= documentLength
        guard let location = content.location(content.documentRange.location, offsetBy: atEnd ? documentLength - 1 : offset)
        else { return nil }
        layout.ensureLayout(for: NSTextRange(location: location))
        guard let fragment = layout.textLayoutFragment(for: location) else { return nil }
        let frame = fragment.layoutFragmentFrame
        guard atEnd, !addsLineBreak, (string as NSString).character(at: documentLength - 1) == 10 else { return frame.minY + origin.y }
        if fragment.textLineFragments.count > 1, let extra = fragment.textLineFragments.last, extra.characterRange.length == 0 {
            return frame.minY + extra.typographicBounds.minY + origin.y
        }
        return frame.maxY + origin.y
    }

    func line(atY y: CGFloat) -> (offset: Int, top: CGFloat)? {
        if let lineWindow {
            let offset = lineWindow.rowStarts[rowIndex(atY: y)]
            let line = lineWindow.lineStarts[FoldedLines.index(of: offset, in: lineWindow.lineStarts)]
            return (line, textContainerInset.height + CGFloat(rowIndex(atUTF16Offset: line)) * lineHeight)
        }
        let origin = textContainerOrigin
        guard let layout = textLayoutManager, let content = layout.textContentManager,
              let fragment = layout.textLayoutFragment(for: CGPoint(x: 0, y: max(0, y - origin.y))) else { return nil }
        let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        guard offset < max(1, documentLength) else { return nil }
        let top = fragment.layoutFragmentFrame.minY + origin.y
        guard let row = contentStorage?.row(at: offset) else { return (offset, top) }
        return (row.line.location, top - CGFloat(row.index) * lineHeight)
    }

    func enumerateLines(in rect: NSRect, _ body: (_ offset: Int, _ top: CGFloat) -> Void) {
        if let lineWindow {
            for row in rowIndex(atY: rect.minY)...rowIndex(atY: rect.maxY) {
                let offset = lineWindow.rowStarts[row]
                guard offset == 0 || lineWindow.text.character(at: offset - 1) == 10 else { continue }
                body(offset, textContainerInset.height + CGFloat(row) * lineHeight)
            }
            return
        }
        let origin = textContainerOrigin
        guard documentLength > 0 else { return body(0, origin.y) }
        guard let layout = textLayoutManager, let content = layout.textContentManager else { return }
        let start = content.documentRange.location
        let bottom = rect.maxY - origin.y
        guard let first = layout.textLayoutFragment(for: CGPoint(x: 0, y: max(0, rect.minY - origin.y)))?.rangeInElement.location
                ?? layout.textViewportLayoutController.viewportRange?.location else { return }
        let endsWithLineBreak = !addsLineBreak && (string as NSString).character(at: documentLength - 1) == 10
        layout.enumerateTextLayoutFragments(from: first, options: [.ensuresLayout, .ensuresExtraLineFragment]) { fragment in
            let frame = fragment.layoutFragmentFrame
            let offset = content.offset(from: start, to: fragment.rangeInElement.location)
            guard frame.minY <= bottom, offset < documentLength else { return false }
            if (contentStorage?.row(at: offset)?.index ?? 0) == 0 { body(offset, frame.minY + origin.y) }
            let end = content.offset(from: start, to: fragment.rangeInElement.endLocation)
            if endsWithLineBreak, end >= documentLength, fragment.textLineFragments.count > 1,
               let extra = fragment.textLineFragments.last, extra.characterRange.length == 0 {
                body(documentLength, frame.minY + extra.typographicBounds.minY + origin.y)
            }
            return true
        }
    }
}

final class WorkspaceFileContainer: NSView {
    let scroll: NSScrollView
    let gutter = FileLineNumberView()
    override var isFlipped: Bool { true }

    init(scroll: NSScrollView) {
        self.scroll = scroll
        super.init(frame: .zero)
        gutter.scrollView = scroll
        addSubview(scroll)
        addSubview(gutter)
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        let scroll = scroll
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated {
            guard let text = scroll.documentView as? WorkspaceFileTextView else { return }
            text.releaseDocument()
            text.releaseTextKitLayout()
        }
    }

    override func layout() {
        super.layout()
        let width = gutter.ruleThickness
        gutter.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        scroll.frame = NSRect(x: width, y: 0, width: max(0, bounds.width - width), height: bounds.height)
        gutter.needsDisplay = true
    }
}

final class FileLineNumberView: NSView {
    weak var scrollView: NSScrollView?
    var ruleThickness: CGFloat = 42
    var document: WorkspaceFileDocument?
    var fontSize: CGFloat = 12
    override var isFlipped: Bool { true }

    override func draw(_ rect: NSRect) {
        guard let scroll = scrollView, let text = scroll.documentView as? WorkspaceFileTextView, let document else { return }
        let visible = scroll.contentView.bounds
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .regular), .foregroundColor: NSColor.tertiaryLabelColor
        ]
        text.enumerateLines(in: visible) { offset, top in
            let label = NSAttributedString(string: String(document.line(atUTF16Offset: offset)), attributes: attributes)
            label.draw(at: NSPoint(x: ruleThickness - label.size().width - 9, y: top - visible.minY))
        }
    }
}
