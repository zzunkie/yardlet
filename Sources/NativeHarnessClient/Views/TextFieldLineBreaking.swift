import AppKit
import SwiftUI

extension View {
    func wrapsBetweenWords() -> some View {
        background { TextFieldLineBreaking().accessibilityHidden(true) }
    }
}

private struct TextFieldLineBreaking: NSViewRepresentable {
    func makeNSView(context: Context) -> FieldFinder { FieldFinder() }
    func updateNSView(_ view: FieldFinder, context: Context) { view.applySoon() }

    final class FieldFinder: NSView {
        private weak var field: NSTextField?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applySoon()
        }

        func applySoon() {
            guard window != nil, field?.window == nil else { return }
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        private func apply() {
            guard let window, field?.window == nil, let content = window.contentView else { return }
            let visible = visibleRect
            guard !visible.isEmpty else { return }
            let point = convert(NSPoint(x: visible.midX, y: visible.midY), to: nil)
            let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
            var view = hit
            while let current = view, !(current is NSTextField) { view = current.superview }
            guard let found = (hit as? NSTextView)?.delegate as? NSTextField ?? view as? NSTextField else { return }
            field = found
            guard found.lineBreakStrategy != .standard else { return }
            found.lineBreakStrategy = .standard
            found.invalidateIntrinsicContentSize()
        }
    }
}
