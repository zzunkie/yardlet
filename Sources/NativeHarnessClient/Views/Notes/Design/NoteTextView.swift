import AppKit

final class NoteTextView: NSTextView {
    var lines: [NoteLine] = []
    var palette = NotePalette()
    var images: [Int: NSImage] = [:]
    var onToggleTask: ((Int) -> Void)?
    var onCompositionEnd: (() -> Void)?
    var reservedBottom: CGFloat = 0
    static let cardOffset: CGFloat = 13

    static func make() -> NoteTextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        let view = NoteTextView(frame: .zero, textContainer: container)
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.textContainerInset = .zero
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.smartInsertDeleteEnabled = false
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.setAccessibilityLabel(L10n.string("Note text"))
        return view
    }

    var contentHeight: CGFloat {
        guard let layoutManager, let textContainer else { return 0 }
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        let extra = layoutManager.extraLineFragmentRect.height
        return ceil(max(used.maxY, layoutManager.extraLineFragmentRect.maxY, extra, reservedBottom))
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: contentHeight) }

    func rect(of range: NSRange) -> NSRect? {
        guard let layoutManager, let textContainer, NSMaxRange(range) <= (string as NSString).length else { return nil }
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        return layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
    }

    private func lineRect(_ range: NSRange) -> NSRect? {
        guard let layoutManager, NSMaxRange(range) <= (string as NSString).length else { return nil }
        let glyph = layoutManager.glyphIndexForCharacter(at: range.location)
        guard glyph < layoutManager.numberOfGlyphs else { return nil }
        return layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        drawCodeBlocks()
        for line in lines {
            switch line.kind {
            case .bullet: drawBullet(line)
            case let .task(isDone): drawBox(line, isDone: isDone)
            case .quote: drawQuoteBar(line)
            case .image: drawImage(line)
            default: break
            }
        }
    }

    private func drawCodeBlocks() {
        var start: NSRect?
        for line in lines {
            guard line.kind == .fence || line.kind == .code, let frame = lineRect(line.range) else {
                if let block = start { fillBlock(block) }
                start = nil
                continue
            }
            start = start.map { $0.union(frame) } ?? frame
            if line.kind == .fence, let block = start, block != frame {
                fillBlock(block)
                start = nil
            }
        }
        if let block = start { fillBlock(block) }
    }

    private func fillBlock(_ block: NSRect) {
        let width = textContainer?.size.width ?? bounds.width
        let frame = NSRect(x: 0, y: block.minY - 6, width: width, height: block.height + 12)
        palette.card.setFill()
        NSBezierPath(roundedRect: frame, xRadius: 10, yRadius: 10).fill()
    }

    private func markerFrame(_ line: NoteLine) -> NSRect? {
        guard let first = lineRect(line.range), let layoutManager else { return nil }
        let font = NSFont.systemFont(ofSize: NoteStyler.body * palette.scale)
        let height = layoutManager.defaultLineHeight(for: font)
        return NSRect(x: 0, y: first.minY, width: NoteStyler.markerWidth(line, in: textStorage ?? NSTextStorage()) * palette.scale,
                      height: height)
    }

    private func drawBullet(_ line: NoteLine) {
        guard let frame = markerFrame(line) else { return }
        let size = 5 * palette.scale
        palette.text2.setFill()
        NSBezierPath(ovalIn: NSRect(x: frame.minX + (NoteStyler.bulletEnd - 5) * palette.scale, y: frame.midY - size / 2,
                                    width: size, height: size)).fill()
    }

    func boxFrame(_ line: NoteLine) -> NSRect? {
        guard let frame = markerFrame(line) else { return nil }
        let size = 15 * palette.scale
        return NSRect(x: frame.minX + (NoteStyler.boxEnd - 15) * palette.scale, y: frame.midY - size / 2, width: size, height: size)
    }

    private func drawBox(_ line: NoteLine, isDone: Bool) {
        guard let box = boxFrame(line) else { return }
        let path = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
        if isDone {
            palette.accent.setFill()
            path.fill()
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: box.minX + box.width * 0.26, y: box.midY))
            tick.line(to: NSPoint(x: box.minX + box.width * 0.44, y: box.minY + box.height * 0.7))
            tick.line(to: NSPoint(x: box.minX + box.width * 0.76, y: box.minY + box.height * 0.3))
            tick.lineWidth = 1.8
            tick.lineCapStyle = .round
            tick.lineJoinStyle = .round
            palette.onAccent.setStroke()
            tick.stroke()
        } else {
            let strokeWidth = DesignMarkMetrics.border
            let outline = NSBezierPath(roundedRect: box.insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2), xRadius: 4, yRadius: 4)
            outline.lineWidth = strokeWidth
            palette.line.setStroke()
            outline.stroke()
        }
    }

    private func drawQuoteBar(_ line: NoteLine) {
        guard let frame = lineRect(line.range) else { return }
        palette.line.setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: frame.minY + 2, width: 3, height: frame.height - 4), xRadius: 1.5, yRadius: 1.5).fill()
    }

    static func imageHeight(_ image: NSImage, width: CGFloat) -> CGFloat {
        guard image.size.width > 0 else { return 0 }
        let shown = min(width, image.size.width)
        return min(420, shown * image.size.height / image.size.width)
    }

    private func drawImage(_ line: NoteLine) {
        guard let image = images[line.range.location], let frame = lineRect(line.range) else { return }
        let width = min(textContainer?.size.width ?? bounds.width, image.size.width)
        let height = Self.imageHeight(image, width: width)
        let shownWidth = image.size.height > 0 ? min(width, height * image.size.width / image.size.height) : width
        let target = NSRect(x: 0, y: frame.maxY + 6, width: shownWidth, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: target, xRadius: 10, yRadius: 10).addClip()
        image.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let length = textStorage?.length ?? 0
        let replacement = ComposerMarkdownTextView.safeReplacementRange(replacementRange, storageLength: length)
        clampRanges(for: replacement, length: length)
        let marked = (string as? NSAttributedString)?.length ?? (string as? String)?.utf16.count ?? 0
        let wasComposing = hasMarkedText()
        super.setMarkedText(string, selectedRange: ComposerMarkdownTextView.safeSelectedRange(selectedRange, markedLength: marked),
                            replacementRange: replacement)
        if wasComposing, !hasMarkedText() { onCompositionEnd?() }
    }

    override func unmarkText() {
        let wasComposing = hasMarkedText()
        super.unmarkText()
        if wasComposing { onCompositionEnd?() }
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let length = textStorage?.length ?? 0
        let replacement = ComposerMarkdownTextView.safeReplacementRange(replacementRange, storageLength: length)
        clampRanges(for: replacement, length: length)
        let wasComposing = hasMarkedText()
        super.insertText(string, replacementRange: replacement)
        if wasComposing { onCompositionEnd?() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { commitComposition() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func resignFirstResponder() -> Bool {
        commitComposition()
        return super.resignFirstResponder()
    }

    func commitComposition() {
        guard hasMarkedText() else { return }
        unmarkText()
        inputContext?.discardMarkedText()
    }

    func discardComposition() {
        guard hasMarkedText() else { return }
        super.unmarkText()
        inputContext?.discardMarkedText()
    }

    private func clampRanges(for replacement: NSRange, length: Int) {
        guard replacement.location == NSNotFound else { return }
        let fits = { (range: NSRange) in
            range.location >= 0 && range.length >= 0 && range.location <= length && range.length <= length - range.location
        }
        if hasMarkedText(), markedRange().location != NSNotFound, !fits(markedRange()) { super.unmarkText() }
        if !fits(selectedRange()) { setSelectedRange(NSRange(location: min(max(0, selectedRange().location), length), length: 0)) }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let line = lines.first(where: { $0.box != nil && (boxFrame($0)?.insetBy(dx: -4, dy: -4).contains(point) ?? false) }),
           let box = line.box {
            onToggleTask?(box.location)
            return
        }
        super.mouseDown(with: event)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for line in lines where line.box != nil {
            if let frame = boxFrame(line) { addCursorRect(frame.insetBy(dx: -4, dy: -4), cursor: .pointingHand) }
        }
    }
}
