import AppKit
import os
import SwiftUI

@MainActor
enum ConversationSelection {
    struct Part {
        weak var view: NSView?
        var range: NSRange
    }

    enum Granularity {
        case character, word, paragraph

        init(clickCount: Int) {
            self = clickCount >= 3 ? .paragraph : clickCount == 2 ? .word : .character
        }
    }

    @MainActor private struct Piece {
        let view: NSView
        let frame: CGRect
        var text: TranscriptProseTextView? { view as? TranscriptProseTextView }
        var length: Int { text.map { ($0.string as NSString).length } ?? 1 }
    }

    private struct Point: Comparable {
        let piece: Int
        let index: Int
        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.piece, lhs.index) < (rhs.piece, rhs.index)
        }
    }

    private struct Anchor {
        weak var view: NSView?
        var range: NSRange
        var granularity: Granularity
    }

    enum PressBeside {
        case declined
        case selected
        case clicked(up: NSEvent)
    }

    private(set) static var parts: [Part] = []
    private static var making: [Part] = []
    private static var anchor: Anchor?
    private static var clickMonitor: Any?
    private static var keyObservers: [NSObjectProtocol] = []
    private static var pressLog: Any?

    static let log = Logger(logHandle)
    static let logHandle = OSLog(subsystem: Bundle.main.bundleIdentifier ?? "com.zzunkie.yardlet",
                                 category: "conversation-selection")

    static var heldViews: [NSView] {
        let pieces = making.isEmpty ? parts : making
        guard !pieces.isEmpty else { return [] }
        return pieces.compactMap(\.view) + [anchor?.view].compactMap { $0 }
    }

    static func spans(_ view: NSView) -> Bool {
        parts.contains { $0.view === view }
    }

    static var text: String {
        parts.compactMap { part -> String? in
            guard let view = part.view else { return nil }
            if let text = view as? TranscriptProseTextView, let storage = text.textStorage {
                let range = NSIntersectionRange(part.range, NSRange(location: 0, length: storage.length))
                return TranscriptProseCopy.text(of: storage, in: [range])
            }
            return (view as? ConversationSelectionMarkView)?.text
        }
        .filter { !$0.isEmpty }
        .joined(separator: "\n\n")
    }

    static func track(from origin: TranscriptProseTextView, with down: NSEvent) {
        guard let document = origin.enclosingScrollView?.documentView else { return }
        _ = follow(down, in: document, origin: origin)
    }

    static func track(beside view: NSView, with down: NSEvent) -> PressBeside {
        guard down.type == .leftMouseDown, down.clickCount == 1,
              down.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
              let document = view.enclosingScrollView?.documentView, !pieces(in: document).isEmpty
        else { return .declined }
        let (up, selected) = follow(down, in: document, origin: nil)
        guard !selected, let up else { return .selected }
        return .clicked(up: up)
    }

    private static func follow(_ down: NSEvent, in document: NSView, origin: TranscriptProseTextView?)
        -> (up: NSEvent?, selected: Bool) {
        guard let window = document.window else {
            log.debug("selection: the conversation is in no window")
            return (nil, false)
        }
        var pieces = Self.pieces(in: document)
        let granularity = Granularity(clickCount: down.clickCount)
        let press: (piece: Int, range: NSRange)
        var pressed = 0
        if let origin {
            guard let index = pieces.firstIndex(where: { $0.view === origin }) else {
                log.debug("selection: the pressed text is not among the \(pieces.count, privacy: .public) pieces")
                return (nil, false)
            }
            pressed = origin.characterIndexForInsertion(at: origin.convert(down.locationInWindow, from: nil))
            press = (index, range(around: pressed, in: origin, by: granularity))
        } else {
            guard !pieces.isEmpty else { return (nil, false) }
            let nearest = focus(at: document.convert(down.locationInWindow, from: nil), in: pieces,
                                document: document, by: .character)
            press = (nearest.piece, NSRange(location: nearest.range.location, length: 0))
        }
        let extended = origin != nil && down.modifierFlags.contains(.shift) ? anchor.flatMap { previous in
            previous.view.flatMap { view in pieces.contains { $0.view === view } ? previous : nil }
        } : nil
        let start = extended ?? Anchor(view: pieces[press.piece].view, range: press.range, granularity: granularity)
        clear()
        anchor = start
        if let origin {
            window.makeFirstResponder(origin)
            origin.setSelectedRange(NSRange(location: pressed, length: 0))
        }
        var shown: [Part] = []
        func show(focus: (piece: Int, range: NSRange)) {
            guard let anchorPiece = pieces.firstIndex(where: { $0.view === start.view }) else { return }
            shown = select(anchor: (anchorPiece, start.range), focus: focus, in: pieces, replacing: shown)
            making = shown
        }
        show(focus: press)
        var lastDrag: NSEvent?
        var up: NSEvent?
        var drags = 0
        NSEvent.startPeriodicEvents(afterDelay: 0.1, withPeriod: 0.05)
        defer { NSEvent.stopPeriodicEvents() }
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic]) {
            if event.type == .leftMouseUp {
                up = event
                break
            }
            if event.type == .leftMouseDragged {
                lastDrag = event
                drags += 1
            }
            guard let drag = lastDrag else { continue }
            document.autoscroll(with: drag)
            pieces = Self.pieces(in: document)
            show(focus: focus(at: document.convert(drag.locationInWindow, from: nil), in: pieces, document: document,
                              by: start.granularity))
        }
        making = []
        parts = shown
        let place = origin == nil ? "beside the words" : "in a text"
        guard !parts.isEmpty else {
            log.debug("selection \(place, privacy: .public): \(drags, privacy: .public) drags, nothing selected")
            return (up, false)
        }
        if !(window.firstResponder.map { responder in parts.contains { $0.view === responder } } ?? false),
           let text = parts.lazy.compactMap({ $0.view as? TranscriptProseTextView }).first {
            window.makeFirstResponder(text)
        }
        watch(window)
        let characters = parts.reduce(0) { $0 + $1.range.length }
        log.debug("""
            selection \(place, privacy: .public): \(drags, privacy: .public) drags, \(parts.count, privacy: .public) \
            pieces, \(characters, privacy: .public) characters, responder \(name(window.firstResponder), privacy: .public), \
            key \(window.isKeyWindow, privacy: .public)
            """)
        return (up, true)
    }

    static func clear() {
        let previous = parts
        parts = []
        for part in previous { show(nil, in: part.view) }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        for observer in keyObservers { NotificationCenter.default.removeObserver(observer) }
        keyObservers = []
    }

    static func color(in window: NSWindow?) -> NSColor {
        window?.isKeyWindow == false ? .unemphasizedSelectedTextBackgroundColor : .selectedTextBackgroundColor
    }

    private static func show(_ range: NSRange?, in view: NSView?) {
        if let text = view as? TranscriptProseTextView {
            (text.superview as? TranscriptProseContainerView)?.conversationSelection = range
            if text.selectedRange().length > 0 {
                text.setSelectedRange(NSRange(location: text.selectedRange().location, length: 0))
            }
        }
        (view as? ConversationSelectionMarkView)?.isSelected = range != nil
    }

    private static func range(around index: Int, in text: TranscriptProseTextView, by granularity: Granularity)
        -> NSRange {
        let caret = NSRange(location: index, length: 0)
        switch granularity {
        case .character: return caret
        case .word: return text.selectionRange(forProposedRange: caret, granularity: .selectByWord)
        case .paragraph: return text.selectionRange(forProposedRange: caret, granularity: .selectByParagraph)
        }
    }

    private static func pieces(in document: NSView) -> [Piece] {
        var pieces: [Piece] = []
        func visit(_ view: NSView) {
            guard !view.isHidden else { return }
            if view is TranscriptProseTextView || view is ConversationSelectionMarkView {
                pieces.append(Piece(view: view, frame: view.convert(view.bounds, to: document)))
                return
            }
            for subview in view.subviews { visit(subview) }
        }
        visit(document)
        let flipped = document.isFlipped
        return pieces.sorted { lhs, rhs in
            let lhsTop = flipped ? lhs.frame.minY : -lhs.frame.maxY
            let rhsTop = flipped ? rhs.frame.minY : -rhs.frame.maxY
            return abs(lhsTop - rhsTop) > 2 ? lhsTop < rhsTop : lhs.frame.minX < rhs.frame.minX
        }
    }

    private static func focus(at point: CGPoint, in pieces: [Piece], document: NSView, by granularity: Granularity)
        -> (piece: Int, range: NSRange) {
        let flipped = document.isFlipped
        func top(_ frame: CGRect) -> CGFloat { flipped ? frame.minY : -frame.maxY }
        func bottom(_ frame: CGRect) -> CGFloat { flipped ? frame.maxY : -frame.minY }
        let y = flipped ? point.y : -point.y
        guard let index = pieces.lastIndex(where: { top($0.frame) <= y }) else { return (0, NSRange()) }
        let piece = pieces[index]
        if y > bottom(piece.frame) { return (index, NSRange(location: piece.length, length: 0)) }
        guard let text = piece.text else { return (index, NSRange(location: 0, length: piece.length)) }
        let character = text.characterIndexForInsertion(at: text.convert(point, from: document))
        return (index, range(around: character, in: text, by: granularity))
    }

    private static func select(anchor: (piece: Int, range: NSRange), focus: (piece: Int, range: NSRange),
                               in pieces: [Piece], replacing shown: [Part]) -> [Part] {
        let start = min(Point(piece: anchor.piece, index: anchor.range.location),
                        Point(piece: focus.piece, index: focus.range.location))
        let end = max(Point(piece: anchor.piece, index: NSMaxRange(anchor.range)),
                      Point(piece: focus.piece, index: NSMaxRange(focus.range)))
        var parts: [Part] = []
        if start < end {
            for index in start.piece...end.piece {
                let piece = pieces[index]
                let from = index == start.piece ? start.index : 0
                let to = index == end.piece ? end.index : piece.length
                guard to > from else { continue }
                parts.append(Part(view: piece.view, range: NSRange(location: from, length: to - from)))
            }
        }
        for part in shown where !parts.contains(where: { $0.view === part.view }) {
            show(nil, in: part.view)
        }
        for part in parts {
            show(part.range, in: part.view)
        }
        return parts
    }

    private static func watch(_ window: NSWindow) {
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            keyObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { _ in
                MainActor.assumeIsolated {
                    for part in parts {
                        (part.view?.superview as? TranscriptProseContainerView)?.paintBackgrounds()
                        part.view?.needsDisplay = true
                    }
                }
            })
        }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            MainActor.assumeIsolated {
                guard let content = event.window?.contentView,
                      let hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil)
                                                ?? event.locationInWindow),
                      !(hit is NSScroller) else { return }
                var view: NSView? = hit
                while let current = view, !(current is TranscriptProseTextView) { view = current.superview }
                if view == nil {
                    log.debug("selection dropped by a press on \(name(hit), privacy: .public)")
                    clear()
                }
            }
            return event
        }
    }

    static func logPresses() {
        guard pressLog == nil else { return }
        pressLog = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            MainActor.assumeIsolated {
                guard logHandle.isEnabled(type: .debug), let window = event.window, let content = window.contentView,
                      let text = proseText(at: event.locationInWindow, in: content) else { return }
                let root = content.superview ?? content
                let hit = root.hitTest(root.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
                log.debug("""
                    press over a text goes to \(hit === text ? "the text" : name(hit), privacy: .public), \
                    clicks \(event.clickCount, privacy: .public), key \(window.isKeyWindow, privacy: .public), \
                    responder \(name(window.firstResponder), privacy: .public)
                    """)
            }
            return event
        }
    }

    private static func proseText(at point: NSPoint, in view: NSView) -> TranscriptProseTextView? {
        guard !view.isHidden, view.bounds.contains(view.convert(point, from: nil)) else { return nil }
        if let text = view as? TranscriptProseTextView {
            return text.visibleRect.contains(text.convert(point, from: nil)) ? text : nil
        }
        return view.subviews.reversed().lazy.compactMap { proseText(at: point, in: $0) }.first
    }

    static func name(_ object: AnyObject?) -> String {
        object.map { String(String(describing: type(of: $0)).prefix(120)) } ?? "none"
    }
}

class ConversationPressSurface: NSView {
    override var isFlipped: Bool { true }

    override func mouseDown(with event: NSEvent) {
        switch ConversationSelection.track(beside: self, with: event) {
        case .declined:
            ConversationSelection.log.debug("press beside the words handed on, clicks \(event.clickCount, privacy: .public)")
            super.mouseDown(with: event)
        case .selected:
            break
        case let .clicked(up):
            super.mouseDown(with: event)
            super.mouseUp(with: up)
        }
    }
}

struct ConversationPressBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> ConversationPressSurface {
        let view = ConversationPressSurface()
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: ConversationPressSurface, context: Context) {}
}

final class ConversationSelectionMarkView: NSView {
    var text = ""
    var isSelected = false {
        didSet { if isSelected != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard isSelected else { return }
        ConversationSelection.color(in: window).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
    }
}

private struct ConversationSelectionMark: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> ConversationSelectionMarkView {
        let view = ConversationSelectionMarkView()
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: ConversationSelectionMarkView, context: Context) {
        view.text = text
    }
}

extension View {
    func conversationSelectionText(_ text: String) -> some View {
        background { ConversationSelectionMark(text: text).accessibilityHidden(true) }
    }
}
