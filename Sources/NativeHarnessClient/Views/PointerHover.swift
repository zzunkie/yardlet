import AppKit
import SwiftUI

extension View {
    func pointerHover(_ action: @escaping (Bool) -> Void) -> some View {
        background(PointerHoverTracking(action: action))
    }
}

private struct PointerHoverTracking: NSViewRepresentable {
    let action: (Bool) -> Void

    func makeNSView(context: Context) -> PointerHoverView {
        let view = PointerHoverView()
        view.action = action
        return view
    }

    func updateNSView(_ view: PointerHoverView, context: Context) {
        view.action = action
    }

    static func dismantleNSView(_ view: PointerHoverView, coordinator: ()) {
        if view.isHovering { view.action(false) }
    }
}

private final class PointerHoverView: NSView {
    var action: (Bool) -> Void = { _ in }
    private(set) var isHovering = false
    private var area: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self, userInfo: nil)
        addTrackingArea(area)
        self.area = area
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func mouseEntered(with event: NSEvent) { set(true) }
    override func mouseExited(with event: NSEvent) { set(false) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { set(false) }
    }

    private func set(_ hovering: Bool) {
        guard hovering != isHovering else { return }
        isHovering = hovering
        action(hovering)
    }
}
