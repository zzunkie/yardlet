import AppKit
import SwiftUI

struct BlinkingDot: NSViewRepresentable {
    let color: Color
    let diameter: CGFloat

    func makeNSView(context: Context) -> BlinkingDotView {
        BlinkingDotView()
    }

    func updateNSView(_ view: BlinkingDotView, context: Context) {
        view.color = color.resolve(in: context.environment).cgColor
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: BlinkingDotView, context: Context) -> CGSize? {
        CGSize(width: diameter, height: diameter)
    }
}

final class BlinkingDotView: NSView {
    private static let fadeKey = "Yardlet.blink"

    var color: CGColor? {
        didSet { if color != oldValue { needsDisplay = true } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = color
        layer?.cornerRadius = min(bounds.width, bounds.height) / 2
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, let layer, layer.animation(forKey: Self.fadeKey) == nil else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1.0
        fade.toValue = 0.3
        fade.duration = 0.6
        fade.autoreverses = true
        fade.repeatCount = .infinity
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(fade, forKey: Self.fadeKey)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
