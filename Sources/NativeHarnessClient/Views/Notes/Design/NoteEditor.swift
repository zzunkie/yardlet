import AppKit
import SwiftUI

@MainActor
@Observable
final class NoteEditorFocus {
    var selection = NSRange(location: 0, length: 0)
    var revisionFrame: CGRect?
    var cardHeight: CGFloat = 0
    @ObservationIgnored weak var textView: NoteTextView?

    func focus() {
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
    }
}

struct NoteEditor: NSViewRepresentable {
    let book: NoteBook
    let focus: NoteEditorFocus
    let text: String
    let loadID: UUID
    let edit: NoteBook.Edit?
    let revision: NoteRevision?
    let cardHeight: CGFloat
    var minHeight: CGFloat = 0
    var focusesOnLoad = false
    var onRevise: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(book: book, focus: focus) }

    func makeNSView(context: Context) -> NoteTextView {
        let view = NoteTextView.make()
        context.coordinator.attach(view)
        return view
    }

    func updateNSView(_ view: NoteTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.book = book
        coordinator.onRevise = onRevise
        focus.textView = view
        let palette = NotePalette(context.environment)
        var needsStyle = palette != view.palette || coordinator.revision != revision || coordinator.cardHeight != cardHeight
        view.palette = palette
        coordinator.revision = revision
        coordinator.cardHeight = cardHeight
        if coordinator.loadID != loadID {
            coordinator.loadID = loadID
            view.discardComposition()
            coordinator.isApplying = true
            view.string = text
            view.undoManager?.removeAllActions(withTarget: view.textStorage as Any)
            view.setSelectedRange(NSRange(location: 0, length: 0))
            coordinator.isApplying = false
            needsStyle = true
            if focusesOnLoad, text.isEmpty { DispatchQueue.main.async { focus.focus() } }
        }
        if let edit, coordinator.appliedEdit != edit.id {
            coordinator.appliedEdit = edit.id
            coordinator.apply(edit, in: view)
            DispatchQueue.main.async { book.finish(edit) }
        }
        if needsStyle { coordinator.restyle(view) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NoteTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 600
        if let container = nsView.textContainer, container.size.width != width {
            container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
            context.coordinator.restyle(nsView)
        }
        return CGSize(width: width, height: max(nsView.contentHeight, minHeight, 24))
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var book: NoteBook {
            didSet { if book !== oldValue { connect() } }
        }
        let focus: NoteEditorFocus
        var loadID: UUID?
        var appliedEdit: UUID?
        var revision: NoteRevision?
        var cardHeight: CGFloat = 0
        var isApplying = false
        var onRevise: (() -> Void)?

        init(book: NoteBook, focus: NoteEditorFocus) {
            self.book = book
            self.focus = focus
            super.init()
            connect()
        }

        private func connect() {
            book.commitEditing = { [weak self] in
                guard let self, let view = self.focus.textView else { return }
                view.commitComposition()
                self.sync(view)
                if self.focus.selection != view.selectedRange() { self.focus.selection = view.selectedRange() }
            }
        }

        func attach(_ view: NoteTextView) {
            view.delegate = self
            view.onToggleTask = { [weak self] location in self?.toggleTask(at: location) }
            view.onCompositionEnd = { [weak self, weak view] in
                guard let self, let view else { return }
                self.sync(view)
            }
            focus.textView = view
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NoteTextView else { return }
            sync(view)
        }

        func sync(_ view: NoteTextView) {
            guard !isApplying, !view.hasMarkedText() else { return }
            restyle(view)
            book.edit(view.string)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NoteTextView else { return }
            let range = view.selectedRange()
            if focus.selection != range { focus.selection = range }
            guard !isApplying, !view.hasMarkedText() else { return }
            restyle(view)
        }

        func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
            guard let onRevise, view.selectedRange().length > 0 else { return menu }
            menu.insertItem(ActionMenuItem(L10n.string("Revise with AI"), action: onRevise), at: 0)
            menu.insertItem(.separator(), at: 1)
            return menu
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)), let view = textView as? NoteTextView,
                  !view.hasMarkedText() else { return false }
            return continueList(in: view)
        }

        private func continueList(in view: NoteTextView) -> Bool {
            let caret = view.selectedRange()
            guard caret.length == 0,
                  let line = view.lines.first(where: { NSLocationInRange(caret.location, $0.range) || caret.location == NSMaxRange($0.range) })
            else { return false }
            let string = view.string as NSString
            let marker = string.substring(with: line.marker)
            let isEmptyItem = line.marker.length > 0 && NSMaxRange(line.range) == NSMaxRange(line.marker)
            let next: String
            switch line.kind {
            case .bullet, .quote: next = marker
            case .task: next = marker.replacingOccurrences(of: "[x]", with: "[ ]").replacingOccurrences(of: "[X]", with: "[ ]")
            case .numbered:
                let digits = marker.trimmingCharacters(in: .whitespaces).prefix { $0.isNumber }
                let indent = String(marker.prefix { $0 == " " || $0 == "\t" })
                let mark = marker.trimmingCharacters(in: .whitespaces).dropFirst(digits.count).prefix(1)
                next = indent + "\((Int(digits) ?? 0) + 1)" + mark + " "
            default: return false
            }
            if isEmptyItem {
                view.insertText("", replacementRange: line.marker)
                return true
            }
            view.insertText("\n" + next, replacementRange: caret)
            return true
        }

        func toggleTask(at location: Int) {
            guard let view = focus.textView else { return }
            view.discardComposition()
            guard let change = NoteMarkdown.toggledTask(in: view.string, at: location) else { return }
            let kept = view.selectedRange()
            if view.shouldChangeText(in: change.range, replacementString: change.replacement) {
                view.textStorage?.replaceCharacters(in: change.range, with: change.replacement)
                view.didChangeText()
                view.setSelectedRange(kept)
            }
        }

        func apply(_ edit: NoteBook.Edit, in view: NoteTextView) {
            view.discardComposition()
            let length = (view.string as NSString).length
            guard NSMaxRange(edit.range) <= length else { return }
            if view.shouldChangeText(in: edit.range, replacementString: edit.replacement) {
                view.textStorage?.replaceCharacters(in: edit.range, with: edit.replacement)
                view.didChangeText()
            }
            let total = (view.string as NSString).length
            view.setSelectedRange(NSRange(location: min(edit.selection.location, total),
                                          length: min(edit.selection.length, total - min(edit.selection.location, total))))
            view.scrollRangeToVisible(view.selectedRange())
        }

        func restyle(_ view: NoteTextView) {
            guard let storage = view.textStorage, !view.hasMarkedText() else { return }
            let lines = NoteMarkdown.lines(in: view.string)
            view.lines = lines
            view.images = images(for: lines)
            let width = view.textContainer?.size.width ?? 600
            var reservations: [NoteStyler.Reservation] = lines.compactMap { line in
                guard case .image = line.kind, let image = view.images[line.range.location] else { return nil }
                return NoteStyler.Reservation(location: line.range.location, height: NoteTextView.imageHeight(image, width: width) + 14)
            }
            var hidden: NSRange?
            if let revision, revision.isCurrent(in: view.string) {
                hidden = revision.paragraph
                let shown = view.rect(of: revision.paragraph)?.height ?? 0
                if cardHeight > 0 {
                    reservations.append(.init(location: max(revision.paragraph.location, NSMaxRange(revision.paragraph) - 1),
                                              height: max(6, cardHeight - shown - 2)))
                }
            }
            let selection = view.selectedRange()
            isApplying = true
            NoteStyler.style(storage, lines: lines, palette: view.palette, caret: selection, hidden: hidden, reservations: reservations)
            view.typingAttributes = NoteStyler.attributes(size: NoteStyler.body, weight: .regular, color: view.palette.text,
                                                          scale: view.palette.scale)
            isApplying = false
            view.invalidateIntrinsicContentSize()
            view.needsDisplay = true
            view.window?.invalidateCursorRects(for: view)
            let frame = hidden.flatMap { view.rect(of: $0) }
            var bottom = frame.map { $0.minY - NoteTextView.cardOffset + cardHeight } ?? 0
            for line in lines {
                guard case .image = line.kind, let image = view.images[line.range.location],
                      let row = view.rect(of: line.range) else { continue }
                bottom = max(bottom, row.maxY + 6 + NoteTextView.imageHeight(image, width: width))
            }
            if view.reservedBottom != ceil(bottom) {
                view.reservedBottom = ceil(bottom)
                view.invalidateIntrinsicContentSize()
            }
            let focus = focus
            if focus.revisionFrame != frame { DispatchQueue.main.async { focus.revisionFrame = frame } }
        }

        private var imageCache: [String: NSImage] = [:]

        private func images(for lines: [NoteLine]) -> [Int: NSImage] {
            var found: [Int: NSImage] = [:]
            let library = book.library
            for line in lines {
                guard case let .image(source) = line.kind else { continue }
                if let cached = imageCache[source] {
                    found[line.range.location] = cached
                } else if let url = library.imageURL(source), let image = NSImage(contentsOf: url) {
                    imageCache[source] = image
                    found[line.range.location] = image
                }
            }
            return found
        }
    }
}
