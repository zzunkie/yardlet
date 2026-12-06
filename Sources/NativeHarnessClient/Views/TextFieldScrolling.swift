import AppKit
import SwiftUI

extension View {
    func scrollsPastLines(_ lines: Int, atLeast leastLines: Int = 1) -> some View {
        modifier(TextFieldScrolling(lines: lines, leastLines: leastLines))
    }
}

private struct TextFieldScrolling: ViewModifier {
    let lines: Int
    let leastLines: Int
    @State private var isFull = false
    @State private var heights = Heights()
    @State private var composedLines: Int?

    private final class Heights {
        var shown: CGFloat = 0
        var most: CGFloat = .infinity
    }

    func body(content: Content) -> some View {
        TextFieldScrollingLayout {
            ScrollView(.vertical) {
                content
                    .lineLimit(max(leastLines, composedLines ?? 0)...)
                    .background {
                        TextFieldCaretFollower { lines in
                            if lines != composedLines { composedLines = lines }
                        }
                        .accessibilityHidden(true)
                    }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(isFull ? .automatic : .never)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                heights.shown = $0
                updateIsFull()
            }
            TextField(String(), text: .constant(""), axis: .vertical)
                .lineLimit(lines, reservesSpace: true)
                .disabled(true)
                .hidden()
                .accessibilityHidden(true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                    heights.most = $0
                    updateIsFull()
                }
        }
    }

    private func updateIsFull() {
        let full = heights.shown >= heights.most - 0.5
        if full != isFull { isFull = full }
    }
}

private struct TextFieldScrollingLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let content = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let most = subviews[1].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? content.width, height: min(content.height, most.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        subviews[1].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

private struct TextFieldCaretFollower: NSViewRepresentable {
    let onComposedLines: (Int?) -> Void

    func makeNSView(context: Context) -> FollowerView { FollowerView() }
    func updateNSView(_ view: FollowerView, context: Context) { view.onComposedLines = onComposedLines }

    final class FollowerView: NSView {
        var onComposedLines: (Int?) -> Void = { _ in }
        private var isComposing = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSTextView.didChangeSelectionNotification, object: nil)
            guard window != nil else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged(_:)),
                                                   name: NSTextView.didChangeSelectionNotification, object: nil)
        }

        @objc private func selectionChanged(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView, edits(editor) else { return }
            noteComposition(in: editor)
            DispatchQueue.main.async { [weak self] in self?.revealCaret() }
        }

        private func noteComposition(in editor: NSTextView) {
            guard editor.hasMarkedText() else {
                guard isComposing else { return }
                isComposing = false
                onComposedLines(nil)
                return
            }
            isComposing = true
            guard let layout = editor.textLayoutManager, let caret = Self.caretRect(in: editor), caret.height > 0
            else { return }
            layout.ensureLayout(for: layout.documentRange)
            onComposedLines(Int((layout.usageBoundsForTextContainer.height / caret.height).rounded()))
        }

        override func setFrameSize(_ newSize: NSSize) {
            let resized = newSize.height != frame.height
            super.setFrameSize(newSize)
            if resized { revealCaret() }
        }

        private func edits(_ editor: NSTextView) -> Bool {
            guard editor.window === window, window?.firstResponder === editor,
                  let document = enclosingScrollView?.documentView else { return false }
            return editor.isDescendant(of: document)
        }

        private func revealCaret() {
            guard let editor = window?.firstResponder as? NSTextView, edits(editor),
                  let document = enclosingScrollView?.documentView, let caret = Self.caretRect(in: editor)
            else { return }
            document.scrollToVisible(document.convert(caret, from: editor))
        }

        private static func caretRect(in editor: NSTextView) -> NSRect? {
            guard let layout = editor.textLayoutManager, let content = layout.textContentManager,
                  let location = content.location(content.documentRange.location,
                                                  offsetBy: NSMaxRange(editor.selectedRange()))
            else { return nil }
            var caret: NSRect?
            layout.enumerateTextSegments(in: NSTextRange(location: location), type: .selection,
                                         options: []) { _, frame, _, _ in
                caret = frame
                return false
            }
            guard let caret else { return nil }
            let origin = editor.textContainerOrigin
            return caret.offsetBy(dx: origin.x, dy: origin.y)
        }
    }
}
