import AppKit
import QuartzCore
import SwiftUI

struct BrowserFramePreview: NSViewRepresentable {
    let tab: BrowserTabID

    func makeNSView(context: Context) -> BrowserFramePreviewView {
        let view = BrowserFramePreviewView()
        view.tab = tab
        return view
    }

    func updateNSView(_ view: BrowserFramePreviewView, context: Context) {
        view.tab = tab
    }

    static func dismantleNSView(_ view: BrowserFramePreviewView, coordinator: ()) {
        view.tab = nil
    }
}

final class BrowserFramePreviewView: NSView {
    private let contentLayer = CALayer()
    private lazy var display = BrowserFrameDisplay(layer: contentLayer, sizesLayer: false)
    private var shownTab: BrowserTabID?

    var tab: BrowserTabID? {
        didSet { if tab != oldValue { attach() } }
    }

    var hasFrame: Bool { contentLayer.contents != nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        contentLayer.contentsGravity = .resizeAspect
        contentLayer.minificationFilter = .linear
        contentLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(contentLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentLayer.frame = bounds
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attach()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        display.setScale(window?.backingScaleFactor ?? 2)
    }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }

    override var wantsUpdateLayer: Bool { true }

    private func attach() {
        let target = window == nil ? nil : tab
        guard target != shownTab else { return }
        if let shownTab { MacBrowserHost.shared.stopShowingPreviewFrames(of: shownTab, in: display) }
        display.clear()
        shownTab = target
        if let target { MacBrowserHost.shared.showPreviewFrames(of: target, in: display) }
    }
}
